#!/bin/bash
#
# Test suite for agent and its provisioners: aws argument checks,
# claude-desktop, last-window and sideshow.
#
# Most tests use klod = no and stand-in provisioners, and need neither sudo
# nor AWS. The [klod] tests start klod, which loads an AppArmor profile with
# sudo; they run only when sudo works without a password prompt
# (run `sudo -v` first) and are reported as SKIP otherwise.

set -u

# The suite often runs inside an agent session, whose AGENT_* variables
# (AGENT_CLAUDE_CONFIG, AGENT_STARTUP_PROMPT_DIR, ...) would change what the
# provisioners, hooks and agent under test do. Each test sets the ones it
# needs.
while read -r v; do unset "$v"; done < <(compgen -e | grep '^AGENT_')

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGENT="${AGENT:-$ROOT/agent}"

PASS=0
FAIL=0
SKIP=0
FAILED_NAMES=()

ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
nope() { FAIL=$((FAIL+1)); FAILED_NAMES+=("$1"); printf '  FAIL %s\n     %s\n' "$1" "$2"; }
skip() { SKIP=$((SKIP+1)); printf '  SKIP %s\n     %s\n' "$1" "$2"; }

FIXTURES=()
new_fixture() {
  local d
  d=$(mktemp -d "${TMPDIR:-/tmp}/agent-test.XXXXXX")
  FIXTURES+=("$d")
  printf '%s\n' "$d"
}
cleanup() {
  local d
  for d in "${FIXTURES[@]:-}"; do
    [[ -n "$d" && -d "$d" ]] && rm -rf "$d"
  done
}
trap cleanup EXIT

# Stand-in provisioners: each prints "<name>: <settings>" and runs the command
# after "--".
PROV=$(new_fixture)
for p in p1 p2; do
  cat > "$PROV/$p" <<EOF
#!/bin/bash
args=()
while [[ "\$1" != "--" ]]; do args+=("\$1"); shift; done
shift
echo "$p: \${args[*]}"
"\$@"
EOF
  chmod +x "$PROV/$p"
done

# run_agent <dir> <.agentrc content> [args...]: runs agent in <dir>, prints
# stdout+stderr, returns agent's status.
run_agent() {
  local dir="$1" rc="$2"
  shift 2
  printf '%s\n' "$rc" > "$dir/.agentrc"
  # Test runs keep their profile directories in $XCONF and build their
  # Claude Code config from the empty shared input $XSHARED.
  (cd "$dir" && XDG_CONFIG_HOME="$XCONF" AGENT_CLAUDE_SHARED="$XSHARED" \
    AGENT_PROVISIONERS_DIR="$PROV" "$AGENT" "$@" 2>&1)
}
XCONF=$(new_fixture)
XSHARED=$(new_fixture)

# expect <name> <expected status> <expected substring> <dir> <rc> [args...]
expect() {
  local name="$1" want_st="$2" want_out="$3"
  shift 3
  local out st
  out=$(run_agent "$@"); st=$?
  if [[ $st -eq $want_st && "$out" == *"$want_out"* ]]; then
    ok "$name"
  else
    nope "$name" "status $st (want $want_st), output: $out"
  fi
}

echo "agent test suite"
echo "  AGENT=$AGENT"
echo

echo "[parse]"
D=$(new_fixture)
# Without .agentrc: stand-ins for the default provisioners and command.
DP=$(new_fixture)
for p in last-window claude-desktop; do
  printf '#!/bin/bash\nwhile [[ "$1" != "--" ]]; do shift; done; shift\necho "%s"\n"$@"\n' "$p" > "$DP/$p"
  chmod +x "$DP/$p"
done
DB=$(new_fixture)
printf '#!/bin/sh\necho "command: claude-desktop $*"\n' > "$DB/claude-desktop"
chmod +x "$DB/claude-desktop"
name="${D##*/}"; name="${name//[^A-Za-z0-9_-]/_}"
out=$(cd "$D" && PATH="$DB:$PATH" XDG_CONFIG_HOME="$XCONF" AGENT_PROVISIONERS_DIR="$DP" "$AGENT" x 2>&1); st=$?
[[ $st -eq 0 && "$out" == *"no .agentrc in $D; using the defaults"* && "$out" == *"klod: no"* \
   && "$out" == *$'last-window\nclaude-desktop\ncommand: claude-desktop --profile '"$name x"* ]] \
  && ok "without .agentrc: claude-desktop, last-window, no klod without .agentsdeny" \
  || nope "without .agentrc: claude-desktop, last-window, no klod without .agentsdeny" "status $st, output: $out"
expect "comments, blanks and spaces around =" 0 $'\na b' "$D" \
  $'# comment\n\n  command   =   echo a b   \nklod=no'
expect "arguments are appended to the command" 0 "a x y" "$D" \
  $'command = echo a\nklod = no' x y
expect "unknown key stops" 1 "unknown key colour" "$D" \
  $'command = true\nklod = no\ncolour = red'
expect "line without = stops" 1 ".agentrc:2: expected" "$D" \
  $'command = true\njust words'
expect "key set twice stops" 1 "command is set twice" "$D" \
  $'command = true\ncommand = false\nklod = no'
expect "no command stops" 1 "has no command" "$D" $'klod = no'
expect "klod value other than yes/no stops" 1 "klod must be yes or no" "$D" \
  $'command = true\nklod = maybe'
expect "command exit status is agent's status" 3 "" "$D" \
  $'command = bash -c\nklod = no' 'exit 3'
echo

echo "[expand]"
D=$(new_fixture)
expect "~ and \$NAME in command words" 0 "$HOME/x ${USER:-}" "$D" \
  $'command = echo ~/x $USER\nklod = no'
expect "unset variable stops" 1 "variable AGENT_TEST_UNSET is unset" "$D" \
  $'command = echo $AGENT_TEST_UNSET\nklod = no'
expect "env.NAME is exported to the command" 0 "val-$HOME" "$D" \
  $'command = printenv AGENT_TEST_VAR\nenv.AGENT_TEST_VAR = val-${HOME}\nklod = no'
echo

echo "[profile]"
D=$(new_fixture)
name="${D##*/}"; name="${name//[^A-Za-z0-9_-]/_}"
expect "profile defaults to the directory name" 0 \
  "$name|$XCONF/claude-agent/profiles/$name" "$D" \
  $'command = bash -c\nklod = no' 'echo "$AGENT_PROFILE|$AGENT_PROFILE_DIR"'
[[ -d "$XCONF/claude-agent/profiles/$name" ]] && ok "agent creates the profile directory" \
  || nope "agent creates the profile directory" "missing $XCONF/claude-agent/profiles/$name"
expect "profile key sets the name" 0 "p1x|$XCONF/claude-agent/profiles/p1x" "$D" \
  $'command = bash -c\nklod = no\nprofile = p1x' 'echo "$AGENT_PROFILE|$AGENT_PROFILE_DIR"'
expect "invalid profile name stops" 1 "profile must match" "$D" \
  $'command = true\nklod = no\nprofile = a/b'
CDP="$ROOT/provisioners/claude-desktop"
# A CLAUDE_CONFIG_DIR from the shell that runs the tests would point the
# provisioner at that shell's real profile.
unset CLAUDE_CONFIG_DIR
# Every provisioner run below has a temporary HOME. Migration tests:
# test/migrate-tests.sh.
H0=$(new_fixture)
out=$(HOME="$H0" AGENT_PROFILE=p AGENT_PROFILE_DIR="$XCONF/pd" "$CDP" -- bash -c 'echo "${CLAUDE_CONFIG_DIR-unset}"' 2>/dev/null)
[[ "$out" == "$H0/.claude" && -z "$(ls -A "$H0")" ]] \
  && ok "claude-desktop: runs the command with CLAUDE_CONFIG_DIR = ~/.claude, writes nothing in HOME" \
  || nope "claude-desktop: runs the command with CLAUDE_CONFIG_DIR = ~/.claude, writes nothing in HOME" "$out; $(ls -A "$H0")"
out=$(HOME="$H0" CLAUDE_CONFIG_DIR="$XCONF/x" AGENT_PROFILE_DIR="$XCONF/pd" "$CDP" -- printenv CLAUDE_CONFIG_DIR 2>/dev/null)
[[ "$out" == "$XCONF/x" ]] && ok "claude-desktop: a set CLAUDE_CONFIG_DIR stays" \
  || nope "claude-desktop: a set CLAUDE_CONFIG_DIR stays" "$out"
HOOK="$ROOT/hooks/check-config-dir"
out=$(HOME="$H0" CLAUDE_CONFIG_DIR="$H0/.claude" "$HOOK" < /dev/null)
[[ -z "$out" ]] && ok "check-config-dir: silent for ~/.claude" \
  || nope "check-config-dir: silent for ~/.claude" "$out"
out=$(HOME="$H0" CLAUDE_CONFIG_DIR="$H0/.claude-p" "$HOOK" < /dev/null)
[[ "$out" == *"set to $H0/.claude-p"* ]] && ok "check-config-dir: warns for ~/.claude-<profile>" \
  || nope "check-config-dir: warns for ~/.claude-<profile>" "$out"
