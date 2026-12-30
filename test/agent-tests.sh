#!/bin/bash
#
# Test suite for agent and its provisioners: aws argument checks,
# claude-desktop, last-window and sideshow.
#
# Most tests use klod = no and stand-in provisioners, and need neither sudo
# nor AWS. The [klod] tests start klod, which loads an AppArmor profile with
# sudo; they need sudo without a password prompt (run `sudo -v` first) and
# fail otherwise.

set -u

# The suite often runs inside an agent session, whose AGENT_* variables
# (AGENT_CLAUDE_CONFIG, AGENT_STARTUP_PROMPT_DIR, ...) would change what the
# provisioners, hooks and agent under test do. Each test sets the ones it
# needs.
while read -r v; do unset "$v"; done < <(compgen -e | grep '^AGENT_')

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGENT="${AGENT:-$ROOT/agent}"

# Every run is appended to scrap/agent-tests.log (gitignored), and still goes
# to the terminal. A failure stays readable after the terminal output is
# gone.
LOG="$ROOT/scrap/agent-tests.log"
mkdir -p -- "${LOG%/*}" || { echo "FATAL: cannot create ${LOG%/*}" >&2; exit 2; }
exec > >(tee -a -- "$LOG") 2>&1
echo "=== agent-tests $(date '+%Y-%m-%d %H:%M:%S%z') ==="

PASS=0
FAIL=0
FAILED_NAMES=()

ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
# A test that cannot run is a failure: there is no skip category.
nope() { FAIL=$((FAIL+1)); FAILED_NAMES+=("$1"); printf '  FAIL %s\n     %s\n' "$1" "$2"; }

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

echo "[profiles] sections, inheritance, [agent] default, provision edits"
for p in p5 p6 p7; do
  cp "$PROV/p1" "$PROV/$p"
  sed -i "s/p1:/$p:/" "$PROV/$p"
done
D=$(new_fixture)
RC_BASE=$'[agent]\ndefault = b\n\n[a]\nklod = no\ncommand = echo from-a\nenv.AGENT_TEST_X = ax\n\n[b : a]\ncommand = echo from-b\n\n[c : b]\nenv.AGENT_TEST_X = cx\ncommand = printenv AGENT_TEST_X'
expect "no argument runs [agent]'s default" 0 "from-b" "$D" "$RC_BASE"
expect "the first argument selects the profile" 0 "from-a" "$D" "$RC_BASE" a
expect "arguments after -- go to the command" 0 "from-a x y" "$D" "$RC_BASE" a -- x y
expect "-- alone runs the default with arguments" 0 "from-b z" "$D" "$RC_BASE" -- z
expect "a word after the profile without -- stops" 1 "usage: agent [<profile>]" "$D" "$RC_BASE" a x
expect "a child's key replaces the inherited value" 0 "cx" "$D" "$RC_BASE" c
expect "an unknown profile stops and lists the profiles" 1 "no profile q in .agentrc; profiles: a b c" "$D" "$RC_BASE" q
expect "[agent] is not a profile" 1 "no profile agent" "$D" "$RC_BASE" agent
expect "no argument and no default stops" 1 "names no default; profiles: a" "$D" \
  $'[a]\nklod = no\ncommand = true'
expect "a key before the first header stops" 1 ".agentrc:1: a key outside any section" "$D" \
  $'klod = no\n[a]\ncommand = true'
expect "a missing parent stops" 1 "profile a extends z, which does not exist" "$D" \
  $'[a : z]\nklod = no\ncommand = true' a
expect "a cycle stops" 1 "extends itself through its parents" "$D" \
  $'[a : b]\nklod = no\ncommand = true\n[b : a]\nklod = no' a
expect "a section twice stops" 1 "section [a] appears twice" "$D" \
  $'[a]\ncommand = true\n[a]\nklod = no' a
expect "[agent] takes only default" 1 "[agent] takes only 'default = <profile>'" "$D" \
  $'[agent]\nklod = no\n[a]\ncommand = true' a
expect "a key twice in one section stops" 1 "klod is set twice" "$D" \
  $'[a]\nklod = no\nklod = no\ncommand = true' a
