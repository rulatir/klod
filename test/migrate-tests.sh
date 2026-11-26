#!/bin/bash
#
# Tests of the claude-desktop provisioner's migration into ~/.claude and of
# lib/claude-config-merge. Every test runs on a temporary HOME.

set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CDP="$ROOT/provisioners/claude-desktop"
MERGE="$ROOT/lib/claude-config-merge"
unset CLAUDE_CONFIG_DIR

PASS=0
FAIL=0
FAILED_NAMES=()
ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
nope() { FAIL=$((FAIL+1)); FAILED_NAMES+=("$1"); printf '  FAIL %s\n     %s\n' "$1" "$2"; }
check() { if eval "$2"; then ok "$1"; else nope "$1" "${3:-}"; fi; }

FIXTURES=()
new_fixture() {
  local d
  d=$(mktemp -d "${TMPDIR:-/tmp}/migrate-test.XXXXXX")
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

# run_cdp <home> <cwd> [settings...]: runs the provisioner as agent would for
# profile t, whose claude-desktop profile is t. Prints stderr, returns status.
run_cdp() {
  local h="$1" cwd="$2"
  shift 2
  (cd "$cwd" && HOME="$h" XDG_CONFIG_HOME="$h/.config" AGENT_PROFILE=t \
     AGENT_PROFILE_DIR="$h/.config/claude-agent/profiles/t" \
     "$CDP" "$@" -- claude-launcher --profile t 2>&1 >/dev/null)
}
# The command stand-in: the provisioner runs "claude-launcher" from PATH.
BIN=$(new_fixture)
printf '#!/bin/sh\nexit 0\n' > "$BIN/claude-launcher"
chmod +x "$BIN/claude-launcher"
export PATH="$BIN:$PATH"
# pacman stand-in: reports $FAKE_RELEASE, so lib/repair-2026-11-10 runs only
# in the tests that set it to the release it repairs.
printf '#!/bin/sh\necho "claude-desktop-extra ${FAKE_RELEASE:-0-0}"\n' > "$BIN/pacman"
chmod +x "$BIN/pacman"

# entry <uuid> <iso time> [text]: one transcript line.
entry() { printf '{"uuid":"%s","timestamp":"%s","text":"%s"}\n' "$1" "$2" "${3:-}"; }

# make_home: a ~/.claude, a profile config directory and a sidebar.
make_home() {
  local h c p
  h=$(new_fixture)
  c="$h/.claude" p="$h/.config/claude-agent/profiles/t/claude-code"
  mkdir -p "$c/projects/-p" "$c/plans" "$c/cache" "$h/store" \
           "$p/projects/-p/memory" "$p/projects/-q" "$p/plans" "$p/cache" "$p/sessions"
  echo '{"theme":"dark"}' > "$c/settings.json"
  ln -s "$c/settings.json" "$p/settings.json"
  ln -s "$h/store" "$c/projects/-p/memory"

  { entry a 2026-01-01T00:00:01Z; entry b 2026-01-01T00:00:02Z; } > "$c/projects/-p/S1.jsonl"
  { entry a 2026-01-01T00:00:01Z; entry c 2026-01-01T00:00:03Z; } > "$p/projects/-p/S1.jsonl"
  entry d 2026-01-02T00:00:00Z > "$p/projects/-q/S2.jsonl"
  printf '{"display":"one","timestamp":1000}\n{"display":"three","timestamp":3000}\n' > "$c/history.jsonl"
  printf '{"display":"two","timestamp":2000}\n{"display":"three","timestamp":3000}\n' > "$p/history.jsonl"

  printf 'abc\n' > "$c/plans/contained.md"
  printf 'abc\ndef\n' > "$p/plans/contained.md"
  printf 'target\n' > "$c/plans/conflict.md"
  printf 'profile\n' > "$p/plans/conflict.md"
  touch -d '2026-01-01' "$c/plans/conflict.md"
  touch -d '2026-01-02' "$p/plans/conflict.md"

  echo '{"a":1,"p":{"x":1},"keep":true}' > "$h/.claude.json"
  echo '{"a":2,"p":{"y":2},"b":3}' > "$p/.claude.json"
  touch -d '2026-01-01' "$h/.claude.json"
  touch -d '2026-01-02' "$p/.claude.json"

  printf 'new-target' > "$c/cache/blob"
  printf 'old-profile' > "$p/cache/blob"
  touch -d '2026-01-01' "$p/cache/blob"
  touch -d '2026-01-02' "$c/cache/blob"
  printf 'only' > "$p/cache/only-profile"
  echo '{"pid":1,"sessionId":"S0"}' > "$p/sessions/1.json"
  mkdir -p "$p/plugins/cache"
  printf 'code' > "$p/plugins/cache/plugin-file"
  echo '{"old":true}' > "$p/.claude.json.backup"

  # Memory: x.md in the store and y.md in the profile share the name "x";
  # the profile copy contains the store copy, so it wins under its filename.
  printf -- '---\nname: x\ndescription: x\n---\nfact\n' > "$h/store/x.md"
  printf -- '---\nname: x\ndescription: x\n---\nfact\nmore\n' > "$p/projects/-p/memory/y.md"
  printf -- '---\nname: z\ndescription: zed\n---\nzed\n' > "$p/projects/-p/memory/z.md"
  printf -- '---\nname: v\n---\nv\n' > "$h/store/v.md"
  printf -- '---\nname: w\n---\nw\n' > "$h/store/w.md"
  printf -- '- [X](x.md) — store line\n- [Gone](gone.md) — dangling\n- [V](v.md); [W2](w2.md)\n' \
    > "$h/store/MEMORY.md"
  printf -- '- [Y](y.md) — profile line\n- [Z](z.md) — zed line\n' > "$p/projects/-p/memory/MEMORY.md"

  mkdir -p "$h/.config/Claude-t/claude-code-sessions/acc/org"
  local i=0 s
  for s in S1:/p S2:/q; do
    i=$((i+1))
    printf '{"cliSessionId":"%s","cwd":"%s","title":"t%s"}\n' "${s%%:*}" "${s#*:}" "$i" \
      > "$h/.config/Claude-t/claude-code-sessions/acc/org/local_$i.json"
  done
  printf '%s\n' "$h"
}

# lines_kept <before> <after>: every line of <before> is a line of <after>.
lines_kept() { [[ -z "$(grep -vxFf "$2" "$1")" ]]; }

# tree_sums <dir>: "<sha256>  <path>" for every regular file, sorted.
tree_sums() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0r sha256sum); }