out=$(env -u AGENT_PROFILE_DIR "$CDP" -- true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"AGENT_PROFILE_DIR is unset"* ]] && ok "claude-desktop: stops outside agent" \
  || nope "claude-desktop: stops outside agent" "status $st, output: $out"
HOME="$H0" AGENT_PROFILE_DIR="$XCONF/pd" "$CDP" -- bash -c 'exit 5' 2>/dev/null; st=$?
(( st == 5 )) && ok "claude-desktop: exits with the command's status" \
  || nope "claude-desktop: exits with the command's status" "status $st"

echo

echo "[provision]"
D=$(new_fixture)
out=$(run_agent "$D" $'command = echo cmd\nklod = no\nprovision = p2 p1\np1.k = v1\np2.k = v 2\np2.j = w')
want=$'p2: --k=v 2 --j=w\np1: --k=v1\ncmd'
[[ "$out" == *"$want"* ]] && ok "provisioners run in order with their settings" \
  || nope "provisioners run in order with their settings" "$out"
expect "unknown provisioner stops" 1 "no provisioner p9" "$D" \
  $'command = true\nklod = no\nprovision = p9'
expect "settings for an unlisted provisioner stop" 1 "settings for p2" "$D" \
  $'command = true\nklod = no\nprovision = p1\np2.k = v'
echo

echo "[startup prompt] items from provisioners reach hooks/startup-prompt as one text"
HOOK="$ROOT/hooks/startup-prompt"
# Stand-in provisioners that add one startup prompt item each.
for p in p3 p4; do
  cat > "$PROV/$p" <<EOF
#!/bin/bash
while [[ "\$1" != "--" ]]; do shift; done
shift
echo "item of $p" > "\$AGENT_STARTUP_PROMPT_DIR/$p.md"
"\$@"
EOF
  chmod +x "$PROV/$p"
done
R=$(new_fixture)
D=$(new_fixture)
# hook_json <agent output>: the hook's JSON, without agent's status line.
hook_json() { sed -n '/^{/,$p' <<<"$1"; }
out=$(XDG_RUNTIME_DIR="$R" run_agent "$D" $'command = bash -c\nklod = no\nprovision = p1' \
  'echo "dir=$AGENT_STARTUP_PROMPT_DIR order=$AGENT_PROVISION"; ls -A "$AGENT_STARTUP_PROMPT_DIR" | wc -l')
[[ "$out" == *"dir=$R/agent-startup-prompt/"*" order=p1"* && "$(tail -n 1 <<<"$out")" == 0 ]] \
  && ok "agent exports an empty directory for the run and the provisioner order" \
  || nope "agent exports an empty directory for the run and the provisioner order" "$out"
out=$(XDG_RUNTIME_DIR="$R" run_agent "$D" $'command = bash -c\nklod = no\nprovision = p1' "$HOOK </dev/null")
[[ -z "$(grep -v '^agent: \|^p1: ' <<<"$out")" ]] \
  && ok "no item: the hook prints nothing" \
  || nope "no item: the hook prints nothing" "$out"
out=$(XDG_RUNTIME_DIR="$R" run_agent "$D" $'command = bash -c\nklod = no\nprovision = p4 p3' "$HOOK </dev/null")
ctx=$(hook_json "$out" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null)
msg=$(hook_json "$out" | jq -r '.systemMessage' 2>/dev/null)
[[ "$ctx" == *"2 item(s)"*"Item 1 of 2: p4"*"item of p4"*"Item 2 of 2: p3"*"item of p3"* ]] \
  && ok "two items arrive as one text, in the order of provision" \
  || nope "two items arrive as one text, in the order of provision" "$out"
[[ "$ctx" == *"File: $R/agent-startup-prompt/"*"/p4.md"* ]] \
  && ok "each item names its file" || nope "each item names its file" "$ctx"
[[ "$msg" == "agent startup prompt: 2 item(s) (p4 p3)" ]] \
  && ok "systemMessage lists the provisioners that added an item" \
  || nope "systemMessage lists the provisioners that added an item" "$msg"
out=$(XDG_RUNTIME_DIR="$R" run_agent "$D" $'command = bash -c\nklod = no\nprovision = p4 p3' \
  "rm \"\$AGENT_STARTUP_PROMPT_DIR/p4.md\"; $HOOK </dev/null")
ctx=$(hook_json "$out" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null)
[[ "$ctx" == *"1 item(s)"*"Item 1 of 1: p3"* && "$ctx" != *"item of p4"* ]] \
  && ok "a deleted item is no longer reported" \
  || nope "a deleted item is no longer reported" "$out"
(exit 0) & wait $!; dead=$!
mkdir -p "$R/agent-startup-prompt/$dead" "$R/agent-startup-prompt/$$"
XDG_RUNTIME_DIR="$R" run_agent "$D" $'command = true\nklod = no' >/dev/null
[[ ! -d "$R/agent-startup-prompt/$dead" && -d "$R/agent-startup-prompt/$$" ]] \
  && ok "agent deletes the directory of an ended run and keeps a running one's" \
  || nope "agent deletes the directory of an ended run and keeps a running one's" "$(ls "$R/agent-startup-prompt")"
# The user's scenario: run, leave the item unresolved, quit, run again.
R2=$(new_fixture)
XDG_RUNTIME_DIR="$R2" run_agent "$D" $'command = true\nklod = no\nprovision = p3' >/dev/null
out=$(XDG_RUNTIME_DIR="$R2" run_agent "$D" $'command = bash -c\nklod = no\nprovision = p3' "$HOOK </dev/null")
ctx=$(hook_json "$out" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null)
[[ "$ctx" == *"1 item(s)"*"item of p3"* ]] \
  && ok "second run with the item unresolved: the item is reported again" \
  || nope "second run with the item unresolved: the item is reported again" "$out"
XDG_RUNTIME_DIR="$R2" run_agent "$D" $'command = true\nklod = no\nprovision = p3' >/dev/null
[[ "$(ls -A "$R2/agent-startup-prompt" | wc -l)" == 1 ]] \
  && ok "after three runs one run directory exists" \
  || nope "after three runs one run directory exists" "$(ls -A "$R2/agent-startup-prompt")"
out=$(unset XDG_RUNTIME_DIR; run_agent "$D" $'command = bash -c\nklod = no' 'echo "dir=[${AGENT_STARTUP_PROMPT_DIR:-}]"')
[[ "$out" == *"dir=[]"* ]] && ok "without XDG_RUNTIME_DIR there is no directory and agent still runs" \
  || nope "without XDG_RUNTIME_DIR there is no directory and agent still runs" "$out"
out=$(AGENT_STARTUP_PROMPT_DIR= "$HOOK" </dev/null 2>&1); st=$?
[[ $st -eq 0 && -z "$out" ]] && ok "outside an agent run the hook prints nothing" \
  || nope "outside an agent run the hook prints nothing" "status $st, output: $out"
echo

echo "[gh] token expiry check against a stand-in curl (no GitHub call)"
GH_PROV="$ROOT/provisioners/gh"
S=$(new_fixture)
mkdir "$S/bin" "$S/prompt" "$S/run" "$S/secrets"
printf 'TESTTOKEN123\n' > "$S/secrets/gh.token"
# gh_env <command...>: runs the command with the fixture's environment and
# without a terminal (setsid), so the provisioner cannot ask for a token.
gh_env() {
  (cd "$S" && setsid -w env XDG_RUNTIME_DIR="$S/run" AGENT_SECRETS_DIR="$S/secrets" \
    PATH="$S/bin:$PATH" "$@")
}
# Stand-in curl: records its arguments and the content of a "-H @file"
# header file, then prints $S/response, or fails when $S/fail exists.
cat > "$S/bin/curl" <<EOF
#!/bin/bash
echo "curl \$*" >> "$S/calls"
for a in "\$@"; do [[ "\$a" == @* ]] && cat "\${a#@}" >> "$S/header-file-seen"; done
if [[ -f "$S/fail" ]]; then echo "curl: (6) Could not resolve host" >&2; exit 6; fi
cat "$S/response"
EOF
chmod +x "$S/bin/curl"
# gh_response <http status> [expiry header value]
gh_response() {
  printf 'HTTP/2 %s\r\n' "$1" > "$S/response"
  [[ -n "${2:-}" ]] && printf 'github-authentication-token-expiration: %s\r\n' "$2" >> "$S/response"
  printf '\r\n' >> "$S/response"
}
gh_run() {
  rm -f "$S/prompt/gh.md"
  gh_env env AGENT_STARTUP_PROMPT_DIR="$S/prompt" \
    "$GH_PROV" -- bash -c 'echo "tok=$GH_TOKEN"' 2>&1
}
in_days() { date -u -d "$1 days" '+%Y-%m-%d %H:%M:%S UTC'; }
# gh_case <name> <substring of the output> <substring of the item, or "" for no item>
gh_case() {
  local name="$1" want_out="$2" want_item="$3" out item=""
  out=$(gh_run)
  [[ -f "$S/prompt/gh.md" ]] && item=$(cat "$S/prompt/gh.md")
  if [[ "$out" == *"tok=TESTTOKEN123"* && "$out" == *"$want_out"* ]] \
     && { [[ -z "$want_item" && -z "$item" ]] \
          || [[ -n "$want_item" && "$item" == *"$want_item"*"Regenerate token"* && "$item" != *TESTTOKEN123* ]]; }; then
    ok "$name"
  else
    nope "$name" "output: $out; item: ${item:-none}"
  fi
}
gh_response 200 "$(in_days +30)"
gh_case "valid for 30 days: GH_TOKEN is set, no item" "valid until" ""
gh_response 200 "$(in_days +3)"
gh_case "expires in 3 days: item" "expires on" "expires on"
gh_response 200 "$(in_days +7)"
gh_case "expires in 7 days: item" "expires on" "expires on"
gh_response 200 "$(in_days +9)"
gh_case "expires in 9 days: no item" "valid until" ""
gh_response 200 "$(in_days -1)"
gh_case "expired yesterday: item" "expired on" "expired on"
gh_response 401
gh_case "HTTP 401: item" "refuses the token" "refuses the token"
gh_response 200
gh_case "no expiry header: no item" "no expiry date" ""
gh_response 500
gh_case "HTTP 500: no item, the command runs" "returned HTTP 500" ""
touch "$S/fail"
gh_case "curl fails: no item, the command runs" "not checked" ""
rm -f "$S/fail"
gh_response 200 "soon"
out=$(gh_run)
[[ "$out" == *"tok=TESTTOKEN123"* && "$(cat "$S/prompt/gh.md" 2>/dev/null)" == *"cannot read the expiry time"* ]] \
  && ok "unreadable expiry value: item says the check does not work" \
  || nope "unreadable expiry value: item says the check does not work" "$out"