expect "a profile without a command stops" 1 "profile a has no command" "$D" \
  $'[a]\nklod = no' a
expect "the key profile stops in a file with sections" 1 "the state directory's key is state" "$D" \
  $'[a]\nklod = no\ncommand = true\nprofile = x' a
name="${D##*/}"; name="${name//[^A-Za-z0-9_-]/_}"
expect "state names the state directory" 0 "s1|$XCONF/claude-agent/profiles/s1" "$D" \
  $'[a]\nklod = no\nstate = s1\ncommand = bash -c' a -- 'echo "$AGENT_PROFILE|$AGENT_PROFILE_DIR"'
expect "ui defaults to claude-desktop; AGENT_RC_PROFILE names the profile" 0 "claude-desktop|a|built" "$D" \
  $'[a]\nklod = no\ncommand = bash -c' a -- 'echo "$AGENT_UI|$AGENT_RC_PROFILE|${AGENT_CLAUDE_CONFIG-}"'
expect "a file without sections has ui claude-desktop and no AGENT_RC_PROFILE" 0 "claude-desktop||" "$D" \
  $'klod = no\ncommand = bash -c' 'echo "$AGENT_UI|$AGENT_RC_PROFILE|"'
out=$(XDG_RUNTIME_DIR="$D" run_agent "$D" $'[a]\nklod = no\nui = openchamber\ncommand = bash -c' a -- \
  'echo "$AGENT_UI|${AGENT_CLAUDE_CONFIG-none}|$AGENT_OPENCODE_CONFIG_DIR"; [[ -d $AGENT_OPENCODE_CONFIG_DIR ]] && echo isdir')
[[ "$out" == *"openchamber|none|$D/agent-opencode/"*$'\nisdir'* ]] \
  && ok "ui = openchamber: no Claude Code config, a per-run OpenCode config directory" \
  || nope "ui = openchamber: no Claude Code config, a per-run OpenCode config directory" "$out"

# prov_order <name> <expected chain lines> <rc>: checks the provisioners'
# order by their output lines.
prov_order() {
  local out
  out=$(run_agent "$D" "$3" a)
  [[ "$out" == *"$2"$'\ncmd'* ]] && ok "$1" || nope "$1" "$out"
}
PB=$'[c]\nklod = no\ncommand = echo cmd\nprovision = p1 $s p2\n[a : c]\n'
prov_order "slots do not appear in the chain" $'p1: \np2: ' "$PB"
prov_order "x:\$s inserts before the slot" $'p1: \np5: \np2: ' "$PB"$'provision: p5:$s'
prov_order "\$s:x inserts after the slot" $'p1: \np5: \np2: ' "$PB"$'provision: $s:p5'
prov_order "x appends" $'p1: \np2: \np5: ' "$PB"$'provision: p5'
prov_order "0:x prepends" $'p5: \np1: \np2: ' "$PB"$'provision: 0:p5'
prov_order "an existing item moves" $'p2: \np1: ' "$PB"$'provision: 0:p2'
prov_order "an existing item moves to the end" $'p2: \np1: ' "$PB"$'provision: p1'
prov_order "\$s:\$new inserts a new slot after \$s" $'p1: \np5: \np6: \np2: ' \
  "$PB"$'provision: $s:$t\nprovision: p6:$t\nprovision: p5:$s'
prov_order "\$new:\$s inserts a new slot before \$s" $'p1: \np6: \np5: \np2: ' \
  "$PB"$'provision: $t:$s\nprovision: p6:$t\nprovision: $t:p5'
prov_order "0:\$new prepends a slot" $'p6: \np1: \np2: ' "$PB"$'provision: 0:$t\nprovision: $t:p6'
prov_order "provision = replaces the inherited list" $'p7: ' "$PB"$'provision = p7'
expect "both slots existing stops" 1 "in \$s:\$s2 exactly one slot must exist" "$D" \
  "$PB"$'provision: $s2\nprovision: $s:$s2' a
expect "neither slot existing stops" 1 "exactly one slot must exist" "$D" \
  "$PB"$'provision: $x:$y' a