echo "migrate test suite"
echo

echo "[migrate]"
H=$(make_home)
C="$H/.claude" PD="$H/.config/claude-agent/profiles/t" P="$H/.config/claude-agent/profiles/t/claude-code"
mkdir -p "$H/work"
cp -a "$P" "$H/before"
# Sidebar transcripts before migration.
mkdir -p "$H/sidebar-before"
for f in "$H"/.config/Claude-t/claude-code-sessions/acc/org/*.json; do
  sid=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["cliSessionId"])' "$f")
  cwd=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["cwd"])' "$f")
  slug="${cwd//[^A-Za-z0-9-]/-}"
  cp "$P/projects/$slug/$sid.jsonl" "$H/sidebar-before/$sid.jsonl"
done
out=$(run_cdp "$H" "$H/work"); st=$?
check "provisioner succeeds" '(( st == 0 ))' "status $st: $out"
check "profile directory becomes a link to ~/.claude" \
  '[[ -L "$P" && "$(readlink "$P")" == "$C" ]]' "$(ls -la "$PD")"
check "~/.claude.json unchanged" '[[ "$(cat "$H/.claude.json")" == "{\"a\":1,\"p\":{\"x\":1},\"keep\":true}" ]]' "$(cat "$H/.claude.json")"
check "jsonl: shared start first, then target's lines, then profile's" \
  '[[ "$(grep -o "\"uuid\":\"[a-z]\"" "$C/projects/-p/S1.jsonl" | tr -d "\n")" == "\"uuid\":\"a\"\"uuid\":\"b\"\"uuid\":\"c\"" ]]' \
  "$(cat "$C/projects/-p/S1.jsonl")"
check "jsonl: each line once, both copies' lines kept" \
  '[[ "$(grep -o "one\|two\|three" "$C/history.jsonl" | sort | tr "\n" " ")" == "one three two " ]]' \
  "$(cat "$C/history.jsonl")"
check "profile-only transcript copied" '[[ -f "$C/projects/-q/S2.jsonl" ]]'
check "markdown: the copy that contains the other wins" \
  '[[ "$(cat "$C/plans/contained.md")" == $'"'"'abc\ndef'"'"' ]]'
check "markdown: newer copy wins a conflict" '[[ "$(cat "$C/plans/conflict.md")" == profile ]]'
check "markdown: losing target copy set aside" \
  '[[ "$(cat "$PD"/migration-set-aside/*/claude/plans/conflict.md)" == target ]]'
