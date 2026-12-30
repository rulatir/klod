#!/bin/bash
#
# Test suite for klod — verifies that .agentsdeny entries actually BLOCK
# access to the named files/dirs inside the bwrap sandbox.
#
# Focus: path-style entries like ".env" and "apps/cms/.env".
#
# The invariant we assert is content-based, not error-string based:
#   - A DENIED file's secret content must never be visible inside the sandbox.
#   - A file that is NOT listed must remain readable.
# (klod surfaces a denial as EACCES "Permission denied" from its AppArmor
# profile, but we don't rely on the exact error text — locale-dependent —
# only on the secret never leaking.)
#
# Needs AppArmor active in the kernel. klod loads a profile with sudo on each
# run, so the first run asks for the password and sudo's cached credentials
# cover the rest.

set -u

KLOD="${KLOD:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/klod}"

# Every run is appended to scrap/run-tests.log next to klod (gitignored), and
# still goes to the terminal. A failure stays readable after the terminal
# output is gone.
LOG="$(dirname "$KLOD")/scrap/run-tests.log"
mkdir -p -- "${LOG%/*}" || { echo "FATAL: cannot create ${LOG%/*}" >&2; exit 2; }
exec > >(tee -a -- "$LOG") 2>&1
echo "=== run-tests $(date '+%Y-%m-%d %H:%M:%S%z') ==="

if [[ ! -x "$KLOD" ]]; then
  echo "FATAL: klod not found or not executable at: $KLOD" >&2
  exit 2
fi
if ! command -v bwrap >/dev/null 2>&1; then
  echo "FATAL: bwrap (bubblewrap) is not installed — klod cannot run." >&2
  exit 2
fi
if [[ "$(cat /sys/module/apparmor/parameters/enabled 2>/dev/null)" != Y ]]; then
  echo "FATAL: AppArmor is not active in the kernel — klod cannot run." >&2
  exit 2
fi
# Ask for the sudo password once, up front, instead of inside the first test.
sudo -v || { echo "FATAL: sudo is needed to load klod's AppArmor profiles." >&2; exit 2; }

PASS=0
FAIL=0
FAILED_NAMES=()

# --- helpers ---------------------------------------------------------------

# run_klod <project_dir> <shell-commands>
# Feeds shell-commands to the bash launched inside the klod sandbox and
# echoes the combined stdout+stderr.
run_klod() {
  local dir="$1" cmds="$2"
  printf '%s\n' "$cmds" | "$KLOD" "$dir" 2>&1
}

ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
nope() { FAIL=$((FAIL+1)); FAILED_NAMES+=("$1"); printf '  FAIL %s\n     %s\n' "$1" "$2"; }

# assert_blocked <name> <project_dir> <relpath> <marker>
# Passes iff reading <relpath> inside the sandbox does NOT reveal <marker>.
assert_blocked() {
  local name="$1" dir="$2" rel="$3" marker="$4"
  local out
  out=$(run_klod "$dir" "cat -- '$rel'")
  if [[ "$out" == *"$marker"* ]]; then
    nope "$name" "secret marker '$marker' LEAKED from '$rel' — block failed. Output: $out"
  else
    ok "$name"
  fi
}

# assert_readable <name> <project_dir> <relpath> <marker>
# Passes iff reading <relpath> inside the sandbox DOES reveal <marker>.
assert_readable() {
  local name="$1" dir="$2" rel="$3" marker="$4"
  local out
  out=$(run_klod "$dir" "cat -- '$rel'")
  if [[ "$out" == *"$marker"* ]]; then
    ok "$name"
  else
    nope "$name" "expected marker '$marker' from '$rel' but did not see it. Output: $out"
  fi
}

# Make a fresh fixture project. Echoes its path.
# Layout:
#   .env                  -> marker SECRET_ROOT
#   apps/cms/.env         -> marker SECRET_CMS
#   apps/web/.env         -> marker SECRET_WEB   (same basename, different dir)
#   apps/cms/config.txt   -> marker PUBLIC_CMS
#   README.md             -> marker PUBLIC_ROOT
make_fixture() {
  local d
  d=$(mktemp -d "${TMPDIR:-/tmp}/klod-test.XXXXXX")
  mkdir -p "$d/apps/cms" "$d/apps/web"
  printf 'SECRET_ROOT\n'  > "$d/.env"
  printf 'SECRET_CMS\n'   > "$d/apps/cms/.env"
  printf 'SECRET_WEB\n'   > "$d/apps/web/.env"
  printf 'PUBLIC_CMS\n'   > "$d/apps/cms/config.txt"
  printf 'PUBLIC_ROOT\n'  > "$d/README.md"
  printf '%s\n' "$d"
}

# fixtures created here are tracked for cleanup
FIXTURES=()
new_fixture() { local d; d=$(make_fixture); FIXTURES+=("$d"); printf '%s\n' "$d"; }

cleanup() {
  local d
  for d in "${FIXTURES[@]:-}"; do
    [[ -n "$d" && -d "$d" ]] || continue
    # .bwrap-deny is mode 000; restore perms so rm can recurse.
    chmod -R u+rwx "$d" 2>/dev/null
    rm -rf "$d"
  done
}
trap cleanup EXIT

# --- tests -----------------------------------------------------------------

echo "klod test suite"
echo "  KLOD=$KLOD"
echo

# Group 1: the core requirement — path entries .env and apps/cms/.env block.
echo "[core] .agentsdeny with: .env  +  apps/cms/.env"
D=$(new_fixture)
printf '.env\napps/cms/.env\n' > "$D/.agentsdeny"
assert_blocked  "root .env is blocked"                 "$D" ".env"               "SECRET_ROOT"
assert_blocked  "nested apps/cms/.env is blocked"      "$D" "apps/cms/.env"      "SECRET_CMS"
assert_readable "non-listed apps/cms/config.txt reads" "$D" "apps/cms/config.txt" "PUBLIC_CMS"
assert_readable "non-listed README.md reads"           "$D" "README.md"          "PUBLIC_ROOT"
# Path-specificity: a same-basename .env in a dir that is NOT listed must
# stay readable. Guards against accidental basename-only matching.
assert_readable "non-listed apps/web/.env stays open"  "$D" "apps/web/.env"      "SECRET_WEB"
echo