expect "an existing slot does not move" 1 "slot \$s exists; slots do not move" "$D" \
  "$PB"$'provision: $s' a
expect "two items stop" 1 "names two items" "$D" "$PB"$'provision: p5:p1' a
expect "x:0 stops" 1 "write 0:p5" "$D" "$PB"$'provision: p5:0' a
expect "a missing slot stops" 1 "no slot \$z" "$D" "$PB"$'provision: p5:$z' a
expect "provision = after an edit stops" 1 "provision = comes before" "$D" \
  "$PB"$'provision: p5\nprovision = p1' a
expect "a name twice in provision = stops" 1 "p1 is listed twice" "$D" \
  $'[a]\nklod = no\ncommand = true\nprovision = p1 p1' a
expect "an unknown provisioner from an edit stops" 1 "no provisioner p9" "$D" "$PB"$'provision: p9' a
echo

echo "[federation] manifest, join pointer, membership and permissive peers"
D=$(new_fixture)
expect "federation with klod = no stops" 1 "federation needs klod = yes" "$D" \
  $'command = true\nklod = no\nfederation = ../missing'
expect "--federation and --no-federation together stop" 1 "cannot be combined" "$D" \
  $'command = true\nklod = no' --federation ../missing --no-federation
out=$(run_agent "$D" $'command = echo solo\nklod = no\nfederation = ../missing' --no-federation); st=$?
[[ $st -eq 0 && "$out" == *solo* ]] \
  && ok "--no-federation ignores the configured federation" \
  || nope "--no-federation ignores the configured federation" "status $st, output: $out"
out=$(run_agent "$D" $'command = true\nklod = yes\nfederation = ../missing'); st=$?
[[ $st -eq 1 && "$out" == *"federation file"*"is not readable"* ]] \
  && ok "an unreadable federation file stops" \
  || nope "an unreadable federation file stops" "status $st, output: $out"

F=$(new_fixture)
mkdir -p "$F/primary"
printf 'member = primary\n' > "$F/.agentfederation"
printf '.agentsdeny\n' > "$F/primary/.agentsdeny"
out=$(run_agent "$F/primary" $'command = true\nklod = yes' --federation ../.agentfederation); st=$?
[[ $st -eq 1 && "$out" == *"does not list .agentrc"* ]] \
  && ok "--federation overrides the configured federation for one run" \
  || nope "--federation overrides the configured federation for one run" "status $st, output: $out"

F=$(new_fixture)
mkdir -p "$F/primary" "$F/other"
printf 'member = other\n' > "$F/.agentfederation"
printf '.agentrc\n.agentsdeny\n' > "$F/primary/.agentsdeny"
out=$(run_agent "$F/primary" $'command = true\nklod = yes\nfederation = ../.agentfederation'); st=$?
[[ $st -eq 1 && "$out" == *"$F/primary is not a member of federation $F/.agentfederation"* \
   && "$out" == *"members: $F/other"* ]] \
  && ok "the project that points to a federation must be a member of it" \
  || nope "the project that points to a federation must be a member of it" "status $st, output: $out"

F=$(new_fixture)
mkdir -p "$F/primary" "$F/peer" "$F/peer2" "$F/norc" "$F/nosub" "$F/nodeny"
cat > "$F/.agentfederation" <<'EOF'
member = primary
member = peer
member = peer2
member = gone
member = norc
member = nosub
member = nodeny
EOF
printf '.agentsdeny\n' > "$F/primary/.agentsdeny"
cat > "$F/peer/.agentrc" <<'EOF'
[common]
federation = ../.agentfederation
[dev : common]
command = true
klod = yes
EOF
printf '.agentrc\n.agentsdeny\n' > "$F/peer/.agentsdeny"
cat > "$F/peer2/.agentrc" <<'EOF'
federation = ../.agentfederation
command = true
klod = yes
EOF
printf '.agentrc\n.agentsdeny\n' > "$F/peer2/.agentsdeny"
cat > "$F/nosub/.agentrc" <<'EOF'
command = true
klod = yes
EOF
printf '.agentsdeny\n' > "$F/nosub/.agentsdeny"
cat > "$F/nodeny/.agentrc" <<'EOF'
federation = ../.agentfederation
command = true
klod = yes
EOF
out=$(run_agent "$F/primary" $'command = true\nklod = yes\nfederation = ../.agentfederation'); st=$?
[[ $st -eq 1 \
   && "$out" == *"member gone: no such directory; ignored"* \
   && "$out" == *"member norc: no .agentrc; ignored"* \
   && "$out" == *"member nosub: .agentrc does not subscribe to this federation; ignored"* \
   && "$out" == *"member nodeny: no .agentsdeny; ignored"* \
   && "$out" != *"member peer:"* && "$out" != *"member peer2:"* \
   && "$out" == *"does not list .agentrc"* ]] \
  && ok "bad peer entries warn and are ignored; subscribed peers stay" \
  || nope "bad peer entries warn and are ignored; subscribed peers stay" "status $st, output: $out"