check "json: key by key, newer side wins a shared key" \
  '[[ "$(python3 -c "import json;print(json.dumps(json.load(open(\"$C/.claude.json\")),sort_keys=True))")" == "{\"a\": 2, \"b\": 3, \"keep\": true, \"p\": {\"x\": 1, \"y\": 2}}" ]]' \
  "$(cat "$C/.claude.json")"
check "json: profile's .claude.json merged into ~/.claude/.claude.json" '[[ -f "$C/.claude.json" && ! -L "$C/.claude.json" ]]'
check "earlier copies of .claude.json not merged" '[[ ! -e "$C/.claude.json.backup" ]]'
check "binary: newer target copy stays" '[[ "$(cat "$C/cache/blob")" == new-target ]]'
check "profile-only file copied" '[[ "$(cat "$C/cache/only-profile")" == only ]]'
check "same-target link left alone" '[[ ! -L "$C/settings.json" ]]'
check "plugins/ not merged" '[[ ! -e "$C/plugins" ]]'
check "memory: pair by name, containing copy wins under its filename" \
  '[[ -f "$H/store/y.md" && ! -e "$H/store/x.md" && "$(cat "$H/store/y.md")" == *more* ]]' \
  "$(ls "$H/store")"
check "memory: losing store copy set aside" '[[ -f $(echo "$PD"/migration-set-aside/*/claude/projects/-p/memory/x.md) ]]'
check "memory: index keeps store lines, takes the winning side's line, adds profile files" \
  '[[ "$(cat "$H/store/MEMORY.md")" == $'"'"'- [Y](y.md) — profile line\n- [V](v.md); [W2](w2.md)\n- [Z](z.md) — zed line'"'"' ]]' \
  "$(cat "$H/store/MEMORY.md")"
check "memory: line with only missing links dropped and reported" 'grep -q "drop-line.*gone.md" "$PD"/migration-*.log'
check "memory: missing link in a kept line reported" 'grep -q "drop-link.*w2.md" "$PD"/migration-*.log'
check "memory: store file without a line stays without one" '! grep -q "w.md)" "$H/store/MEMORY.md"'

# Requirement 8: every sidebar record's transcript resolves under the
# profile's config directory with every entry it had before.
all=1
for f in "$H"/.config/Claude-t/claude-code-sessions/acc/org/*.json; do
  sid=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["cliSessionId"])' "$f")
  cwd=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["cwd"])' "$f")
  slug="${cwd//[^A-Za-z0-9-]/-}"
  t="$P/projects/$slug/$sid.jsonl"
  [[ -f "$t" ]] && lines_kept "$H/sidebar-before/$sid.jsonl" "$t" || all=0
done
check "every sidebar transcript resolves with all its entries" '(( all ))'

# Requirement 6: the profile's files are kept, unchanged, in the set-aside
# directory.
check "nothing deleted: profile kept in set-aside" \
  '[[ "$(tree_sums "$H/before")" == "$(tree_sums "$PD"/migration-set-aside/*/profile)" ]]'