[[ "$(cat "$S/calls")" != *TESTTOKEN123* && "$(cat "$S/header-file-seen")" == *"Authorization: Bearer TESTTOKEN123"* ]] \
  && ok "the token reaches curl in a header file, not in its arguments" \
  || nope "the token reaches curl in a header file, not in its arguments" "$(tail -n 2 "$S/calls")"
[[ -z "$(find "$S/run" -type f 2>/dev/null)" ]] \
  && ok "no file of the run is left under XDG_RUNTIME_DIR" \
  || nope "no file of the run is left under XDG_RUNTIME_DIR" "$(find "$S/run" -type f)"
gh_response 200 "$(in_days +3)"
gh_run >/dev/null
[[ "$(cat "$S/prompt/gh.md" 2>/dev/null)" == *"$S/secrets/gh.token"* ]] \
  && ok "the item names the token file to delete" \
  || nope "the item names the token file to delete" "$(cat "$S/prompt/gh.md" 2>/dev/null)"
gh_response 200 "$(in_days +30)"
gh_run >/dev/null
[[ ! -e "$S/prompt/gh.md" ]] && ok "a valid token leaves no item" || nope "a valid token leaves no item" "gh.md exists"
out=$(gh_env "$GH_PROV" -- bash -c umask 2>/dev/null)
[[ "$out" == "$(umask)" ]] && ok "the command starts with the caller's umask" \
  || nope "the command starts with the caller's umask" "$out (caller: $(umask))"
out=$(gh_env "$GH_PROV" -- bash -c 'echo "cfg=$GH_CONFIG_DIR"; ls -A "$GH_CONFIG_DIR" | wc -l' 2>/dev/null)
[[ "$out" == "cfg=$S/run/agent-provision-gh/"*$'\n0' ]] \
  && ok "the command gets an empty GH_CONFIG_DIR of the run" \
  || nope "the command gets an empty GH_CONFIG_DIR of the run" "$out"
gh_response 200 "$(in_days +3)"
out=$(gh_env env -u AGENT_STARTUP_PROMPT_DIR "$GH_PROV" -- bash -c 'echo ran' 2>&1); st=$?
[[ $st -eq 0 && "$out" == *"expires on"*ran* ]] && ok "without agent's directory the state is on stderr and the command runs" \
  || nope "without agent's directory the state is on stderr and the command runs" "status $st, output: $out"
mv "$S/secrets/gh.token" "$S/secrets/gh.token.kept"
out=$(gh_env "$GH_PROV" -- bash -c 'echo ran' 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"no terminal to ask on"*"$S/secrets/gh.token"* && "$out" != *ran* ]] \
  && ok "no token file and no terminal: stops and names the file" \
  || nope "no token file and no terminal: stops and names the file" "status $st, output: $out"
if command -v script >/dev/null 2>&1; then
  # script gives the provisioner a terminal; the token is typed into it.
  gh_response 200 "$(in_days +30)"
  out=$(cd "$S" && printf 'PROMPTED456\n' | XDG_RUNTIME_DIR="$S/run" AGENT_SECRETS_DIR="$S/secrets" \
    PATH="$S/bin:$PATH" script -qec "'$GH_PROV' -- bash -c 'echo tok=\$GH_TOKEN'" /dev/null 2>&1)
  [[ "$out" == *"tok=PROMPTED456"* && "$(cat "$S/secrets/gh.token" 2>/dev/null)" == PROMPTED456 \
     && "$(stat -c %a "$S/secrets/gh.token" 2>/dev/null)" == 600 ]] \
    && ok "no token file, with a terminal: asks, writes the file with mode 600, runs the command" \
    || nope "no token file, with a terminal: asks, writes the file with mode 600, runs the command" "$out"
  gh_response 401
  out=$(cd "$S" && printf 'REPLACED789\n' | XDG_RUNTIME_DIR="$S/run" AGENT_SECRETS_DIR="$S/secrets" \
    PATH="$S/bin:$PATH" script -qec "'$GH_PROV' -- bash -c 'echo tok=\$GH_TOKEN'" /dev/null 2>&1)
  [[ "$out" == *"refuses the stored token"*"tok=REPLACED789"* && "$(cat "$S/secrets/gh.token")" == REPLACED789 ]] \
    && ok "refused token, with a terminal: asks for a new one and replaces the file" \
    || nope "refused token, with a terminal: asks for a new one and replaces the file" "$out"
  rm -f "$S/secrets/gh.token"
  # Another project's token: profiles/<profile>/secrets, as agent lays them out.
  P=$(new_fixture)
  mkdir -p "$P/profiles/alpha/secrets" "$P/profiles/beta/secrets" "$P/profiles/gamma/secrets"
  printf 'BETATOKEN321\n' > "$P/profiles/beta/secrets/gh.token"
  gh_response 200 "$(in_days +30)"
  out=$(cd "$S" && printf '1\n' | XDG_RUNTIME_DIR="$S/run" AGENT_SECRETS_DIR="$P/profiles/alpha/secrets" \
    PATH="$S/bin:$PATH" script -qec "'$GH_PROV' -- bash -c 'echo tok=\$GH_TOKEN'" /dev/null 2>&1)
  [[ "$out" == *"Other projects have one"*"1) beta"* && "$out" != *gamma* && "$out" == *"tok=BETATOKEN321"* \
     && "$(cat "$P/profiles/alpha/secrets/gh.token" 2>/dev/null)" == BETATOKEN321 \
     && "$(stat -c %a "$P/profiles/alpha/secrets/gh.token" 2>/dev/null)" == 600 ]] \
    && ok "no token file: lists other projects' tokens; a number copies that token with mode 600" \
    || nope "no token file: lists other projects' tokens; a number copies that token with mode 600" "$out"
  gh_response 401
  out=$(cd "$S" && printf 'NEWTOKEN654\n' | XDG_RUNTIME_DIR="$S/run" AGENT_SECRETS_DIR="$P/profiles/alpha/secrets" \
    PATH="$S/bin:$PATH" script -qec "'$GH_PROV' -- bash -c 'echo tok=\$GH_TOKEN'" /dev/null 2>&1)
  [[ "$out" == *"refuses the stored token"* && "$out" != *"Other projects have one"* && "$out" == *"tok=NEWTOKEN654"* ]] \
    && ok "refused token: another project's token with the same content is not offered" \
    || nope "refused token: another project's token with the same content is not offered" "$out"
else
  skip "token prompt on a terminal" "the command script is not installed"
fi
mv "$S/secrets/gh.token.kept" "$S/secrets/gh.token"
out=$(gh_env env -u AGENT_SECRETS_DIR "$GH_PROV" -- true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"AGENT_SECRETS_DIR is unset"* ]] && ok "gh: stops outside agent" \
  || nope "gh: stops outside agent" "status $st, output: $out"
out=$(gh_env "$GH_PROV" --token=SECRETVALUE9 -- true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"unknown setting --token"* && "$out" != *SECRETVALUE9* ]] && ok "gh: a setting stops, its value is not printed" \
  || nope "gh: a setting stops, its value is not printed" "status $st, output: $out"

# agent: the secrets directory.
D=$(new_fixture)
out=$(XDG_RUNTIME_DIR="$R" run_agent "$D" $'command = bash -c\nklod = no' \
  'echo "dir=$AGENT_SECRETS_DIR mode=$(stat -c %a "$AGENT_SECRETS_DIR") lib=$AGENT_LIB_DIR"')