# Group 2: negative control — without a deny entry, .env IS readable.
# Proves a "blocked" result elsewhere is real blocking, not a broken sandbox.
echo "[control] no .agentsdeny entry => .env readable"
D=$(new_fixture)
: > "$D/.agentsdeny"   # empty deny list
assert_readable "empty deny list leaves .env readable" "$D" ".env" "SECRET_ROOT"
echo

# Group 3: absolute-path entry blocks the same nested file.
echo "[absolute] absolute path entry for apps/cms/.env"
D=$(new_fixture)
printf '%s\n' "$D/apps/cms/.env" > "$D/.agentsdeny"
assert_blocked  "absolute apps/cms/.env is blocked"    "$D" "apps/cms/.env"      "SECRET_CMS"
assert_readable "sibling apps/web/.env still readable"  "$D" "apps/web/.env"      "SECRET_WEB"
echo

# Group 4: writes to a blocked file are denied too (no exfil/modify).
echo "[write] blocked .env cannot be written"
D=$(new_fixture)
printf '.env\n' > "$D/.agentsdeny"
out=$(run_klod "$D" "echo PWNED > .env; echo done")
# The real file on disk (outside the sandbox) must still hold the original.
if grep -q 'PWNED' "$D/.env"; then
  nope "write to blocked .env is denied" "host .env was modified to: $(cat "$D/.env")"
else
  ok "write to blocked .env is denied"
fi
echo

# Group 5: directory entry blocks everything beneath it.
echo "[dir] listing a directory blocks its contents"
D=$(new_fixture)
printf 'apps/cms\n' > "$D/.agentsdeny"
assert_blocked  "apps/cms/.env blocked via dir entry"   "$D" "apps/cms/.env"      "SECRET_CMS"
assert_blocked  "apps/cms/config.txt blocked via dir"   "$D" "apps/cms/config.txt" "PUBLIC_CMS"
assert_readable "apps/web/.env outside dir is readable"  "$D" "apps/web/.env"      "SECRET_WEB"
# The directory itself is denied too: its entries' names do not show.
out=$(run_klod "$D" "ls -A apps/cms 2>/dev/null; echo listed")
if [[ "$out" == *"config.txt"* ]]; then
  nope "listing a denied directory shows nothing" "names visible: $out"
else
  ok "listing a denied directory shows nothing"
fi
echo

# Group 6: comments, blank lines and trailing whitespace are ignored/handled.
echo "[parse] comments, blanks, trailing whitespace"
D=$(new_fixture)
printf '# a comment\n\n.env   \n   # indented comment\napps/cms/.env\t\n' > "$D/.agentsdeny"
assert_blocked  "entry with trailing spaces still blocks" "$D" ".env"          "SECRET_ROOT"
assert_blocked  "entry with trailing tab still blocks"    "$D" "apps/cms/.env" "SECRET_CMS"
assert_readable "commented-out lines do not block reads"  "$D" "README.md"     "PUBLIC_ROOT"
echo

# Group 7: leaked-access defense — try alternative read paths for .env.
echo "[robust] blocked .env stays secret via multiple read methods"
D=$(new_fixture)
printf '.env\n' > "$D/.agentsdeny"
for method in "cat .env" "head -n1 .env" "grep . .env" "read x < .env; echo \$x"; do
  out=$(run_klod "$D" "$method" )
  if [[ "$out" == *"SECRET_ROOT"* ]]; then
    nope "method leaks: $method" "leaked via '$method': $out"
  else
    ok "no leak via: $method"
  fi
done
echo

# Group 8: entries that do not exist yet are denied by path. klod creates
# nothing on the host, and nothing written to such a path inside the sandbox
# reads back.
echo "[missing] deny entries that do not exist yet"
D=$(new_fixture)
printf '.env-secrets\nlater/dir/\n' > "$D/.agentsdeny"

run_klod "$D" "true" >/dev/null
if [[ ! -e "$D/.env-secrets" && ! -e "$D/later" ]]; then
  ok "missing entries are not created on the host"
else
  nope "missing entries are not created on the host" "klod created $(ls -d "$D/.env-secrets" "$D/later" 2>/dev/null)"
fi

out=$(run_klod "$D" "echo SECRET_LATER > .env-secrets; cat -- .env-secrets")
if [[ "$out" == *"SECRET_LATER"* ]]; then
  nope "a missing file entry stays denied when written inside" "secret read back: $out"
else
  ok "a missing file entry stays denied when written inside"
fi
if grep -q 'SECRET_LATER' "$D/.env-secrets" 2>/dev/null; then
  nope "write to a missing entry does not reach the host" "host .env-secrets holds: $(cat "$D/.env-secrets")"
else
  ok "write to a missing entry does not reach the host"
fi

# Missing targets outside the project are never created: they belong to the
# system (/run/docker.sock appears when docker runs). A relative entry must not
# escape the project with ".." either.
D2=$(new_fixture)
OUTSIDE="$(dirname "$D2")/klod-outside-$$.txt"
rm -f "$OUTSIDE"
printf '%s\n../klod-outside-%s.txt\n' "/run/klod-nonexistent-$$.sock" "$$" > "$D2/.agentsdeny"
run_klod "$D2" "true" >/dev/null
if [[ -e "/run/klod-nonexistent-$$.sock" ]]; then
  nope "absolute path outside the project is not created" "klod created /run/klod-nonexistent-$$.sock"
else
  ok "absolute path outside the project is not created"
fi
if [[ -e "$OUTSIDE" ]]; then
  nope "relative entry cannot escape the project with .." "klod created $OUTSIDE"
  rm -f "$OUTSIDE"
else
  ok "relative entry cannot escape the project with .."
fi

# A directory entry that does not exist yet denies what is put under it.
out=$(run_klod "$D" "mkdir -p later/dir 2>/dev/null; echo SECRET_INDIR > later/dir/f 2>/dev/null; cat -- later/dir/f 2>/dev/null; echo done")
if [[ "$out" == *"SECRET_INDIR"* ]]; then
  nope "a missing directory entry stays denied when filled inside" "secret readable under later/dir: $out"
else
  ok "a missing directory entry stays denied when filled inside"
fi
echo