sums=$(tree_sums "$C"; tree_sums "$H/store"; sha256sum "$H/.claude.json")
logs=$(ls "$PD"/migration-*.log)
out=$(run_cdp "$H" "$H/work"); st=$?
check "second run succeeds" '(( st == 0 ))' "$out"
check "second run changes nothing" \
  '[[ "$sums" == "$(tree_sums "$C"; tree_sums "$H/store"; sha256sum "$H/.claude.json")" && "$logs" == "$(ls "$PD"/migration-*.log)" ]]'
echo

echo "[in use]"
H=$(make_home)
P="$H/.config/claude-agent/profiles/t/claude-code"
mkdir -p "$H/work"
# A process of the first design: its environment points at the profile.
CLAUDE_CONFIG_DIR="$P" sleep 60 & user=$!
before=$(tree_sums "$P")
out=$(run_cdp "$H" "$H/work"); st=$?
kill "$user"; wait "$user" 2>/dev/null
check "a process with CLAUDE_CONFIG_DIR = profile stops migration" \
  '(( st != 0 )) && [[ "$out" == *"processes still run with CLAUDE_CONFIG_DIR=$P"* && ! -L "$P" && "$before" == "$(tree_sums "$P")" ]]' \
  "status $st: $out"
out=$(run_cdp "$H" "$H/work"); st=$?
check "once it exits, migration runs" '(( st == 0 )) && [[ -L "$P" ]]' "status $st: $out"

H=$(make_home)
P="$H/.config/claude-agent/profiles/t/claude-code"
mkdir -p "$H/work"
cp "$H/.claude/projects/-p/S1.jsonl" "$H/S1-before"
# A process that has the target transcript open.
sleep 60 < "$H/.claude/projects/-p/S1.jsonl" & holder=$!
out=$(run_cdp "$H" "$H/work"); st=$?
kill "$holder"; wait "$holder" 2>/dev/null
check "open file: provisioner continues and warns" '(( st == 0 )) && [[ "$out" == *"open files deferred"* ]]' "status $st: $out"
check "open file: deferred, profile stays a directory" \
  '[[ ! -L "$P" && -f "$P/projects/-p/S1.jsonl" ]] && cmp -s "$H/S1-before" "$H/.claude/projects/-p/S1.jsonl"'
check "open file: other files merged" '[[ -f "$H/.claude/projects/-q/S2.jsonl" ]]'
out=$(run_cdp "$H" "$H/work"); st=$?
check "later run finishes the migration" \
  '(( st == 0 )) && [[ -L "$P" ]] && grep -q "\"uuid\":\"c\"" "$H/.claude/projects/-p/S1.jsonl"' "status $st: $out"
echo

echo "[provisioner]"
H=$(new_fixture)
mkdir -p "$H/proj"
out=$(run_cdp "$H" "$H/proj" --colour=red); st=$?
check "unknown setting stops" '(( st != 0 )) && [[ "$out" == *"unknown setting --colour=red"* ]]' "$out"
# The stub launcher applies the claude-desktop launcher's rule: an empty
# CLAUDE_CONFIG_DIR becomes ~/.claude-<profile>.
printf '#!/bin/bash\n[[ -z "${CLAUDE_CONFIG_DIR:-}" ]] && CLAUDE_CONFIG_DIR="$HOME/.claude-t"\necho "$CLAUDE_CONFIG_DIR" >&2\n' > "$BIN/claude-launcher"
out=$(run_cdp "$H" "$H/proj"); st=$?
check "launcher gets CLAUDE_CONFIG_DIR = ~/.claude" \
  '(( st == 0 )) && grep -qxF "$H/.claude" <<< "$out"' "$out"