[[ "$out" == *"dir=$XCONF/claude-agent/profiles/"*"/secrets mode=700 lib=$ROOT/lib"* ]] \
  && ok "agent creates the project's secrets directory with mode 700 and exports it" \
  || nope "agent creates the project's secrets directory with mode 700 and exports it" "$out"
echo

echo "[github-mcp] bridge and server stand-ins (no GitHub call)"
GM_PROV="$ROOT/provisioners/github-mcp"
M=$(new_fixture)
mkdir "$M/bin" "$M/prompt" "$M/run" "$M/secrets"
printf 'MCPTOKEN123\n' > "$M/secrets/github-mcp.token"
REAL_CURL=$(command -v curl)
# Stand-in curl: answers the token check; every other request goes to curl.
cat > "$M/bin/curl" <<EOF
#!/bin/bash
for a in "\$@"; do
  if [[ "\$a" == */rate_limit ]]; then
    printf 'HTTP/2 200\r\ngithub-authentication-token-expiration: %s\r\n\r\n' "$(in_days +30)"
    exit 0
  fi
done
exec "$REAL_CURL" "\$@"
EOF
printf '#!/bin/bash\nexit 0\n' > "$M/bin/github-mcp-server"
# Stand-in bridge: records its arguments and whether it has the token, then
# answers POST with 200 for the API key of --apiKeyFile and 401 otherwise.
cat > "$M/bin/supergateway" <<EOF
#!/usr/bin/env python3
import sys, os, http.server
a = sys.argv[1:]
open("$M/bridge-args", "w").write(" ".join(a) + "\n")
open("$M/bridge-token", "w").write(os.environ.get("GITHUB_PERSONAL_ACCESS_TOKEN", "") + "\n")
if os.path.exists("$M/bridge-fail"):
    sys.exit(3)
port = int(a[a.index("--port") + 1])
key = open(a[a.index("--apiKeyFile") + 1]).read().strip()
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        ok = self.headers.get("Authorization") == "Bearer " + key
        self.send_response(200 if ok else 401)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"{}")
    def log_message(self, *x):
        pass
http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
EOF
# Stand-in claude: records its calls; `mcp get` succeeds when the entry file
# exists, `mcp add-json` creates it.
cat > "$M/bin/claude" <<EOF
#!/bin/bash
echo "claude \$*" >> "$M/claude-calls"
case "\$1 \$2" in
  "mcp get") [[ -f "$M/entry" ]] ;;
  "mcp add-json") printf '%s\n' "\$*" > "$M/entry" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$M/bin/curl" "$M/bin/github-mcp-server" "$M/bin/supergateway" "$M/bin/claude"
gm_run() {
  (cd "$M" && setsid -w env XDG_RUNTIME_DIR="$M/run" AGENT_SECRETS_DIR="$M/secrets" \
    AGENT_STARTUP_PROMPT_DIR="$M/prompt" PATH="$M/bin:$PATH" "$GM_PROV" "$@" 2>&1)
}
probe='echo "url=$AGENT_GITHUB_MCP_URL"
env | grep -c MCPTOKEN123 | sed "s/^/token-in-env=/"
curl -s -o /dev/null -w "with-key=%{http_code}\n" -X POST "$AGENT_GITHUB_MCP_URL" -H "Authorization: Bearer $AGENT_GITHUB_MCP_KEY" -d "{}"
curl -s -o /dev/null -w "without-key=%{http_code}\n" -X POST "$AGENT_GITHUB_MCP_URL" -d "{}"
pgrep -f "$PWD/bin/supergateway" >/dev/null && echo bridge-runs'
out=$(gm_run -- bash -c "$probe")
[[ "$out" == *"url=http://127.0.0.1:"*"/mcp"* && "$out" == *"with-key=200"* && "$out" == *"without-key=401"* && "$out" == *bridge-runs* ]] \
  && ok "the command gets the URL and the API key, and the bridge answers only with the key" \
  || nope "the command gets the URL and the API key, and the bridge answers only with the key" "$out"
[[ "$out" == *"token-in-env=0"* && "$(cat "$M/bridge-token")" == MCPTOKEN123 && "$(cat "$M/bridge-args")" != *MCPTOKEN123* ]] \
  && ok "the token is in the bridge's environment, not in its arguments and not in the command's environment" \
  || nope "the token is in the bridge's environment, not in its arguments and not in the command's environment" "$out; args: $(cat "$M/bridge-args")"
args=$(cat "$M/bridge-args")
[[ "$args" == *"--stdio $M/bin/github-mcp-server stdio --read-only --toolsets=repos,issues,pull_requests,actions,dependabot"* \
   && "$args" == *"--host 127.0.0.1"* && "$args" == *"--apiKeyFile"* && "$args" == *"--exitWithProcess"* ]] \
  && ok "the server runs read-only with the default toolsets; the bridge listens on 127.0.0.1 with an API key" \
  || nope "the server runs read-only with the default toolsets; the bridge listens on 127.0.0.1 with an API key" "$args"
[[ "$(cat "$M/entry")" == *'mcp add-json -s local agent-github {"type":"http","url":"${AGENT_GITHUB_MCP_URL}","headers":{"Authorization":"Bearer ${AGENT_GITHUB_MCP_KEY}"}}'* ]] \
  && ok "the first run adds the MCP server entry, which names the two variables" \
  || nope "the first run adds the MCP server entry, which names the two variables" "$(cat "$M/entry" 2>&1)"
: > "$M/claude-calls"
gm_run -- true >/dev/null
[[ "$(cat "$M/claude-calls")" == "claude mcp get agent-github" ]] \
  && ok "a later run finds the entry and does not add it again" \
  || nope "a later run finds the entry and does not add it again" "$(cat "$M/claude-calls")"
sleep 0.5
[[ -z "$(pgrep -f "$M/bin/supergateway")" && -z "$(find "$M/run" -type f)" ]] \
  && ok "after the command the bridge is stopped and the run's files are removed" \
  || nope "after the command the bridge is stopped and the run's files are removed" "$(pgrep -af "$M/bin/supergateway"; find "$M/run" -type f)"
touch "$M/bridge-fail"
out=$(gm_run -- bash -c 'echo ran'); st=$?
[[ $st -eq 0 && "$out" == *"exited at start"*ran* && "$(cat "$M/prompt/github-mcp.server.md" 2>/dev/null)" == *"not available"* ]] \
  && ok "the bridge exits at start: the command runs and a startup prompt item says so" \
  || nope "the bridge exits at start: the command runs and a startup prompt item says so" "status $st, output: $out"
rm -f "$M/bridge-fail" "$M/prompt/github-mcp.server.md"
out=$(gm_run --server=no-such-mcp-server -- true); st=$?
[[ $st -ne 0 && "$out" == *"no-such-mcp-server is not installed"* ]] && ok "github-mcp: a missing server stops" \
  || nope "github-mcp: a missing server stops" "status $st, output: $out"
out=$(gm_run --toolsets='repos;rm' -- true); st=$?
[[ $st -ne 0 && "$out" == *"toolsets must be names"* ]] && ok "github-mcp: a malformed toolsets list stops" \
  || nope "github-mcp: a malformed toolsets list stops" "status $st, output: $out"
echo

echo "[install] lib/agent-install with stand-ins for pacman, yay, paru and curl"
T=$(new_fixture)
mkdir "$T/bin" "$T/data" "$T/src"
# The program to install is fakeprog, which no system has. The release
# archive and its checksum file are made here; the stand-in curl copies them.
printf '#!/bin/bash\necho fakeprog-from-archive\n' > "$T/src/fakeprog"
chmod +x "$T/src/fakeprog"
tar -czf "$T/fakeprog.tar.gz" -C "$T/src" fakeprog
(cd "$T" && sha256sum fakeprog.tar.gz > sums.txt)
printf '#!/bin/bash\nexit 1\n' > "$T/bin/pacman"
cat > "$T/bin/yay" <<EOF
#!/bin/bash
echo "yay \$*" >> "$T/calls"
[[ -f "$T/aur-has-it" ]] || exit 1
if [[ "\$1" == -Si ]]; then [[ "\$2" == fakeprog-bin ]]; exit; fi
if [[ "\$1" == -S && "\$2" == fakeprog-bin ]]; then
  printf '#!/bin/bash\necho fakeprog-from-aur\n' > "$T/bin/fakeprog"; chmod +x "$T/bin/fakeprog"; exit 0
fi
exit 1
EOF
printf '#!/bin/bash\nexit 1\n' > "$T/bin/paru"
cat > "$T/bin/curl" <<EOF
#!/bin/bash
out=; url=
while [[ \$# -gt 0 ]]; do
  case "\$1" in -o) out=\$2; shift ;; http*) url=\$1 ;; esac
  shift
done
case "\$url" in
  */fakeprog.tar.gz) cp "$T/fakeprog.tar.gz" "\$out" ;;
  */sums.txt) cp "$T/sums.txt" "\$out" ;;
  *) exit 22 ;;