F=$(new_fixture)
mkdir -p "$F/primary" "$F/peer"
printf 'member = primary\nmember = peer\n' > "$F/.agentfederation"
printf '.agentrc\n.agentsdeny\n' > "$F/primary/.agentsdeny"
cat > "$F/peer/.agentrc" <<'EOF'
[common]
federation = ../.agentfederation
[dev : common]
command = true
klod = yes
EOF
printf '.agentsdeny\n' > "$F/peer/.agentsdeny"
out=$(run_agent "$F/primary" $'command = true\nklod = yes\nfederation = ../.agentfederation'); st=$?
[[ $st -eq 1 && "$out" == *"federation member $F/peer: .agentsdeny does not list .agentrc"* ]] \
  && ok "a subscribed peer's control files must be denied too" \
  || nope "a subscribed peer's control files must be denied too" "status $st, output: $out"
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
out=$(AGENT_STARTUP_PROMPT_DIR='' "$HOOK" </dev/null 2>&1); st=$?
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
  nope "token prompt on a terminal" "the command script is not installed"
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
mkdir "$M/oc"
: > "$M/claude-calls"
AGENT_UI=openchamber AGENT_OPENCODE_CONFIG_DIR="$M/oc" gm_run -- true >/dev/null
frag=$(jq -c '.mcp.servers["agent-github"]' "$M/oc/github-mcp.json" 2>&1)
[[ "$frag" == '{"type":"remote","url":"{env:AGENT_GITHUB_MCP_URL}","oauth":false,"headers":{"Authorization":"Bearer {env:AGENT_GITHUB_MCP_KEY}"}}' \
   && ! -s "$M/claude-calls" ]] \
  && ok "ui = openchamber: an OpenCode fragment that names the two variables; claude is not called" \
  || nope "ui = openchamber: an OpenCode fragment that names the two variables; claude is not called" "$frag; calls: $(cat "$M/claude-calls")"
echo

echo "[opencode-config] run config for OpenCode (stand-in opencode)"
OC="$ROOT/provisioners/opencode-config"
O=$(new_fixture)
mkdir -p "$O/bin" "$O/proj/.claude" "$O/mem" "$O/oc" "$O/prompt"
echo "# index" > "$O/mem/MEMORY.md"
printf '{"autoMemoryDirectory": "%s"}\n' "$O/mem" > "$O/proj/.claude/settings.local.json"
printf '{"mcp":{"servers":{"a":{"type":"remote","url":"u"}}},"instructions":["x.md"]}\n' > "$O/oc/one.json"
printf '{"mcp":{"servers":{"b":{"type":"local","command":["c"]}}}}\n' > "$O/oc/two.json"
# Stand-in opencode: `debug config` records its arguments and lists the file
# of OPENCODE_CONFIG as a config source, unless $O/hide-config exists.
cat > "$O/bin/opencode" <<EOF
#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
if a[:2] != ["debug", "config"]:
    sys.exit(2)
open("$O/debug-args", "w").write(" ".join(a))
sources = [{"type": "document", "path": "/global/opencode.json"}]
if not os.path.exists("$O/hide-config") and os.environ.get("OPENCODE_CONFIG"):
    sources.append({"type": "document", "path": os.environ["OPENCODE_CONFIG"]})