out=$(cd "$H/proj" && HOME="$H" CLAUDE_CONFIG_DIR="$H/x" AGENT_PROFILE_DIR="$H/pd" \
  "$CDP" -- claude-launcher 2>&1); st=$?
check "a set CLAUDE_CONFIG_DIR stays and is reported" \
  '(( st == 0 )) && [[ "$out" == *"WARNING: CLAUDE_CONFIG_DIR is set to $H/x"* ]] && grep -qxF "$H/x" <<< "$out"' "$out"
printf '#!/bin/sh\nexit 0\n' > "$BIN/claude-launcher"
echo

echo "[repair 2026-11-10]"
# repair_home: a migrated profile, a ~/.claude-t that the launcher made,
# and a sidebar record whose session claude-desktop replaced at 01:18:09
# local time after "Session not found".
repair_home() {
  local h a
  h=$(new_fixture)
  a="$h/.config/Claude-t"
  mkdir -p "$h/.claude/projects/-p" "$h/.claude-t/projects/-p" "$h/proj" \
           "$a/claude-code-sessions/acc/org" "$a/logs" "$h/.config/claude-agent/profiles/t"
  ln -s "$h/.claude" "$h/.config/claude-agent/profiles/t/claude-code"
  : > "$h/.config/claude-agent/profiles/t/migration-20261110T001625Z.log"
  echo '{"a":1,"userID":"old","p":{"x":1}}' > "$h/.claude.json"
  echo '{"b":2,"userID":"new","p":{"y":2}}' > "$h/.claude-t/.claude.json"
  entry o1 2026-11-09T23:00:00Z > "$h/.claude/projects/-p/OLD.jsonl"
  entry n1 2026-11-10T00:18:30Z > "$h/.claude-t/projects/-p/NEW.jsonl"
  printf '{"sessionId":"local_r","cliSessionId":"NEW","cwd":"/p","lastAssistantCliSessionId":"NEW"}' \
    > "$a/claude-code-sessions/acc/org/local_r.json"
  chmod 600 "$a/claude-code-sessions/acc/org/local_r.json"
  printf '%s [info] [CCD] clearStaleResumeHandle session=local_r reason=cli_resume_not_found_result dropping cliSessionId=OLD unarchivedCliSessionId=undefined\n' \
    "$(TZ=Europe/Warsaw date -d '2026-11-10T00:18:09Z' '+%F %T')" > "$a/logs/main.log"
  printf '%s\n' "$h"
}
REC=.config/Claude-t/claude-code-sessions/acc/org/local_r.json
cli_id() { python3 -I -c 'import json,sys;j=json.load(open(sys.argv[1]));print(j["cliSessionId"],j["lastAssistantCliSessionId"])' "$1"; }
export TZ=Europe/Warsaw
export FAKE_RELEASE=4.23118.0-6

H=$(repair_home)
# The record's slug is that of cwd /p: -p.
out=$(run_cdp "$H" "$H/proj"); st=$?
check "repair: record names the removed session again" \
  '(( st == 0 )) && [[ "$(cli_id "$H/$REC")" == "OLD OLD" ]]' "status $st: $out"
check "repair: record mode kept, old record kept" \
  '[[ "$(stat -c %a "$H/$REC")" == 600 ]] && grep -q "\"NEW\"" "$H/.config/claude-agent/profiles/t/repair-2026-11-10-records/local_r.json"'
check "repair: ~/.claude-t merged and linked" \
  '[[ -L "$H/.claude-t" && -f "$H/.claude/projects/-p/NEW.jsonl" ]]' \
  "$(ls -la "$H"; cat "$H/.claude.json")"