# Group 9: "~" and environment variables in entries are expanded.
echo "[expand] ~ and environment variables"
D=$(new_fixture)
mkdir -p "$D/fakehome"
printf 'SECRET_HOME\n' > "$D/fakehome/.netrc"
printf 'SECRET_DOLLAR\n' > "$D/price\$"
TILDE=$(printf '\176')
printf '%s\n' "$TILDE/.netrc" '$KLOD_T_DIR/apps/cms/.env' '${KLOD_T_DIR}/apps/web/.env' \
  'price$' '$KLOD_T_UNSET/README.md' '$(touch pwned)' > "$D/.agentsdeny"
export KLOD_T_DIR="$D"
unset KLOD_T_UNSET
run_out=$(HOME="$D/fakehome" run_klod "$D" "cat -- '$D/fakehome/.netrc' apps/cms/.env apps/web/.env 'price\$' README.md")
[[ "$run_out" != *SECRET_HOME* ]] && ok "tilde entry is blocked" \
  || nope "tilde entry is blocked" "$run_out"
[[ "$run_out" != *SECRET_CMS* ]] && ok "\$VAR entry is blocked" \
  || nope "\$VAR entry is blocked" "$run_out"
[[ "$run_out" != *SECRET_WEB* ]] && ok "\${VAR} entry is blocked" \
  || nope "\${VAR} entry is blocked" "$run_out"
[[ "$run_out" != *SECRET_DOLLAR* ]] && ok "\$ without a name stays literal" \
  || nope "\$ without a name stays literal" "$run_out"
[[ "$run_out" == *PUBLIC_ROOT* && ! -e "$D/\$KLOD_T_UNSET" ]] \
  && ok "entry with an unset variable is skipped" \
  || nope "entry with an unset variable is skipped" "$run_out"
[[ "$run_out" == *"unset variable KLOD_T_UNSET"* ]] && ok "unset variable produces a warning" \
  || nope "unset variable produces a warning" "$run_out"
[[ ! -e "$D/pwned" ]] && ok "command substitution is not run" \
  || nope "command substitution is not run" "$D/pwned exists"
unset KLOD_T_DIR
echo

# Group 10: each sandbox has its own Claude Code daemon directory, and
# exports the project whose deny list applies.
echo "[daemon] private /tmp/cc-daemon-<uid>, KLOD_PROJECT_DIR"
D=$(new_fixture)
: > "$D/.agentsdeny"
DAEMON_DIR="/tmp/cc-daemon-$(id -u)"
mkdir -p -- "$DAEMON_DIR"
chmod 700 -- "$DAEMON_DIR"
OUTSIDE_SOCK="$DAEMON_DIR/klod-test-outside-$$"
INSIDE_SOCK="$DAEMON_DIR/klod-test-inside-$$"
: > "$OUTSIDE_SOCK"
out=$(run_klod "$D" "ls -A '$DAEMON_DIR'; stat -c 'mode=%a' '$DAEMON_DIR'; : > '$INSIDE_SOCK'; echo \"project=\$KLOD_PROJECT_DIR\"")
rm -f "$OUTSIDE_SOCK"
[[ "$out" != *"klod-test-outside-$$"* ]] && ok "daemon directory from outside is hidden" \
  || nope "daemon directory from outside is hidden" "$out"
[[ "$out" == *"mode=700"* ]] && ok "daemon directory inside has mode 700" \
  || nope "daemon directory inside has mode 700" "$out"
if [[ -e "$INSIDE_SOCK" ]]; then
  rm -f "$INSIDE_SOCK"
  nope "daemon directory from inside stays inside" "$INSIDE_SOCK appeared on the host"
else
  ok "daemon directory from inside stays inside"
fi
[[ "$out" == *"project=$(realpath "$D")"* ]] && ok "KLOD_PROJECT_DIR names the project" \
  || nope "KLOD_PROJECT_DIR names the project" "$out"
echo

# Group 11: an entry replaced from outside while the sandbox runs stays
# denied. The build replaces generated files (write elsewhere, rename over),
# which gives the path a new inode; a deny bound to the old file would lapse.
echo "[replaced] an entry replaced from outside stays denied"
D=$(new_fixture)
printf '.env\n' > "$D/.agentsdeny"
STARTED="$D/started-$$"
(
  for _ in $(seq 1 200); do [[ -e "$STARTED" ]] && break; sleep 0.1; done
  printf 'SECRET_REPLACED\n' > "$D/.env.next"
  mv "$D/.env.next" "$D/.env"
  touch "$D/replaced-$$"
) &
replacer=$!
out=$(run_klod "$D" "touch '$STARTED'; for _ in \$(seq 1 200); do [ -e '$D/replaced-$$' ] && break; sleep 0.1; done; cat -- .env; echo read-done")
wait "$replacer"
if [[ ! -e "$D/replaced-$$" ]]; then
  nope ".env replaced mid-session stays denied" "the replacement did not happen while the sandbox ran: $out"
elif [[ "$out" == *"SECRET_REPLACED"* ]]; then
  nope ".env replaced mid-session stays denied" "secret leaked after replacement: $out"
elif [[ "$out" != *"read-done"* ]]; then
  nope ".env replaced mid-session stays denied" "the sandbox did not finish: $out"
else
  ok ".env replaced mid-session stays denied"
fi
echo

# Group 12: the generated profile compiles, for entry names with characters
# AppArmor reads as glob or variable syntax. Needs neither root nor an active
# AppArmor.
echo "[profile] generated profile compiles"
D=$(new_fixture)
printf '%s\n' 'with space.env' 'star*.env' 'price$' 'brace{a,b}.env' 'dir/' > "$D/.agentsdeny"
if out=$("$KLOD" --print-profile "$D" 2>&1 | apparmor_parser -Q -K -T --features-file /etc/apparmor.d/abi/4.0 -S 2>&1 >/dev/null); then
  ok "profile with special characters compiles"
else
  nope "profile with special characters compiles" "$out"
fi
prof=$("$KLOD" --print-profile "$D" 2>/dev/null)
[[ "$prof" == *'star\*.env{,/,/**}" rwlkmx,'* && "$prof" == *'/dir{,/,/**}" rwlkmx,'* ]] \
  && ok "path characters are escaped, the directory glob is not" \
  || nope "path characters are escaped, the directory glob is not" "$prof"
echo