print(json.dumps(sources))
EOF
chmod +x "$O/bin/opencode"
# oc_run <args...>: the provisioner with the fixture. The OpenChamber
# variables start unset, so the defaults are tested, not this session's.
# XDG_CONFIG_HOME is the fixture, so the previous default Electron profile
# is $O/xdg/OpenChamber.
oc_run() {
  (cd "$O/proj" && unset OPENCHAMBER_DATA_DIR OPENCHAMBER_DESKTOP_USER_DATA_DIR \
    && env XDG_CONFIG_HOME="$O/xdg" AGENT_OPENCODE_CONFIG_DIR="$O/oc" \
      AGENT_STARTUP_PROMPT_DIR="$O/prompt" AGENT_PROFILE_DIR="$O/profile" \
      PATH="$O/bin:$PATH" "$OC" "$@" 2>&1)
}
out=$(oc_run -- printenv OPENCODE_CONFIG); st=$?
[[ $st -eq 0 && "$out" == *$'\n'"$O/oc/opencode.json"* ]] \
  && ok "the command runs with OPENCODE_CONFIG set to the run config" \
  || nope "the command runs with OPENCODE_CONFIG set to the run config" "status $st, output: $out"
cfg=$(jq -c '[(.mcp.servers | keys), .instructions]' "$O/oc/opencode.json" 2>&1)
[[ "$cfg" == "[[\"a\",\"b\"],[\"x.md\",\"$O/mem/MEMORY.md\",\"$O/prompt/*.md\"]]" ]] \
  && ok "the run config merges the fragments and lists MEMORY.md and the startup prompt items" \
  || nope "the run config merges the fragments and lists MEMORY.md and the startup prompt items" "$cfg"
[[ "$(cat "$O/debug-args" 2>/dev/null)" == "debug config --standalone" ]] \
  && ok "the check asks a private OpenCode server for its config sources" \
  || nope "the check asks a private OpenCode server for its config sources" "$(cat "$O/debug-args" 2>&1)"
out=$(oc_run -- bash -c 'exit 7'); st=$?
[[ $st -eq 7 ]] && ok "opencode-config exits with the command's status" \
  || nope "opencode-config exits with the command's status" "status $st, output: $out"
out=$(oc_run -- printenv OPENCHAMBER_DESKTOP_USER_DATA_DIR)
[[ "$out" == *"$O/profile/openchamber-electron"* && -d "$O/profile/openchamber-electron" ]] \
  && ok "the command runs with a per-profile OpenChamber Electron profile" \
  || nope "the command runs with a per-profile OpenChamber Electron profile" "$out"
out=$(cd "$O/proj" && env OPENCHAMBER_DATA_DIR="$O/custom" AGENT_OPENCODE_CONFIG_DIR="$O/oc" \
  AGENT_STARTUP_PROMPT_DIR="$O/prompt" AGENT_PROFILE_DIR="$O/profile" PATH="$O/bin:$PATH" \
  "$OC" -- printenv OPENCHAMBER_DATA_DIR 2>&1)
[[ "$out" == *"$O/custom"* ]] \
  && ok "the OpenChamber data directory is left as set" \
  || nope "the OpenChamber data directory is left as set" "$out"
# The previous default Electron profile is copied into the new one once,
# over the fresh files an earlier incomplete run left there.
mkdir -p "$O/xdg/OpenChamber/Local Storage/leveldb" "$O/xdg/OpenChamber/run"
echo OLD_STATE > "$O/xdg/OpenChamber/Local Storage/leveldb/000001.log"
ln -s "$(hostname)-12345" "$O/xdg/OpenChamber/SingletonLock"
python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' \
  "$O/xdg/OpenChamber/run/server.sock"