esac
EOF
cat > "$T/driver" <<EOF
#!/bin/bash
say() { echo "say: \$*" >&2; }
die() { echo "die: \$*" >&2; exit 1; }
source "$ROOT/lib/agent-install"
agent_install fakeprog 1.0 https://example.invalid/fakeprog.tar.gz https://example.invalid/sums.txt fakeprog-bin fakeprog
echo "program=\$AGENT_PROGRAM"
"\$AGENT_PROGRAM"
EOF
chmod +x "$T/bin/pacman" "$T/bin/yay" "$T/bin/paru" "$T/bin/curl" "$T/driver"
# install_run <typed answers>: the driver on a terminal made by script.
install_run() {
  (cd "$T" && printf "$1" | XDG_DATA_HOME="$T/data" PATH="$T/bin:/usr/bin:/bin" \
    script -qec "$T/driver" /dev/null 2>&1)
}
if command -v script >/dev/null 2>&1; then
  out=$(cd "$T" && XDG_DATA_HOME="$T/data" PATH="$T/bin:/usr/bin:/bin" setsid -w "$T/driver" 2>&1); st=$?
  [[ $st -ne 0 && "$out" == *"no terminal to ask on"* && ! -e "$T/bin/fakeprog" && -z "$(ls -A "$T/data")" ]] \
    && ok "not installed and no terminal: stops, installs nothing" \
    || nope "not installed and no terminal: stops, installs nothing" "status $st, output: $out"
  out=$(install_run 'n\n')
  [[ "$out" == *"die: fakeprog is needed and was not installed"* && -z "$(ls -A "$T/data")" ]] \
    && ok "the download is declined: stops, installs nothing" \
    || nope "the download is declined: stops, installs nothing" "$out"
  out=$(install_run 'y\n')
  [[ "$out" == *"program=$T/data/claude-agent/tools/fakeprog-1.0/fakeprog"*"fakeprog-from-archive"* \
     && "$(stat -c %a "$T/data/claude-agent/tools/fakeprog-1.0/fakeprog")" == 755 ]] \
    && ok "no package: the release archive is checked and installed into the tools directory" \
    || nope "no package: the release archive is checked and installed into the tools directory" "$out"
  out=$(cd "$T" && XDG_DATA_HOME="$T/data" PATH="$T/bin:/usr/bin:/bin" setsid -w "$T/driver" 2>&1)
  [[ "$out" == *"program=$T/data/claude-agent/tools/fakeprog-1.0/fakeprog"* && "$out" != *"not installed"* ]] \
    && ok "the next run uses the tools directory without asking" \
    || nope "the next run uses the tools directory without asking" "$out"
  rm -rf "$T/data/claude-agent"
  printf 'x' >> "$T/fakeprog.tar.gz"
  out=$(install_run 'y\n')
  [[ "$out" == *"checksum of fakeprog.tar.gz does not match"* && ! -e "$T/data/claude-agent" ]] \
    && ok "a checksum mismatch stops, installs nothing" \
    || nope "a checksum mismatch stops, installs nothing" "$out"
  touch "$T/aur-has-it"
  out=$(install_run 'y\n')
  [[ "$out" == *"yay -S fakeprog-bin"*"program=$T/bin/fakeprog"*"fakeprog-from-aur"* && "$(cat "$T/calls")" == *"yay -S fakeprog-bin"* ]] \
    && ok "an AUR package exists: asks, installs it with yay, uses the program from PATH" \
    || nope "an AUR package exists: asks, installs it with yay, uses the program from PATH" "$out"
  : > "$T/calls"
  out=$(cd "$T" && XDG_DATA_HOME="$T/data" PATH="$T/bin:/usr/bin:/bin" setsid -w "$T/driver" 2>&1)
  [[ "$out" == *"program=$T/bin/fakeprog"* && ! -s "$T/calls" ]] \
    && ok "a program on PATH is used; no package manager is called" \
    || nope "a program on PATH is used; no package manager is called" "$out; calls: $(cat "$T/calls")"
else
  skip "lib/agent-install" "the command script is not installed"
fi
echo

echo "[aws] argument checks (no AWS call)"
AWS_PROV="$ROOT/provisioners/aws"
out=$("$AWS_PROV" --region=eu-central-1 -- true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"role_arn is required"* ]] && ok "aws: role_arn is required" \
  || nope "aws: role_arn is required" "status $st, output: $out"
out=$("$AWS_PROV" --role_arn=x --region=y --colour=red -- true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"unknown setting --colour=red"* ]] && ok "aws: unknown setting stops" \
  || nope "aws: unknown setting stops" "status $st, output: $out"
out=$("$AWS_PROV" --role_arn=x --region=y --config_file=/nonexistent/agent-test -- true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"does not exist"* ]] && ok "aws: missing config_file stops" \
  || nope "aws: missing config_file stops" "status $st, output: $out"
out=$("$AWS_PROV" --role_arn=x --region=y 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"usage"* ]] && ok "aws: missing -- <command> stops" \
  || nope "aws: missing -- <command> stops" "status $st, output: $out"
echo

echo "[last-window] watchdog, with window reports sent over D-Bus"
LW="$ROOT/provisioners/last-window"
W=$(new_fixture)

# lw_start <settings...>: starts last-window --kwin=no on a command that
# writes its pid to $W/pid and sleeps; sets LW_PID and CHILD_PID.
lw_start() {
  rm -f "$W/pid" "$W/out"
  "$LW" --kwin=no "$@" -- bash -c 'echo $$ > "$0"; exec sleep 60' "$W/pid" 2>"$W/out" &
  LW_PID=$!
  for _ in $(seq 50); do [[ -s "$W/pid" ]] && break; sleep 0.1; done
  CHILD_PID=$(cat "$W/pid" 2>/dev/null)
}
# lw_report <pids>: sends one window report to the running watchdog.
lw_report() {
  dbus-send --session --type=method_call --dest="org.klod.agent.lastwindow.p$LW_PID" \
    / org.klod.Agent.Windows "string:$1"
}
# lw_wait <seconds>: waits for the watchdog to exit; sets st to its status,
# or to "running" after <seconds>.
lw_wait() {
  for _ in $(seq $(( $1 * 10 ))); do
    kill -0 "$LW_PID" 2>/dev/null || { wait "$LW_PID"; st=$?; return; }
    sleep 0.1
  done
  st=running
}

lw_start --grace=0.5 --term_timeout=1
lw_report "$CHILD_PID"; lw_report ""
lw_wait 4
[[ "$st" == 143 ]] && ok "last window closed: the tree gets SIGTERM, status 143" \
  || { nope "last window closed: the tree gets SIGTERM, status 143" "status $st, output: $(cat "$W/out")"; kill "$CHILD_PID" "$LW_PID" 2>/dev/null; }

lw_start --grace=0.5
lw_report ""; lw_report "1"
lw_wait 2
[[ "$st" == running ]] && ok "no kill before the tree's first window" \
  || nope "no kill before the tree's first window" "status $st"
lw_report "$CHILD_PID"; sleep 0.2; lw_report ""; sleep 0.2; lw_report "$CHILD_PID"
lw_wait 2
[[ "$st" == running ]] && ok "a window back within the grace period cancels the kill" \
  || nope "a window back within the grace period cancels the kill" "status $st"
kill "$CHILD_PID" 2>/dev/null
lw_wait 3
[[ "$st" == 143 ]] && ok "the command's exit ends the watchdog with its status" \
  || nope "the command's exit ends the watchdog with its status" "status $st"

lw_start --grace=0.5 --term_timeout=1
lw_wait 13
[[ "$st" == 143 && "$(cat "$W/out")" == *"no window report"* ]] \
  && ok "no window report in 10 s: the tree is killed" \
  || { nope "no window report in 10 s: the tree is killed" "status $st, output: $(cat "$W/out")"; kill "$CHILD_PID" "$LW_PID" 2>/dev/null; }

# The window owner gets SIGTERM; its child, which ignores SIGTERM, gets
# SIGKILL after term_timeout.
rm -f "$W/pid" "$W/pid2" "$W/out"
"$LW" --kwin=no --grace=0.3 --term_timeout=1 -- bash -c \
  'bash -c "trap \"\" TERM; echo \$\$ > \"$1\"; while :; do sleep 0.1; done" x "$1" & echo $$ > "$0"; wait' \
  "$W/pid" "$W/pid2" 2>"$W/out" &
LW_PID=$!
for _ in $(seq 50); do [[ -s "$W/pid" && -s "$W/pid2" ]] && break; sleep 0.1; done
CHILD_PID=$(cat "$W/pid"); GRAND_PID=$(cat "$W/pid2")
lw_report "$CHILD_PID"; lw_report ""
sleep 0.7
kill -0 "$GRAND_PID" 2>/dev/null && ok "SIGTERM goes to the window owner, not to its children" \
  || nope "SIGTERM goes to the window owner, not to its children" "child died early; $(cat "$W/out")"