check "repair: ~/.claude.json keeps its keys and gains the missing ones" \
  '[[ "$(python3 -I -c "import json,sys;print(json.dumps(json.load(open(sys.argv[1])),sort_keys=True))" "$H/.claude.json")" == "{\"a\": 1, \"b\": 2, \"p\": {\"x\": 1, \"y\": 2}, \"userID\": \"old\"}" ]] && ls "$H"/.config/claude-agent/profiles/t/migration-set-aside/*/launcher-claude.json >/dev/null' \
  "$(cat "$H/.claude.json")"
check "repair: done marker" '[[ -f "$H/.config/claude-agent/profiles/t/repair-2026-11-10.done" ]]'
echo '{"sessionId":"local_r","cliSessionId":"LATER","cwd":"/p","lastAssistantCliSessionId":"LATER"}' > "$H/$REC"
out=$(run_cdp "$H" "$H/proj"); st=$?
check "repair: a later run changes nothing" '(( st == 0 )) && [[ "$(cli_id "$H/$REC")" == "LATER LATER" ]]' "$out"

H=$(repair_home)
out=$(FAKE_RELEASE=4.0.0-1 run_cdp "$H" "$H/proj"); st=$?
check "repair: other release does nothing" \
  '(( st == 0 )) && [[ "$(cli_id "$H/$REC")" == "NEW NEW" && ! -L "$H/.claude-t" ]] && [[ "$out" == *"nothing done"* ]] && [[ ! -e "$H/.config/claude-agent/profiles/t/repair-2026-11-10.done" ]]' "$out"

H=$(repair_home)
rm "$H/.config/claude-agent/profiles/t/migration-20261110T001625Z.log"
: > "$H/.config/claude-agent/profiles/t/migration-20261111T000000Z.log"
out=$(run_cdp "$H" "$H/proj"); st=$?
check "repair: a removal before the migration is not reverted" \
  '(( st == 0 )) && [[ "$(cli_id "$H/$REC")" == "NEW NEW" ]]' "$out"

H=$(repair_home)
entry n0 2026-11-09T22:00:00Z > "$H/.claude-t/projects/-p/NEW.jsonl"
out=$(run_cdp "$H" "$H/proj"); st=$?
check "repair: a session older than the removal stays" \
  '(( st == 0 )) && [[ "$(cli_id "$H/$REC")" == "NEW NEW" ]]' "$out"

H=$(repair_home)
python3 -I -c 'import time; time.sleep(60)' "--user-data-dir=$H/.config/Claude-t" & app=$!
sleep 0.2
out=$(run_cdp "$H" "$H/proj"); st=$?
kill "$app"; wait "$app" 2>/dev/null
check "repair: waits while claude-desktop runs" \
  '(( st == 0 )) && [[ "$(cli_id "$H/$REC")" == "NEW NEW" && ! -e "$H/.config/claude-agent/profiles/t/repair-2026-11-10.done" ]] && [[ "$out" == *"is running"* ]]' "$out"
out=$(run_cdp "$H" "$H/proj"); st=$?
check "repair: next run after the app quit repairs" '(( st == 0 )) && [[ "$(cli_id "$H/$REC")" == "OLD OLD" ]]' "$out"
unset FAKE_RELEASE TZ
echo

echo "[dry run]"
H=$(make_home)
P="$H/.config/claude-agent/profiles/t/claude-code"
before=$(tree_sums "$H")
out=$("$MERGE" --dry-run --src "$P" --dst "$H/.claude" --global-config "$H/.claude.json" \
  --set-aside "$H/sa" --log "$H/log" 2>&1); st=$?
check "dry run reports and changes nothing" \
  '(( st == 0 )) && [[ "$out" == *union* && "$before" == "$(tree_sums "$H")" && ! -e "$H/sa" ]]' \
  "status $st: $out"
echo

echo "passed: $PASS, failed: $FAIL"
(( FAIL == 0 )) || { printf '  %s\n' "${FAILED_NAMES[@]}"; exit 1; }