rm -rf "$O/profile"
mkdir -p "$O/profile/openchamber-electron/Local Storage/leveldb"
echo BLANK_STATE > "$O/profile/openchamber-electron/Local Storage/leveldb/000001.log"
oc_run -- true >/dev/null
[[ "$(cat "$O/profile/openchamber-electron/Local Storage/leveldb/000001.log")" == OLD_STATE \
   && ! -e "$O/profile/openchamber-electron/SingletonLock" \
   && ! -e "$O/profile/openchamber-electron/run/server.sock" ]] \
  && ok "the first run copies the previous default Electron profile over the blank one, without its single-instance or socket files" \
  || nope "the first run copies the previous default Electron profile over the blank one, without its single-instance or socket files" \
       "$(find "$O/profile/openchamber-electron" -maxdepth 3 | head -10)"
echo LATE_STATE > "$O/xdg/OpenChamber/late-file"
oc_run -- true >/dev/null
[[ ! -e "$O/profile/openchamber-electron/late-file" ]] \
  && ok "the copy happens only once" \
  || nope "the copy happens only once" "$(ls "$O/profile/openchamber-electron")"
# While a live instance holds the profile, the copy waits.
rm -rf "$O/profile"
mkdir -p "$O/profile/openchamber-electron"
sleep 30 & live=$!
ln -s "$(hostname)-$live" "$O/profile/openchamber-electron/SingletonLock"
out=$(oc_run -- true)
[[ ! -e "$O/profile/openchamber-electron/Local Storage" && "$out" == *"in use"* ]] \
  && ok "a live instance delays the copy" \
  || nope "a live instance delays the copy" "$out"
kill "$live" 2>/dev/null
wait "$live" 2>/dev/null
rm -f "$O/profile/openchamber-electron/SingletonLock"
oc_run -- true >/dev/null
[[ -e "$O/profile/openchamber-electron/Local Storage/leveldb/000001.log" ]] \
  && ok "after the instance ends the copy runs" \
  || nope "after the instance ends the copy runs" "$(ls "$O/profile/openchamber-electron")"
touch "$O/hide-config"
out=$(oc_run -- bash -c 'echo command-ran'); st=$?
[[ $st -ne 0 && "$out" == *"does not load $O/oc/opencode.json"* && "$out" != *command-ran* ]] \
  && ok "OpenCode not listing the run config stops the run before the command" \
  || nope "OpenCode not listing the run config stops the run before the command" "status $st, output: $out"
rm -f "$O/hide-config"
out=$(oc_run --x=1 -- true); st=$?
[[ $st -ne 0 && "$out" == *"unknown setting --x=1"* ]] && ok "opencode-config: an unknown setting stops" \
  || nope "opencode-config: an unknown setting stops" "status $st, output: $out"
out=$(cd "$O/proj" && env -u AGENT_OPENCODE_CONFIG_DIR PATH="$O/bin:$PATH" "$OC" -- true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"AGENT_OPENCODE_CONFIG_DIR is unset"* ]] \
  && ok "opencode-config stops outside a profile with ui = openchamber" \
  || nope "opencode-config stops outside a profile with ui = openchamber" "status $st, output: $out"
echo

echo "[openchamber-open] session in the project directory (stand-in app and server)"
OO="$ROOT/lib/openchamber-open"
C=$(new_fixture)
mkdir -p "$C/bin" "$C/data" "$C/proj"
# Stand-in openchamber-desktop: with an openchamber:// argument it records
# the link and exits. Otherwise it serves /api/system/info (its own pid),
# GET /api/session (the sessions in $C/sessions.json) and POST /api/session
# (records the body, answers a session at the body's location), and exits
# when a link has been recorded.
cat > "$C/bin/openchamber-desktop" <<EOF
#!/usr/bin/env python3
import http.server, json, os, sys, threading, time
if len(sys.argv) > 1 and sys.argv[1].startswith("openchamber://"):
    open("$C/link", "w").write(sys.argv[1])
    sys.exit(0)
class H(http.server.BaseHTTPRequestHandler):
    def reply(self, obj):
        body = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        if self.path == "/api/system/info":
            self.reply({"runtime": "desktop", "pid": os.getpid()})
        elif self.path.startswith("/api/session"):
            open("$C/list-query", "w").write(self.path)
            self.reply({"data": json.load(open("$C/sessions.json"))})
        else:
            self.send_error(404)
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        open("$C/post-body", "w").write(json.dumps(body))
        self.reply({"data": {"id": "ses_new", "location": body["location"]}})
    def log_message(self, *a):
        pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