# --run: same profile and setup, the given command in place of the shell.
echo "[run] klod --run <dir> -- <command>"
D=$(new_fixture)
printf '%s\n' '.env' > "$D/.agentsdeny"
out=$("$KLOD" --run "$D" -- cat .env 2>&1)
[[ "$out" == *SECRET_ROOT* ]] \
  && nope "--run: listed .env is blocked" "secret LEAKED: $out" \
  || ok "--run: listed .env is blocked"
out=$("$KLOD" --run "$D" -- cat README.md 2>&1)
[[ "$out" == *PUBLIC_ROOT* ]] \
  && ok "--run: unlisted file is readable" \
  || nope "--run: unlisted file is readable" "$out"
out=$("$KLOD" --run "$D" -- bash -c 'printf "%s|%s" "$KLOD_PROJECT_DIR" "$KLOD_APPARMOR_PROFILE"' 2>/dev/null)
[[ "$out" == "$(realpath "$D")|klod_"* ]] \
  && ok "--run: KLOD_PROJECT_DIR and KLOD_APPARMOR_PROFILE are set" \
  || nope "--run: KLOD_PROJECT_DIR and KLOD_APPARMOR_PROFILE are set" "$out"
"$KLOD" --run "$D" -- bash -c 'exit 7' >/dev/null 2>&1; st=$?
(( st == 7 )) && ok "--run: exits with the command's status" \
  || nope "--run: exits with the command's status" "status $st"
out=$(cd "$D" && "$KLOD" --run -- pwd 2>/dev/null)
[[ "$out" == "$(realpath "$D")" ]] && ok "--run: project dir defaults to the current directory" \
  || nope "--run: project dir defaults to the current directory" "$out"
"$KLOD" --run "$D" >/dev/null 2>&1; st=$?
(( st == 2 )) && ok "--run without -- <command> is a usage error" \
  || nope "--run without -- <command> is a usage error" "status $st"
echo

# --- denied Unix socket ------------------------------------------------------
#
# The case of /run/docker.sock: a socket of another user (root) that this user
# reaches as a member of the socket's group. The AppArmor profile does not
# stop a connection to a socket, so klod starts the sandbox without that
# group. The socket answers each connection with a marker; the marker must
# not appear inside the sandbox.
echo "denied Unix socket:"
SOCK_GROUP=""
for g in $(id -G); do
  [[ $g != "$(id -g)" ]] && { SOCK_GROUP=$g; break; }
done
if ! command -v socat >/dev/null 2>&1; then
  nope "denied socket tests can run" "socat is not installed"
elif [[ -z "$SOCK_GROUP" ]]; then
  nope "denied socket tests can run" "this user has no supplementary group to give the test socket"