lw_wait 4
kill -0 "$GRAND_PID" 2>/dev/null \
  && { nope "processes left after term_timeout get SIGKILL" "pid $GRAND_PID alive, status $st; $(cat "$W/out")"; kill -9 "$GRAND_PID"; } \
  || ok "processes left after term_timeout get SIGKILL"

out=$("$LW" --colour=red -- true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"unknown setting --colour=red"* ]] && ok "last-window: unknown setting stops" \
  || nope "last-window: unknown setting stops" "status $st, output: $out"
echo

echo "[sideshow] one container per run, one run per .agentrc, launcher in npm's global bin directory (stand-ins)"
SS="$ROOT/provisioners/sideshow"
S=$(new_fixture)
mkdir -p "$S/path" "$S/prefix" "$S/run"
# Stand-in npm: answers `npm config get prefix` with the fixture prefix.
cat > "$S/path/npm" <<EOF
#!/bin/bash
[[ "\$*" == "config get prefix" ]] && { echo "$S/prefix"; exit 0; }
echo "unexpected npm call: \$*" >&2; exit 9
EOF
# Stand-in docker: records the call. "run" starts an HTTP server on the
# published host port and remembers it under the container's name; "rm"
# stops it; "inspect" says whether it exists.
cat > "$S/path/docker" <<EOF
#!/bin/bash
echo "docker \$*" >> "$S/calls"
cmd=\$1; shift
case "\$cmd" in
  run)
    name=; port=
    while [[ \$# -gt 0 ]]; do
      case "\$1" in
        --name) name=\$2; shift ;;
        -p) port=\${2#127.0.0.1:}; port=\${port%%:*}; shift ;;
      esac
      shift
    done
    mkdir -p "$S/www" "$S/containers"
    setsid python3 -m http.server "\$port" --bind 127.0.0.1 --directory "$S/www" > /dev/null 2>&1 &
    echo \$! > "$S/containers/\$name"
    echo fake-container-id ;;
  rm)
    name=\${@: -1}
    [[ -f "$S/containers/\$name" ]] && kill "\$(cat "$S/containers/\$name")" 2>/dev/null
    rm -f "$S/containers/\$name" ;;
  inspect)
    name=\${@: -1}
    [[ -f "$S/containers/\$name" ]] && echo true || exit 1 ;;