while not os.path.exists("$C/link"):
    time.sleep(0.1)
EOF
chmod +x "$C/bin/openchamber-desktop"
oo_run() {
  rm -f "$C/link" "$C/post-body" "$C/list-query"
  (cd "$C/proj" && env OPENCHAMBER_DATA_DIR="$C/data" PATH="$C/bin:$PATH" timeout 30 "$OO" openchamber-desktop 2>&1)
}
echo '[]' > "$C/sessions.json"
out=$(oo_run); st=$?
[[ $st -eq 0 && "$(cat "$C/link" 2>/dev/null)" == "openchamber://session/ses_new" \
   && "$(cat "$C/post-body" 2>/dev/null)" == "{\"location\": {\"directory\": \"$C/proj\"}}" ]] \
  && ok "no session in the project: one is created with location.directory = the current directory, and opened" \
  || nope "no session in the project: one is created with location.directory = the current directory, and opened" "status $st, link $(cat "$C/link" 2>&1), body $(cat "$C/post-body" 2>&1), output: $out"
[[ "$(cat "$C/list-query" 2>/dev/null)" == "/api/session?directory=${C//\//%2F}%2Fproj" ]] \
  && ok "the sessions are listed with the directory filter" \
  || nope "the sessions are listed with the directory filter" "$(cat "$C/list-query" 2>&1)"
printf '[{"id":"ses_old","location":{"directory":"%s"},"time":{"updated":1}},{"id":"ses_late","location":{"directory":"%s"},"time":{"updated":5}},{"id":"ses_other","location":{"directory":"/elsewhere"},"time":{"updated":9}}]\n' \
  "$C/proj" "$C/proj" > "$C/sessions.json"
out=$(oo_run); st=$?
[[ $st -eq 0 && "$(cat "$C/link" 2>/dev/null)" == "openchamber://session/ses_late" && ! -e "$C/post-body" ]] \
  && ok "the latest session in the project is opened, and none is created" \
  || nope "the latest session in the project is opened, and none is created" "status $st, link $(cat "$C/link" 2>&1), output: $out"
out=$(cd "$C/proj" && env OPENCHAMBER_DATA_DIR="$C/data" PATH="$C/bin:$PATH" "$OO" true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"exited with status 0 before its server answered"* ]] \
  && ok "a command that exits before its server answers (hand-over) stops with a message" \
  || nope "a command that exits before its server answers (hand-over) stops with a message" "status $st, output: $out"
out=$(cd "$C/proj" && env -u OPENCHAMBER_DATA_DIR "$OO" true 2>&1); st=$?
[[ $st -ne 0 && "$out" == *"OPENCHAMBER_DATA_DIR is unset"* ]] \
  && ok "openchamber-open stops without OPENCHAMBER_DATA_DIR" \
  || nope "openchamber-open stops without OPENCHAMBER_DATA_DIR" "status $st, output: $out"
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
  nope "lib/agent-install" "the command script is not installed"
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

# A process that detaches from the command (setsid, its parent exits) stays
# a descendant of the subreaper; when the command exits by itself, it gets
# SIGTERM, and SIGKILL after term_timeout when it ignores SIGTERM.
rm -f "$W/pid" "$W/pid2" "$W/out"
"$LW" --kwin=no --grace=0.3 --term_timeout=1 -- bash -c \
  'setsid bash -c "echo \$\$ > \"\$0\"; exec sleep 300" "$0" & setsid bash -c "trap \"\" TERM; echo \$\$ > \"\$0\"; while :; do sleep 0.1; done" "$1" & sleep 0.5' \
  "$W/pid" "$W/pid2" 2>"$W/out" &