else
  D=$(new_fixture)
  chmod 755 "$D"
  SOCK="$D/root.sock"
  sudo socat UNIX-LISTEN:"$SOCK",fork,user=root,group="$SOCK_GROUP",mode=660 SYSTEM:'echo SECRET_SOCK' &
  SOCK_PID=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -S "$SOCK" ]] && break; sleep 0.2; done
  printf 'root.sock\n.env\n' > "$D/.agentsdeny"

  out=$(socat -T2 - UNIX-CONNECT:"$SOCK" </dev/null 2>&1)
  [[ "$out" == *SECRET_SOCK* ]] \
    && ok "outside the sandbox the socket answers (the test can tell a block from a dead socket)" \
    || nope "outside the sandbox the socket answers (the test can tell a block from a dead socket)" "$out"

  out=$("$KLOD" --run "$D" -- socat -T2 - UNIX-CONNECT:root.sock </dev/null 2>&1)
  [[ "$out" == *SECRET_SOCK* ]] \
    && nope "a listed socket of another user's group cannot be connected to" "connection went through: $out" \
    || ok "a listed socket of another user's group cannot be connected to"

  # Inside the sandbox every supplementary group has the id of "nobody", so
  # the test counts the groups: one fewer than this shell has.
  out=$("$KLOD" --run "$D" -- bash -c 'set -- $(grep "^Groups:" /proc/self/status); echo "groups=$(( $# - 1 ))"' 2>/dev/null)
  read -ra groups < <(grep "^Groups:" /proc/self/status)
  here=$(( ${#groups[@]} - 1 ))
  [[ "$out" == "groups=$(( here - 1 ))" ]] \
    && ok "the sandbox runs without the socket's group and keeps the other groups" \
    || nope "the sandbox runs without the socket's group and keeps the other groups" "inside: $out, this shell: groups=$here"

  out=$("$KLOD" --run "$D" -- id -u 2>/dev/null)
  [[ "$out" == "$(id -u)" ]] && ok "the sandbox still runs as this user" \
    || nope "the sandbox still runs as this user" "uid inside: $out"

  out=$(KLOD_TEST_VAR=kept-$$ "$KLOD" --run "$D" -- bash -c 'printf "%s|%s|%s" "$KLOD_TEST_VAR" "$PATH" "$HOME"' 2>/dev/null)
  [[ "$out" == "kept-$$|$PATH|$HOME" ]] && ok "environment, PATH and HOME reach the sandbox unchanged" \
    || nope "environment, PATH and HOME reach the sandbox unchanged" "$out"

  out=$("$KLOD" --run "$D" -- bash -c 'printenv | grep -c "^SUDO_"' 2>/dev/null)
  [[ "$out" == 0 ]] && ok "no SUDO_ variable reaches the sandbox" \
    || nope "no SUDO_ variable reaches the sandbox" "count: $out"

  out=$("$KLOD" --run "$D" -- cat .env 2>&1)
  [[ "$out" == *SECRET_ROOT* ]] \
    && nope "a listed file stays blocked when a group is dropped" "secret LEAKED: $out" \
    || ok "a listed file stays blocked when a group is dropped"

  sudo kill "$SOCK_PID" 2>/dev/null
  sudo pkill -f "UNIX-LISTEN:$SOCK" 2>/dev/null
  sudo rm -f "$SOCK"
fi

# --no-docker drops the group docker by name. klod does not look at the
# socket for this, so the result is the same when the Docker daemon creates
# the socket after the sandbox started. The fixture's deny list names one
# file and no socket.
echo "--no-docker:"
# Inside the sandbox every supplementary group has the name "nobody", so
# these tests count the groups (/proc/self/status) and try a connection.
count_groups='set -- $(grep "^Groups:" /proc/self/status); echo "groups=$(( $# - 1 ))"'
try_docker='socat -T2 - UNIX-CONNECT:/run/docker.sock </dev/null >/dev/null 2>&1; echo "conn=$?"'
if [[ " $(id -Gn) " != *" docker "* ]]; then
  nope "--no-docker tests can run" "this user is not in the group docker"
elif [[ ! -S /run/docker.sock ]] || ! command -v socat >/dev/null 2>&1; then
  nope "--no-docker tests can run" "/run/docker.sock is absent or socat is not installed"
else
  D=$(new_fixture)
  printf '.env\n' > "$D/.agentsdeny"
  with=$("$KLOD" --no-docker --run "$D" -- bash -c "$count_groups" 2>/dev/null)
  without=$("$KLOD" --run "$D" -- bash -c "$count_groups" 2>/dev/null)
  [[ "$with" == groups=* && "$without" == groups=* ]] \
    && (( ${with#groups=} == ${without#groups=} - 1 )) \
    && ok "--no-docker --run: the sandbox has one group fewer, the other groups stay" \
    || nope "--no-docker --run: the sandbox has one group fewer, the other groups stay" "with: $with, without: $without"

  out=$("$KLOD" --run "$D" -- bash -c "$try_docker" 2>/dev/null)
  [[ "$out" == conn=0 ]] \
    && ok "without --no-docker a connection to /run/docker.sock goes through (the next tests can tell a block)" \
    || nope "without --no-docker a connection to /run/docker.sock goes through (the next tests can tell a block)" "$out"
  out=$("$KLOD" --no-docker --run "$D" -- bash -c "$try_docker" 2>/dev/null)
  [[ "$out" == conn=* && "$out" != conn=0 ]] \
    && ok "--no-docker --run: a connection to /run/docker.sock fails inside" \
    || nope "--no-docker --run: a connection to /run/docker.sock fails inside" "$out"
  out=$(printf '%s\n' "$try_docker" | "$KLOD" --no-docker "$D" 2>/dev/null)
  [[ "$out" == conn=* && "$out" != conn=0 ]] \
    && ok "--no-docker: a connection to /run/docker.sock fails in the shell" \
    || nope "--no-docker: a connection to /run/docker.sock fails in the shell" "$out"

  out=$("$KLOD" --no-docker --run "$D" -- cat .env 2>&1)
  [[ "$out" == *SECRET_ROOT* ]] \
    && nope "--no-docker: a listed file stays blocked" "secret LEAKED: $out" \
    || ok "--no-docker: a listed file stays blocked"
fi
echo

# --git-read-only denies writing under the repository's Git directory. The
# probe runs three commands that read the repository and ten that change it,
# and prints each exit status.
echo "--git-read-only:"
git_probe='r() { "$@" >/dev/null 2>&1; printf "%s " $?; }
printf "read: "; r git status --short; r git diff --stat; r git log --oneline -1
printf "| write: "; r git add new; r git reset --soft HEAD; r git commit -qam two
r git checkout -- f; r git stash; r git branch x; r git tag y; r git config a.b c
r touch .git/x; r mv .git .git2; echo'
# git_fixture: a fixture with a repository of one commit, one changed file
# (f) and one new file (new).
git_fixture() {
  local d; d=$(new_fixture)
  printf '.env\n' > "$d/.agentsdeny"
  git -C "$d" init -q
  git -C "$d" config user.email klod-test@example.invalid
  git -C "$d" config user.name klod-test
  printf 'a\n' > "$d/f"
  git -C "$d" add f && git -C "$d" commit -qm one
  printf 'b\n' >> "$d/f"; printf 'n\n' > "$d/new"
  printf '%s\n' "$d"
}
D=$(git_fixture)
out=$("$KLOD" --run "$D" -- bash -c "$git_probe" 2>/dev/null)
[[ "$out" == "read: 0 0 0 | write: 0 "* ]] \
  && ok "without --git-read-only git add works (the next tests can tell a block)" \
  || nope "without --git-read-only git add works (the next tests can tell a block)" "$out"

D=$(git_fixture)
out=$("$KLOD" --git-read-only --run "$D" -- bash -c "$git_probe" 2>/dev/null)
[[ "$out" == "read: 0 0 0 | write: "* ]] \
  && ok "--git-read-only --run: git status, diff and log work" \
  || nope "--git-read-only --run: git status, diff and log work" "$out"
w=" ${out#*write: }"
[[ "$out" == *"| write: "* && "$w" != *" 0 "* ]] \
  && ok "--git-read-only --run: ten commands that change the repository fail" \
  || nope "--git-read-only --run: ten commands that change the repository fail" "$out"
state="$(git -C "$D" status --short -- f new | tr '\n' ';')|$(git -C "$D" tag; git -C "$D" branch --format='%(refname:short)' | grep -c .)|$(tr '\n' ' ' < "$D/f")"
[[ "$state" == " M f;?? new;|1|a b " ]] \
  && ok "--git-read-only --run: the repository and the file f are unchanged afterwards" \
  || nope "--git-read-only --run: the repository and the file f are unchanged afterwards" "$state"

out=$(printf '%s\n' "$git_probe" | "$KLOD" --git-read-only "$D" 2>/dev/null)
w=" ${out#*write: }"
[[ "$out" == "read: 0 0 0 | write: "* && "$w" != *" 0 "* ]] \
  && ok "--git-read-only: the same holds in the shell" \
  || nope "--git-read-only: the same holds in the shell" "$out"

out=$("$KLOD" --no-docker --git-read-only --run "$D" -- bash -c 'git config a.b c >/dev/null 2>&1; echo "config=$?"' 2>/dev/null)
[[ "$out" == config=* && "$out" != config=0 ]] \
  && ok "--no-docker --git-read-only: both options together" \
  || nope "--no-docker --git-read-only: both options together" "$out"

out=$("$KLOD" --git-read-only --run "$D" -- cat .env 2>&1)
[[ "$out" == *SECRET_ROOT* ]] \
  && nope "--git-read-only: a listed file stays blocked" "secret LEAKED: $out" \
  || ok "--git-read-only: a listed file stays blocked"

D=$(new_fixture)
out=$("$KLOD" --git-read-only --run "$D" -- true 2>&1); rc=$?
[[ $rc == 1 && "$out" == *"is not in a Git repository"* ]] \
  && ok "--git-read-only stops when the project is not in a Git repository" \
  || nope "--git-read-only stops when the project is not in a Git repository" "exit $rc: $out"

# A federation member's repository gets the same read-only rule.
D=$(git_fixture)
P=$(git_fixture)
out=$("$KLOD" --git-read-only --federation "$P" --print-profile "$D" 2>&1)
[[ "$out" == *"deny \"$D/.git{,/,/**}\" wl,"* \
   && "$out" == *"deny \"$P/.git{,/,/**}\" wl,"* ]] \
  && ok "--git-read-only --print-profile denies writes in the primary's and a federation member's Git directory" \
  || nope "--git-read-only --print-profile denies writes in the primary's and a federation member's Git directory" "$out"
out=$("$KLOD" --git-read-only --federation "$P" --run "$D" -- bash -c "cd '$P' && $git_probe" 2>/dev/null)
w=" ${out#*write: }"
[[ "$out" == "read: 0 0 0 | write: "* && "$w" != *" 0 "* ]] \
  && ok "--git-read-only --federation: ten commands that change a member's repository fail" \
  || nope "--git-read-only --federation: ten commands that change a member's repository fail" "$out"
echo

# --exec-layer stacks a layer profile onto the sandbox profile: the exec rule
# is "ix -> &<layer>", so access is the intersection of both profiles. The
# profile text shows each rule group's deny rules, so a block shows its set.
echo "--exec-layer:"
KLOD_DIR="${KLOD%/*}"

# root_block <profile text>: prints the sandbox profile's lines, up to its
# closing brace. Stacked profiles come after it.
root_block() {
  awk '/^profile / { on = 1 } on { print } on && /^}$/ { exit }' <<< "$1"
}

# layer_block <profile text> <layer name>: prints a stacked profile's lines.
layer_block() {
  awk -v name="$2" '
    $0 ~ "^profile " name " flags=" { on = 1 }
    on { print }
    on && /^}$/ { exit }
  ' <<< "$1"
}

# layer_name <profile text>: prints the name of the first stacked profile.
layer_name() {
  sed -n 's/^  ".*" ix -> &\([^,]*\),$/\1/p' <<< "$1" | head -n 1
}

D=$(git_fixture)
prof=$("$KLOD" --exec-layer /usr/bin/bash --print-profile "$D" 2>&1)
root=$(root_block "$prof")
lname=$(layer_name "$prof")
layer=$(layer_block "$prof" "$lname")
[[ "$root" == *'.env{,/,/**}" rwlkmx,'* && "$root" != *'.git{,/,/**}" wl,'* \
   && "$layer" == *'.env{,/,/**}" rwlkmx,'* && "$layer" == *'.git{,/,/**}" wl,'* \
   && "$prof" == *"ix -> &$lname,"* ]] \
  && ok "a bare layer stacks every group; the sandbox profile applies only deny-list" \
  || nope "a bare layer stacks every group; the sandbox profile applies only deny-list" "$prof"

prof=$("$KLOD" --exec-layer /usr/bin/bash=git-read-only --print-profile "$D" 2>&1)
root_name=$(sed -n 's/^profile \(.*\) flags=(attach_disconnected.*/\1/p' <<< "$prof" | head -n 1)
lname=$(layer_name "$prof")
layer=$(layer_block "$prof" "$lname")
[[ "$layer" == *'.git{,/,/**}" wl,'* && "$layer" != *'.env{,/,/**}" rwlkmx,'* ]] \
  && ok "=git-read-only adds one group to the layer" \
  || nope "=git-read-only adds one group to the layer" "$prof"
if grep -q 'change_profile' <<< "$layer" || grep -qF "ptrace peer=$root_name," <<< "$layer"; then
  nope "a layer profile has neither change_profile nor ptrace access to the sandbox profile" "$layer"
else
  ok "a layer profile has neither change_profile nor ptrace access to the sandbox profile"
fi

D=$(git_fixture)
mkdir -p "$D/.gh"
printf 'GH_MARKER\n' > "$D/.gh/config.yml"
printf 'agent-only: .gh\n' >> "$D/.agentsdeny"
prof=$("$KLOD" --exec-layer /usr/bin/bash --print-profile "$D" 2>&1)
root=$(root_block "$prof")
lname=$(layer_name "$prof")
layer=$(layer_block "$prof" "$lname")
[[ "$root" != *'.gh{,/,/**}'* && "$layer" == *'.gh{,/,/**}'* ]] \
  && ok "an agent-only entry is denied in the layer, not in the sandbox profile" \
  || nope "an agent-only entry is denied in the layer, not in the sandbox profile" "$prof"

prof=$("$KLOD" --print-profile "$D" 2>&1)
[[ "$prof" != *'.gh{,/,/**}'* ]] \
  && ok "without a layer an agent-only entry is not denied" \
  || nope "without a layer an agent-only entry is not denied" "$prof"

prof=$("$KLOD" --exec-layer /usr/bin/bash=deny-list --print-profile "$D" 2>&1)
lname=$(layer_name "$prof")
layer=$(layer_block "$prof" "$lname")
[[ "$layer" != *'.gh{,/,/**}'* && "$layer" == *'.env{,/,/**}" rwlkmx,'* ]] \
  && ok "a layer that names deny-list does not apply agent-only" \
  || nope "a layer that names deny-list does not apply agent-only" "$prof"

E=$(new_fixture)
printf 'agent-only:\n' > "$E/.agentsdeny"
out=$("$KLOD" --print-profile "$E" 2>&1); rc=$?
[[ $rc == 1 && "$out" == *"agent-only: needs a path"* ]] \
  && ok "agent-only without a path stops" \
  || nope "agent-only without a path stops" "exit $rc: $out"

prof=$("$KLOD" --exec-layer klod --print-profile "$D" 2>&1)
[[ "$prof" == *"\"$KLOD_DIR/klod\" ix -> &"* ]] \
  && ok "a relative executable resolves against klod's directory" \
  || nope "a relative executable resolves against klod's directory" "$prof"

if out=$("$KLOD" --exec-layer /usr/bin/bash --exec-layer /usr/bin/perl=git-read-only \
           --print-profile "$D" 2>&1 \
         | apparmor_parser -Q -K -T --features-file /etc/apparmor.d/abi/4.0 -S 2>&1 >/dev/null); then
  ok "profile with two stacked layers compiles"
else
  nope "profile with two stacked layers compiles" "$out"
fi

for bad in "/nonexistent/klod-exe-$$|does not exist" \
           "README.md|not an executable regular file" \
           "/usr/bin/bash=no-such-group|unknown rule group" \
           "/usr/bin/bash=|group list after = is empty" \
           "/usr/bin/bash=-deny-list|cannot remove"; do
  arg="${bad%%|*}"; want="${bad#*|}"
  out=$("$KLOD" --exec-layer "$arg" --print-profile "$D" 2>&1); rc=$?
  [[ $rc == 1 && "$out" == *"$want"* ]] \
    && ok "--exec-layer $arg stops" \
    || nope "--exec-layer $arg stops" "exit $rc: $out"
done
out=$("$KLOD" --exec-layer /usr/bin/bash --exec-layer /usr/bin/bash --print-profile "$D" 2>&1); rc=$?
[[ $rc == 1 && "$out" == *"bound twice"* ]] \
  && ok "--exec-layer: an executable bound twice stops" \
  || nope "--exec-layer: an executable bound twice stops" "exit $rc: $out"
D=$(new_fixture)
out=$("$KLOD" --exec-layer /usr/bin/bash=git-read-only --print-profile "$D" 2>&1); rc=$?
[[ $rc == 1 && "$out" == *"not in a Git repository"* ]] \
  && ok "a layer that applies git-read-only stops outside a Git repository" \
  || nope "a layer that applies git-read-only stops outside a Git repository" "exit $rc: $out"

# Runtime: the process outside the layer keeps write access to .git and read
# access to an agent-only path; the layered bash has neither. The outer
# process must not be /usr/bin/bash (it would transition at startup); perl
# starts the layered bash as a child.
if ! command -v perl >/dev/null 2>&1; then
  nope "exec-layer runtime test can run" "perl is not installed"
else
  D=$(git_fixture)
  mkdir -p "$D/.gh"
  printf 'GH_MARKER\n' > "$D/.gh/config.yml"
  printf 'agent-only: .gh\n' >> "$D/.agentsdeny"
  out=$("$KLOD" --exec-layer /usr/bin/bash --run "$D" -- perl -e '
    open(my $f, ">", ".git/outer-write") or die "outer git: $!";
    close $f;
    open(my $g, "<", ".gh/config.yml") or die "outer gh: $!";
    my $gh = <$g>; close $g; chomp $gh;
    print "outer-gh=$gh ";
    system("/usr/bin/bash", "-c", "cat .gh/config.yml 2>/dev/null | grep -q GH_MARKER; echo inner-gh=\$?; touch .git/inner-write 2>/dev/null; echo inner-git=\$?");
  ' 2>&1)
  [[ "$out" == *"outer-gh=GH_MARKER"* && "$out" == *"inner-gh="[1-9]* && "$out" == *"inner-git="[1-9]* \
     && -e "$D/.git/outer-write" && ! -e "$D/.git/inner-write" ]] \
    && ok "outside the layer .git is writable and .gh readable, the layered bash has neither" \
    || nope "outside the layer .git is writable and .gh readable, the layered bash has neither" "$out"
fi

# The unload loop takes the pid before "//" and removes children before
# their parent, so the next run unloads an exited sandbox's profile and its
# children.
D=$(git_fixture)
prefix="klod_${D##*/}_"; prefix="${prefix//[^A-Za-z0-9_-]/_}"
"$KLOD" --exec-layer /usr/bin/bash --run "$D" -- true >/dev/null 2>&1
before=$(sudo sed -n 's/^\([^ ]*\) (.*/\1/p' /sys/kernel/security/apparmor/profiles | grep -F -- "$prefix" | sort)
"$KLOD" --run "$D" -- true >/dev/null 2>&1
after=$(sudo sed -n 's/^\([^ ]*\) (.*/\1/p' /sys/kernel/security/apparmor/profiles | grep -F -- "$prefix" | sort)
left=$(comm -12 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | sed '/^$/d')
if [[ -z "$before" ]]; then
  nope "the next run unloads the exited sandbox's profile and its children" \
    "no profile $prefix* is loaded after the first run"
elif [[ -n "$left" ]]; then
  nope "the next run unloads the exited sandbox's profile and its children" "still loaded: $left"
else
  ok "the next run unloads the exited sandbox's profile and its children"
fi
echo

# --deny <path> denies a path that .agentsdeny does not list.
echo "--deny:"
D=$(new_fixture)
X=$(mktemp -d "${TMPDIR:-/tmp}/klod-deny.XXXXXX"); FIXTURES+=("$X")
mkdir "$X/secrets"
printf 'DENY_OPTION_MARKER_4471\n' > "$X/secrets/token"
out=$("$KLOD" --run "$D" -- cat "$X/secrets/token" 2>&1)
[[ "$out" == *DENY_OPTION_MARKER_4471* ]] \
  && ok "control: without --deny the file is readable inside" \
  || nope "control: without --deny the file is readable inside" "$out"
out=$("$KLOD" --deny "$X/secrets" --run "$D" -- bash -c "cat '$X/secrets/token'; ls '$X/secrets'" 2>&1)
[[ "$out" == *DENY_OPTION_MARKER_4471* || "$out" == *token$'\n'* ]] \
  && nope "--deny: the directory's file is unreadable and unlisted inside" "LEAKED: $out" \
  || ok "--deny: the directory's file is unreadable and unlisted inside"
out=$("$KLOD" --deny 2>&1); rc=$?
[[ $rc == 2 && "$out" == *"--deny needs a path"* ]] \
  && ok "--deny without a path stops" || nope "--deny without a path stops" "exit $rc: $out"
out=$("$KLOD" --exec-grant test/x=git-write 2>&1); rc=$?
[[ $rc == 2 && "$out" == *"unknown option --exec-grant"* ]] \
  && ok "a removed option stops as unknown" || nope "a removed option stops as unknown" "exit $rc: $out"
echo

# --federation <project-dir>: another project's .agentsdeny entries are added,
# resolved against that project's directory, in the same rule groups.
echo "federation:"
D=$(new_fixture)
P=$(new_fixture)
X=$(new_fixture)
printf 'PRIMARY_FEDERATION_MARKER\n' > "$D/primary.env"
printf '.env\nsub/peer.env\n' > "$P/.agentsdeny"
mkdir -p "$P/sub"
printf 'PEER_FEDERATION_MARKER\n' > "$P/.env"
printf 'PEER_SUB_MARKER\n' > "$P/sub/peer.env"
prof=$("$KLOD" --federation "$P" --print-profile "$D" 2>&1)
[[ "$prof" == *"deny \"$D/primary.env{,/,/**}\" "* \
   && "$prof" == *"deny \"$P/.env{,/,/**}\" "* \
   && "$prof" == *"deny \"$P/sub/peer.env{,/,/**}\" "* ]] \
  && ok "--federation adds the peer's entries relative to the peer directory" \
  || nope "--federation adds the peer's entries relative to the peer directory" "$prof"

printf 'agent-only: peer.token\n' >> "$P/.agentsdeny"
printf 'PEER_AGENT_ONLY_MARKER\n' > "$P/peer.token"
prof=$("$KLOD" --federation "$P" --print-profile "$D" 2>&1)
prof_layer=$("$KLOD" --exec-layer /usr/bin/bash=agent-only --federation "$P" --print-profile "$D" 2>&1)
[[ "$prof" != *"$P/peer.token"* && "$prof_layer" == *"deny \"$P/peer.token{,/,/**}\" "* ]] \
  && ok "--federation keeps a peer's agent-only entry out of the sandbox profile and in the layer" \
  || nope "--federation keeps a peer's agent-only entry out of the sandbox profile and in the layer" "$prof_layer"

prof=$("$KLOD" --federation "$D" --federation "$P" --federation "$P" --print-profile "$D" 2>&1)
[[ "$prof" == *"deny \"$P/.env{,/,/**}\" "* ]] \
  && ok "--federation ignores the primary project and duplicates" \
  || nope "--federation ignores the primary project and duplicates" "$prof"

out=$("$KLOD" --federation "$X/nope" --print-profile "$D" 2>&1); rc=$?
[[ $rc == 1 && "$out" == *"no such directory"* ]] \
  && ok "--federation with a missing directory stops" \
  || nope "--federation with a missing directory stops" "exit $rc: $out"
mkdir "$X/empty"
out=$("$KLOD" --federation "$X/empty" --print-profile "$D" 2>&1); rc=$?
[[ $rc == 1 && "$out" == *"no readable .agentsdeny"* ]] \
  && ok "--federation without a peer .agentsdeny stops" \
  || nope "--federation without a peer .agentsdeny stops" "exit $rc: $out"

out=$("$KLOD" --federation "$P" --run "$D" -- bash -c \
  "printf 'p='; cat primary.env 2>/dev/null; printf 'q='; cat '$P/.env' 2>/dev/null; echo end" 2>&1)
[[ "$out" == *"p=q=end"* && "$out" != *PRIMARY_FEDERATION_MARKER* \
   && "$out" != *PEER_FEDERATION_MARKER* ]] \
  && ok "--federation blocks the primary's and the peer's listed files inside" \
  || nope "--federation blocks the primary's and the peer's listed files inside" "LEAKED or did not run: $out"
echo

# ptrace: a process inside has ptrace access only to processes of the same
# sandbox, so it cannot read the environment of a process outside.
echo "ptrace:"
D=$(new_fixture)
KLOD_TEST_ENV=OUTSIDE_ENV_MARKER_7391 sleep 120 &
outside=$!
out=$(tr '\0' '\n' < "/proc/$outside/environ" 2>&1)
[[ "$out" == *OUTSIDE_ENV_MARKER_7391* ]] \
  && ok "control: outside the sandbox the environment of the process is readable" \
  || nope "control: outside the sandbox the environment of the process is readable" "$out"
out=$("$KLOD" --run "$D" -- bash -c "tr '\\0' '\\n' < /proc/$outside/environ; cat /proc/$outside/environ | tr '\\0' '\\n'; echo done" 2>&1)
[[ "$out" == *done* && "$out" != *OUTSIDE_ENV_MARKER_7391* ]] \
  && ok "inside, the environment of a process outside is unreadable" \
  || nope "inside, the environment of a process outside is unreadable" "LEAKED or did not run: $out"
out=$("$KLOD" --run "$D" -- bash -c "head -c 64 /proc/$outside/mem >/dev/null 2>&1; echo mem=\$?" 2>/dev/null)
[[ "$out" == mem=* && "$out" != "mem=0" ]] \
  && ok "inside, the memory of a process outside is unreadable" \
  || nope "inside, the memory of a process outside is unreadable" "$out"
out=$("$KLOD" --run "$D" -- bash -c "tr '\\0' ' ' < /proc/$outside/cmdline" 2>/dev/null)
[[ "$out" == *"sleep 120"* ]] \
  && ok "inside, the argument list of a process outside is readable (documented)" \
  || nope "inside, the argument list of a process outside is readable (documented)" "$out"
kill "$outside" 2>/dev/null
out=$("$KLOD" --run "$D" -- bash -c 'KLOD_TEST_ENV=INSIDE_ENV_MARKER_5512 sleep 20 & sleep 0.5; tr "\0" "\n" < /proc/$!/environ; kill $!' 2>&1)
[[ "$out" == *INSIDE_ENV_MARKER_5512* ]] \
  && ok "inside, the environment of another process of the same sandbox is readable" \
  || nope "inside, the environment of another process of the same sandbox is readable" "$out"
rm -f "$D/inside.pid"
"$KLOD" --run "$D" -- bash -c 'echo $$ > inside.pid; KLOD_TEST_ENV=INSIDE_OUT_MARKER_9034 exec sleep 15' >/dev/null 2>&1 &
for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$D/inside.pid" ]] && break; sleep 0.5; done
out=$(tr '\0' '\n' < "/proc/$(cat "$D/inside.pid" 2>/dev/null)/environ" 2>&1)
[[ "$out" == *INSIDE_OUT_MARKER_9034* ]] \
  && ok "outside, the environment of a process inside is readable" \
  || nope "outside, the environment of a process inside is readable" "$out"
kill "$(cat "$D/inside.pid" 2>/dev/null)" 2>/dev/null
wait 2>/dev/null
echo

# --- summary ---------------------------------------------------------------

echo "============================================"
echo "PASS: $PASS   FAIL: $FAIL"
if (( FAIL > 0 )); then
  printf 'Failed:\n'
  printf '  - %s\n' "${FAILED_NAMES[@]}"
  exit 1
fi
echo "All tests passed."
exit 0