esac
EOF
# Stand-in npx, for plain mode: records the call and answers HTTP on --port.
cat > "$S/path/npx" <<EOF
#!/bin/bash
echo "npx \$*" >> "$S/calls"
port=
while [[ \$# -gt 0 ]]; do [[ "\$1" == --port ]] && port=\$2; shift; done
mkdir -p "$S/www"
exec python3 -m http.server "\$port" --bind 127.0.0.1 --directory "$S/www" > /dev/null 2>&1
EOF
chmod +x "$S/path/npm" "$S/path/docker" "$S/path/npx"
LAUNCHER="$S/prefix/bin/sideshow"
D1="$S/proj1"; D2="$S/proj2"; D3="$S/proj3"
# ss_run <dir> [VAR=value | --setting=value]... -- <command...>: runs the
# provisioner in <dir> with the stand-ins first on PATH and its per-run
# files in the fixture.
ss_run() {
  local dir="$1" envs=() settings=()
  shift
  while [[ "$1" != "--" ]]; do
    if [[ "$1" == --* ]]; then settings+=("$1"); else envs+=("$1"); fi
    shift
  done
  shift
  mkdir -p "$dir"
  env -C "$dir" -u ZUU_SHELL_CONFIGURED XDG_RUNTIME_DIR="$S/run" XDG_CACHE_HOME="$S/cache" PATH="$S/path:$PATH" \
    "${envs[@]}" "$SS" "${settings[@]}" -- "$@"
}
listens() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }
# What the command reports: the URL it was given and whether the server answers.
REPORT='p=${SIDESHOW_URL##*:}; (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null && up=up || up=down; echo "$SIDESHOW_URL $AGENT_SIDESHOW_URL $up"'

: > "$S/calls"
out=$(ss_run "$D1" ZUU_SHELL_CONFIGURED=1 -- bash -c "$REPORT" 2>/dev/null); st=$?
read -r url aurl up <<< "$out"
port=${url##*:}
[[ $st -eq 0 && "$url" == http://127.0.0.1:* && "$aurl" == "$url" && "$up" == up ]] \
  && grep -q "^docker run -d .* -p 127.0.0.1:$port:8228 .* -v $D1/data/sideshow:/sideshow-home/.sideshow --entrypoint npx node:22-slim -y sideshow serve --port 8228 --host 0.0.0.0$" "$S/calls" \
  && ! grep -q '^npx' "$S/calls" \
  && ok "sideshow: in a zuu shell it starts the server in a container on a free port, default data directory and image" \
  || nope "sideshow: in a zuu shell it starts the server in a container on a free port, default data directory and image" "status $st, output: $out, calls: $(tr '\n' ';' < "$S/calls")"
sleep 0.3
! listens "$port" && grep -q '^docker rm -f agent-sideshow-' "$S/calls" \
  && [[ -z "$(find "$S/run/agent-provision-sideshow" -mindepth 1 -type d 2>/dev/null)" && -z "$(ls -A "$S/containers")" ]] \
  && ok "sideshow: after the command exits the container is removed and no per-run directory is left" \
  || nope "sideshow: after the command exits the container is removed and no per-run directory is left" "port $port, left: $(ls -A "$S/run/agent-provision-sideshow" "$S/containers" 2>/dev/null | tr '\n' ' ')"
[[ -d "$D1/data/sideshow" ]] && ok "sideshow: the default data directory ./data/sideshow is created next to .agentrc" \
  || nope "sideshow: the default data directory ./data/sideshow is created next to .agentrc" "$(ls -A "$D1" 2>&1)"
[[ -d "$S/cache/agent-provision-sideshow/npm" ]] \
  && grep -q "^docker run -d .* -e npm_config_cache=/npm-cache -e npm_config_prefer_offline=true .* -v $S/cache/agent-provision-sideshow/npm:/npm-cache " "$S/calls" \
  && ok "sideshow: the container's npm cache is a host directory under XDG_CACHE_HOME, and npm prefers the cache" \
  || nope "sideshow: the container's npm cache is a host directory under XDG_CACHE_HOME, and npm prefers the cache" "calls: $(tr '\n' ';' < "$S/calls")"

: > "$S/calls"
out=$(ss_run "$D1" ZUU_SHELL_CONFIGURED=1 --data_dir="$S/elsewhere/db" --image=some/image:1 -- true 2>&1); st=$?
[[ $st -eq 0 && -d "$S/elsewhere/db" ]] \
  && grep -q "^docker run -d .* -v $S/elsewhere/db:/sideshow-home/.sideshow --entrypoint npx some/image:1 " "$S/calls" \
  && ok "sideshow: data_dir and image settings are used" \
  || nope "sideshow: data_dir and image settings are used" "status $st, output: $out, calls: $(tr '\n' ';' < "$S/calls")"

: > "$S/calls"
out=$(ss_run "$D1" ZUU_SHELL_CONFIGURED=1 -- bash -c "$REPORT; stat -c %a '$LAUNCHER'; tail -1 '$LAUNCHER'" 2>/dev/null); st=$?
[[ $st -eq 0 && "$(sed -n 1p <<< "$out")" == *" up" && "$(sed -n 2p <<< "$out")" == 755 \
   && "$(sed -n 3p <<< "$out")" == 'exec nave use node-modern npx -y sideshow "$@"' ]] \
  && ok "sideshow: in a zuu shell it installs the launcher (755)" \
  || nope "sideshow: in a zuu shell it installs the launcher (755)" "status $st, output: $out"
[[ ! -e "$LAUNCHER" ]] && ok "sideshow: the launcher is removed when the only run exits" \
  || nope "sideshow: the launcher is removed when the only run exits" "$(ls -la "$LAUNCHER" 2>&1)"

# One run per .agentrc; runs for two directories at once have two servers.
rm -f "$S/a.out" "$S/b.out"
ss_run "$D1" ZUU_SHELL_CONFIGURED=1 -- bash -c "$REPORT > '$S/a.out'; sleep 3" 2>/dev/null &
A_PID=$!
for _ in $(seq 50); do [[ -s "$S/a.out" ]] && break; sleep 0.1; done
out=$(ss_run "$D1" ZUU_SHELL_CONFIGURED=1 -- echo SECOND-RAN 2>&1); st=$?
[[ $st -ne 0 && "$out" != *SECOND-RAN* && "$out" == *"another agent run for $D1/.agentrc is active"* ]] \
  && ok "sideshow: a second run for the same .agentrc stops with an error and runs nothing" \
  || nope "sideshow: a second run for the same .agentrc stops with an error and runs nothing" "status $st, output: $out"
ss_run "$D2" ZUU_SHELL_CONFIGURED=1 -- bash -c "$REPORT > '$S/b.out'; sleep 1" 2>/dev/null
read -r a_url _ a_up < "$S/a.out"; read -r b_url _ b_up < "$S/b.out"
[[ -n "$a_url" && -n "$b_url" && "$a_url" != "$b_url" && "$a_up" == up && "$b_up" == up ]] \
  && ok "sideshow: runs for two directories at once have two servers on different ports" \
  || nope "sideshow: runs for two directories at once have two servers on different ports" "a: $a_url $a_up, b: $b_url $b_up"
[[ -e "$LAUNCHER" ]] && listens "${a_url##*:}" && ! listens "${b_url##*:}" \
  && ok "sideshow: when one run exits, the other keeps its server and the launcher" \
  || nope "sideshow: when one run exits, the other keeps its server and the launcher" "launcher: $(ls "$LAUNCHER" 2>&1)"
wait "$A_PID"
sleep 0.3
[[ ! -e "$LAUNCHER" ]] && ! listens "${a_url##*:}" \
  && ok "sideshow: when the last run exits, its server and the launcher are gone" \
  || nope "sideshow: when the last run exits, its server and the launcher are gone" "launcher: $(ls "$LAUNCHER" 2>&1)"
out=$(ss_run "$D1" ZUU_SHELL_CONFIGURED=1 -- echo AGAIN 2>/dev/null); st=$?
[[ $st -eq 0 && "$out" == AGAIN ]] && ok "sideshow: after the first run exits, a new run for that .agentrc starts" \
  || nope "sideshow: after the first run exits, a new run for that .agentrc starts" "status $st, output: $out"

ss_run "$D1" ZUU_SHELL_CONFIGURED=1 -- bash -c 'exit 7' 2>/dev/null; st=$?
[[ $st -eq 7 ]] && ok "sideshow: exits with the command's status" \
  || nope "sideshow: exits with the command's status" "status $st"

# The provisioner is killed with SIGKILL: the watcher removes the container.
rm -f "$S/k.out"
# The command's parent is the provisioner.
rm -f "$S/k.pid" "$S/k.ppid"
ss_run "$D1" ZUU_SHELL_CONFIGURED=1 -- bash -c "$REPORT > '$S/k.out'; echo \$PPID > '$S/k.ppid'; echo \$\$ > '$S/k.pid'; exec sleep 30" 2>/dev/null &
K_JOB=$!
for _ in $(seq 50); do [[ -s "$S/k.pid" ]] && break; sleep 0.1; done
read -r k_url _ _ < "$S/k.out"
kill -KILL "$(cat "$S/k.ppid" 2>/dev/null)" 2>/dev/null; wait "$K_JOB" 2>/dev/null
gone=no
for _ in $(seq 50); do listens "${k_url##*:}" || { gone=yes; break; }; sleep 0.1; done
[[ -n "$k_url" && "$gone" == yes ]] && ok "sideshow: a killed provisioner leaves no container (watcher)" \
  || nope "sideshow: a killed provisioner leaves no container (watcher)" "url: $k_url, gone: $gone"
sleep 0.5
[[ ! -e "$LAUNCHER" && -z "$(find "$S/run/agent-provision-sideshow" -mindepth 1 -type d 2>/dev/null)" ]] \
  && ok "sideshow: a killed provisioner leaves no launcher and no per-run directory (watcher)" \
  || nope "sideshow: a killed provisioner leaves no launcher and no per-run directory (watcher)" "launcher: $(ls "$LAUNCHER" 2>&1); dirs: $(find "$S/run/agent-provision-sideshow" -mindepth 1 -type d 2>/dev/null | tr '\n' ' ')"
kill "$(cat "$S/k.pid" 2>/dev/null)" 2>/dev/null || true
sleep 0.3

# Plain mode (not a zuu shell): the system's npx on plain_port, no container,
# no launcher, no lock, no data directory.
PP=$(python3 -c 'import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
: > "$S/calls"
out=$(ss_run "$D3" --plain_port="$PP" -- bash -c "$REPORT" 2>/dev/null); st=$?
[[ $st -eq 0 && "$out" == "http://127.0.0.1:$PP http://127.0.0.1:$PP up" ]] \
  && grep -q "^npx -y sideshow serve --port $PP --host 127.0.0.1$" "$S/calls" && ! grep -q '^docker' "$S/calls" \
  && [[ ! -e "$LAUNCHER" && ! -e "$D3/data" ]] \
  && ok "sideshow: plain mode starts the server with the system's npx on plain_port: no container, launcher or data directory" \
  || nope "sideshow: plain mode starts the server with the system's npx on plain_port: no container, launcher or data directory" "status $st, output: $out, calls: $(tr '\n' ';' < "$S/calls")"
sleep 0.5
! listens "$PP" && ok "sideshow: plain mode stops its server when the command exits" \
  || nope "sideshow: plain mode stops its server when the command exits" "port $PP still answers"
# Two plain runs for one directory at once: no lock; the second uses the
# server that already answers.
rm -f "$S/p.out"
ss_run "$D3" --plain_port="$PP" -- bash -c "echo started > '$S/p.out'; sleep 3" 2>/dev/null &
P_JOB=$!
for _ in $(seq 50); do [[ -s "$S/p.out" ]] && break; sleep 0.1; done
: > "$S/calls"
out=$(ss_run "$D3" --plain_port="$PP" -- bash -c "$REPORT" 2>&1); st=$?
[[ $st -eq 0 && "$out" == *"already answers"* && "$out" == *" up" ]] && ! grep -q '^npx' "$S/calls" \
  && ok "sideshow: plain mode has no lock; a second run uses the server that already answers" \
  || nope "sideshow: plain mode has no lock; a second run uses the server that already answers" "status $st, output: $out"
listens "$PP" && ok "sideshow: plain mode: the second run's exit leaves the first run's server" \
  || nope "sideshow: plain mode: the second run's exit leaves the first run's server" "port $PP down"
wait "$P_JOB"
sleep 0.5

mkdir -p "$S/prefix/bin"
printf '#!/bin/bash\necho other\n' > "$LAUNCHER"
: > "$S/calls"
out=$(ss_run "$D1" ZUU_SHELL_CONFIGURED=1 -- echo ran 2>&1); st=$?
[[ $st -ne 0 && "$out" != *$'\nran'* && "$out" != ran && "$out" == *"is not this provisioner's file"* \
   && "$(tail -1 "$LAUNCHER")" == 'echo other' ]] && ! grep -q '^docker run' "$S/calls" \
  && ok "sideshow: a foreign file of that name stops the run before any container starts, and stays" \
  || nope "sideshow: a foreign file of that name stops the run before any container starts, and stays" "status $st, output: $out"

out=$("$SS" --port=1 -- true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"unknown setting --port=1"* ]] && ok "sideshow: unknown setting stops" \
  || nope "sideshow: unknown setting stops" "status $st, output: $out"
echo

echo "[klod]"
D=$(new_fixture)
printf 'SECRET_RC_MARKER\n' > "$D/secret.txt"
printf '%s\n' '.agentrc' > "$D/.agentsdeny"
expect "klod = yes stops when .agentsdeny does not list .agentsdeny" 1 \
  "does not list .agentsdeny" "$D" $'command = true'
printf '%s\n' '.agentsdeny' > "$D/.agentsdeny"
expect "klod = yes stops when .agentsdeny does not list .agentrc" 1 \
  "does not list .agentrc" "$D" $'command = true'
if [[ "$(cat /sys/module/apparmor/parameters/enabled 2>/dev/null)" != Y ]]; then
  skip "agent under klod" "AppArmor is not active"
elif ! sudo -n true 2>/dev/null; then
  skip "agent under klod" "sudo needs a password; run sudo -v first"
else
  printf '%s\n' '.agentrc' '.agentsdeny' 'secret.txt' > "$D/.agentsdeny"
  out=$(run_agent "$D" $'command = bash -c\nklod = yes' \
    'printf "%s|" "$KLOD_APPARMOR_PROFILE"; cat secret.txt .agentrc')
  [[ "$out" == *"|"* && "$out" == *klod_* ]] && ok "command runs under klod" \
    || nope "command runs under klod" "$out"
  [[ "$out" != *SECRET_RC_MARKER* && "$out" != *"klod = yes"* ]] \
    && ok "listed files are blocked inside" \
    || nope "listed files are blocked inside" "$out"
  try_docker='socat -T2 - UNIX-CONNECT:/run/docker.sock </dev/null >/dev/null 2>&1; echo "conn=$?"'
  if [[ " $(id -Gn) " != *" docker "* ]]; then
    skip "docker = no under klod" "this user is not in the group docker"
  elif [[ ! -S /run/docker.sock ]] || ! command -v socat >/dev/null 2>&1; then
    skip "docker = no under klod" "/run/docker.sock is absent or socat is not installed"
  else
    out=$(run_agent "$D" $'command = bash -c\nklod = yes' "$try_docker" | tail -n 1)
    [[ "$out" == conn=0 ]] \
      && ok "without docker = no a connection to /run/docker.sock goes through" \
      || nope "without docker = no a connection to /run/docker.sock goes through" "$out"
    out=$(run_agent "$D" $'command = bash -c\nklod = yes\ndocker = no' "$try_docker" | tail -n 1)
    [[ "$out" == conn=* && "$out" != conn=0 ]] \
      && ok "docker = no: a connection to /run/docker.sock fails" \
      || nope "docker = no: a connection to /run/docker.sock fails" "$out"
  fi

  # git = read: a command that reads the repository works, a command that
  # writes to it fails. git config needs no commit, so the fixture has none.
  git -C "$D" init -q
  try_git='git status >/dev/null 2>&1; printf "status=%s " $?; git config klodtest.key v >/dev/null 2>&1; echo "config=$?"'
  out=$(run_agent "$D" $'command = bash -c\nklod = yes' "$try_git" | tail -n 1)
  [[ "$out" == "status=0 config=0" ]] \
    && ok "without git = read a command that changes the repository works" \
    || nope "without git = read a command that changes the repository works" "$out"
  out=$(run_agent "$D" $'command = bash -c\nklod = yes\ngit = read' "$try_git" | tail -n 1)
  [[ "$out" == "status=0 config="* && "$out" != *"config=0" ]] \
    && ok "git = read: git status works, git config fails" \
    || nope "git = read: git status works, git config fails" "$out"

  # exec-grant: under git = read, the bound executable may change the
  # repository and a plain command may not.
  printf 'n\n' > "$D/new"
  out=$(run_agent "$D" $'command = bash -c\nklod = yes\ngit = read\nexec-grant = test/grant-probe git-write' \
    '"$0" new; git config klodtest.key2 v >/dev/null 2>&1; echo "config=$?"' "$ROOT/test/grant-probe" | tail -n 2 | tr '\n' ' ')
  [[ "$out" == "add=0 "* && "$out" != *"config=0"* ]] \
    && ok "exec-grant: the bound executable adds a file, a plain command still cannot change the repository" \
    || nope "exec-grant: the bound executable adds a file, a plain command still cannot change the repository" "$out"

  # Startup prompt: a process inside the sandbox removes a resolved item.
  out=$(run_agent "$D" $'command = bash -c\nklod = yes\nprovision = p3' \
    'rm "$AGENT_STARTUP_PROMPT_DIR/p3.md" && ls -A "$AGENT_STARTUP_PROMPT_DIR" | wc -l' | tail -n 1)
  [[ "$out" == 0 ]] \
    && ok "under klod the command deletes a startup prompt item" \
    || nope "under klod the command deletes a startup prompt item" "$out"
fi
expect "git = read with klod = no stops" 1 "git = read needs klod = yes" \
  "$D" $'command = true\nklod = no\ngit = read'
expect "git = maybe stops" 1 "git must be read or write" \
  "$D" $'command = true\ngit = maybe'
expect "docker = no with klod = no stops" 1 "docker = no needs klod = yes" \
  "$D" $'command = true\nklod = no\ndocker = no'
expect "docker = maybe stops" 1 "docker must be yes or no" \
  "$D" $'command = true\ndocker = maybe'
# Per-project Claude Code config: built from $XSHARED and the profile's
# overrides, exported as CLAUDE_CONFIG_DIR; a run's change is carried back
# into the overrides at the next start.
D=$(new_fixture)
P="${D##*/}"; P="${P//[^A-Za-z0-9_-]/_}"
PDIR="$XCONF/claude-agent/profiles/$P"
out=$(run_agent "$D" $'command = bash -c\nklod = no' \
  'echo "cfg=$CLAUDE_CONFIG_DIR"; printf "{\"k\":1}\n" > "$CLAUDE_CONFIG_DIR/settings.json"')
[[ "$out" == *"cfg=$PDIR/claude-code"* ]] \
  && ok "agent exports the built config as CLAUDE_CONFIG_DIR" \
  || nope "agent exports the built config as CLAUDE_CONFIG_DIR" "$out"
out=$(run_agent "$D" $'command = bash -c\nklod = no' 'jq -c . "$CLAUDE_CONFIG_DIR/settings.json"')
[[ "$(jq -c . "$PDIR/overrides/settings.json" 2>/dev/null)" == '{"k":1}' && "$out" == *'{"k":1}'* ]] \
  && ok "a run's change is carried back into the overrides and rebuilt" \
  || nope "a run's change is carried back into the overrides and rebuilt" "$out"
[[ ! -e "$XSHARED/settings.json" ]] \
  && ok "carry-back leaves the shared input unchanged" \
  || nope "carry-back leaves the shared input unchanged" "$(ls -A "$XSHARED")"
out=$(run_agent "$D" $'command = bash -c\nklod = no\nenv.CLAUDE_CONFIG_DIR = /nonexistent' 'echo "cfg=$CLAUDE_CONFIG_DIR"')
[[ "$out" == *"cfg=/nonexistent"* ]] \
  && ok "env.CLAUDE_CONFIG_DIR in .agentrc turns the build off" \
  || nope "env.CLAUDE_CONFIG_DIR in .agentrc turns the build off" "$out"

expect "exec-grant with klod = no stops" 1 "exec-grant needs klod = yes" \
  "$D" $'command = true\nklod = no\nexec-grant = test/grant-probe git-write'
expect "exec-grant without a right stops" 1 "exec-grant needs <exe> <right>" \
  "$D" $'command = true\nklod = no\nexec-grant = test/grant-probe'
expect "exec-grant with an absolute path stops" 1 "must be a path relative" \
  "$D" $'command = true\nklod = no\nexec-grant = /bin/true git-write'
echo

echo "[artifact-reader]"
# A stand-in busctl on PATH keeps IsEnabled in a file, so the tests never
# change the real session bus.
AR="$ROOT/provisioners/artifact-reader"
AD=$(new_fixture)
mkdir -p "$AD/bin" "$AD/run" "$AD/prompt"
cat > "$AD/bin/busctl" <<'EOF'
#!/bin/bash
case "$2" in
  get-property) echo "b $(cat "$FAKE_A11Y")" ;;
  set-property) echo "$8" > "$FAKE_A11Y" ;;
esac
EOF
chmod 755 "$AD/bin/busctl"
echo false > "$AD/a11y"
ar() { PATH="$AD/bin:$PATH" FAKE_A11Y="$AD/a11y" XDG_RUNTIME_DIR="$AD/run" \
  AGENT_STARTUP_PROMPT_DIR="$AD/prompt" "$AR" "$@"; }

out=$(ar --x=1 -- true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"unknown setting --x=1"* ]] && ok "artifact-reader: unknown setting stops" \
  || nope "artifact-reader: unknown setting stops" "status $st, output: $out"

out=$(ar -- bash -c 'echo "$1|$(cat "$FAKE_A11Y")"; exit 3' _ 2>/dev/null); st=$?
[[ "$out" == "--force-renderer-accessibility|true" ]] \
  && ok "artifact-reader: runs the command with the switch appended and IsEnabled true" \
  || nope "artifact-reader: runs the command with the switch appended and IsEnabled true" "$out"
(( st == 3 )) && ok "artifact-reader: exits with the command's status" \
  || nope "artifact-reader: exits with the command's status" "status $st"
[[ "$(cat "$AD/a11y")" == false && ! -e "$AD/run/klod-a11y/prior" ]] \
  && ok "artifact-reader: sets IsEnabled back after the run" \
  || nope "artifact-reader: sets IsEnabled back after the run" "IsEnabled $(cat "$AD/a11y"); $(ls "$AD/run/klod-a11y")"
[[ -f "$AD/prompt/artifact-reader.md" && "$(stat -c %a "$AD/prompt/artifact-reader.md")" == 644 ]] \
  && grep -q 'atspi-text --title' "$AD/prompt/artifact-reader.md" \
  && ok "artifact-reader: adds the startup prompt item" \
  || nope "artifact-reader: adds the startup prompt item" "$(ls -l "$AD/prompt")"

# Overlapping runs: the first one keeps running until the file go exists.
ar -- bash -c 'while [[ ! -e "$0" ]]; do sleep 0.1; done' "$AD/go" 2>/dev/null &
first=$!
for _ in $(seq 50); do [[ "$(cat "$AD/a11y")" == true ]] && break; sleep 0.1; done
ar -- true 2>/dev/null
mid=$(cat "$AD/a11y")
touch "$AD/go"; wait "$first"
[[ "$mid" == true && "$(cat "$AD/a11y")" == false ]] \
  && ok "artifact-reader: overlapping runs set IsEnabled back only after the last one" \
  || nope "artifact-reader: overlapping runs set IsEnabled back only after the last one" "after the second run: $mid; at the end: $(cat "$AD/a11y")"

echo true > "$AD/a11y"
ar -- true 2>/dev/null
[[ "$(cat "$AD/a11y")" == true ]] && ok "artifact-reader: keeps a value of true found before the run" \
  || nope "artifact-reader: keeps a value of true found before the run" "$(cat "$AD/a11y")"
echo

echo "============================================"
echo "PASS: $PASS   FAIL: $FAIL   SKIP: $SKIP"
if (( FAIL > 0 )); then
  printf 'Failed:\n'
  printf '  - %s\n' "${FAILED_NAMES[@]}"
  exit 1
fi
echo "All tests passed."
exit 0