LW_PID=$!
for _ in $(seq 50); do [[ -s "$W/pid" && -s "$W/pid2" ]] && break; sleep 0.1; done
DET1=$(cat "$W/pid" 2>/dev/null); DET2=$(cat "$W/pid2" 2>/dev/null)
lw_wait 5
alive=$(for p in $DET1 $DET2; do kill -0 "$p" 2>/dev/null && echo "$p"; done)
[[ "$st" == 0 && -z "$alive" && "$(cat "$W/out")" == *"processes it left"* ]] \
  && ok "the command exits: processes that detached from it get SIGTERM, then SIGKILL" \
  || { nope "the command exits: processes that detached from it get SIGTERM, then SIGKILL" "status $st, alive: $alive; $(cat "$W/out")"; kill -9 $alive 2>/dev/null; }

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
  nope "agent under klod" "AppArmor is not active"
elif ! sudo -n true 2>/dev/null; then
  nope "agent under klod" "sudo needs a password; run sudo -v first"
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
    nope "docker = no under klod" "this user is not in the group docker"
  elif [[ ! -S /run/docker.sock ]] || ! command -v socat >/dev/null 2>&1; then
    nope "docker = no under klod" "/run/docker.sock is absent or socat is not installed"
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

  # Startup prompt: a process inside the sandbox removes a resolved item.
  out=$(run_agent "$D" $'command = bash -c\nklod = yes\nprovision = p3' \
    'rm "$AGENT_STARTUP_PROMPT_DIR/p3.md" && ls -A "$AGENT_STARTUP_PROMPT_DIR" | wc -l' | tail -n 1)
  [[ "$out" == 0 ]] \
    && ok "under klod the command deletes a startup prompt item" \
    || nope "under klod the command deletes a startup prompt item" "$out"

  # Federation: every member's .agentsdeny applies inside the sandbox, and
  # the federation file itself is denied.
  FD=$(new_fixture)
  mkdir -p "$FD/primary" "$FD/peer"
  printf 'member = primary\nmember = peer\n' > "$FD/.agentfederation"
  printf 'PEER_SECRET_MARKER_FED\n' > "$FD/peer/secret.txt"
  printf 'PRIMARY_SECRET_MARKER_FED\n' > "$FD/primary/secret.txt"
  printf '.agentrc\n.agentsdeny\nsecret.txt\n' > "$FD/primary/.agentsdeny"
  cat > "$FD/peer/.agentrc" <<'EOF'
[common]
federation = ../.agentfederation
command = true
klod = yes
EOF
  printf '.agentrc\n.agentsdeny\nsecret.txt\n' > "$FD/peer/.agentsdeny"
  out=$(run_agent "$FD/primary" $'command = bash -c\nklod = yes\nfederation = ../.agentfederation' \
    "printf 'p='; cat secret.txt 2>/dev/null; printf 'q='; cat '$FD/peer/secret.txt' 2>/dev/null; printf 'f='; cat '$FD/.agentfederation' 2>/dev/null; echo end" | tail -n 1)
  [[ "$out" == "p=q=f=end" ]] \
    && ok "federation blocks the primary's and peer's secrets and the federation file inside" \
    || nope "federation blocks the primary's and peer's secrets and the federation file inside" "$out"
  # git = read applies to every federation member's repository too.
  git -C "$FD/primary" init -q
  git -C "$FD/peer" init -q
  out=$(run_agent "$FD/primary" $'command = bash -c\nklod = yes\ngit = read\nfederation = ../.agentfederation' \
    "git -C '$FD/peer' config klodtest.key v >/dev/null 2>&1; echo \"peer-config=\$?\"" | tail -n 1)
  [[ "$out" == "peer-config="* && "$out" != "peer-config=0" ]] \
    && ok "federation: git = read also makes a member's repository read-only" \
    || nope "federation: git = read also makes a member's repository read-only" "$out"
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

expect "restrict-exec with klod = no stops" 1 "restrict-exec needs klod = yes" \
  "$D" $'command = true\nklod = no\nrestrict-exec = /usr/bin/opencode'
expect "restrict-exec with a relative path stops" 1 "restrict-exec needs an absolute path" \
  "$D" $'command = true\nklod = no\nrestrict-exec = opencode'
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
echo "PASS: $PASS   FAIL: $FAIL"
if (( FAIL > 0 )); then
  printf 'Failed:\n'
  printf '  - %s\n' "${FAILED_NAMES[@]}"
  exit 1
fi
echo "All tests passed."
exit 0
