#!/usr/bin/env bash
# revive list finds a session in the folder Claude resumes it in, after a cd or a move,
# and spawn finds clones in both home layouts (~/<host>/<owner>/<repo> and
# ~/src/<host>/<owner>/<repo>). Runs against a private HOME and tmux socket folder, with
# no tmux server and a stub claude, so it never reaches the caller's sessions or Claude.
#
#   plugins/relay/tests/home-layouts.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

skills=$(dirname "$(realpath "$0")")/../skills
readonly spawn_script=$skills/spawn/scripts/spawn.sh
readonly revive_script=$skills/revive/scripts/revive.sh

sandbox=$(mktemp -d)
readonly sandbox
trap 'rm -rf -- "$sandbox"' EXIT

unset TMUX # set inside tmux, it would point tmux at the caller's server
export TMUX_TMPDIR=$sandbox/tmux HOME=$sandbox/home
# The preferences this test relies on, whatever the user's settings file says (a
# malformed file still fails it: ~/.config/toolshed/config is read, as in real use).
export TOOLSHED_REVIVE_DEFAULT_DAYS=3 TOOLSHED_SPAWN_FIND_MAX_DEPTH=5 \
  TOOLSHED_SPAWN_FIND_PRUNED_NAMES='.* node_modules'
mkdir -p "$TMUX_TMPDIR" "$HOME/GitHub/owner/today" "$HOME/src/GitHub/owner/moved" \
  "$HOME/src/GitHub/owner/by-role" "$HOME/first" "$HOME/second" "$HOME/live/sub" \
  "$HOME/équipe"

failures=0
# Run <command...>; check it exits 0 and its output holds <expected-text>.
check() {
  local description=$1 expected_text=$2 output code=0
  shift 2
  output=$("$@" 2>&1 </dev/null) || code=$?
  if [[ $code == 0 && $output == *"$expected_text"* ]]; then
    echo "ok   $description"
  else
    echo "FAIL $description (exit $code)"$'\n'"$output" | sed '2,$s/^/     /'
    failures=$((failures + 1))
  fi
}

# Write a Remote Control transcript for session <id>, in the projects entry Claude names
# after folder <entry>, whose records have the cwds given.
write_transcript() {
  local LC_ALL=C.UTF-8 # set before the expansion below: a - per character
  local id=$1 entry=${2//[^A-Za-z0-9]/-} cwd
  shift 2
  mkdir -p "$HOME/.claude/projects/$entry"
  {
    for cwd in "$@"; do printf '{"cwd":"%s"}\n' "$cwd"; done
    echo '{"type":"bridge-session"}'
  } >"$HOME/.claude/projects/$entry/$id.jsonl"
}

# Moved from ~/GitHub to ~/src/GitHub, entry renamed, resumed there: the old cwd first.
write_transcript 10000000-0000-4000-8000-000000000000 "$HOME/src/GitHub/owner/moved" \
  "$HOME/GitHub/owner/moved" "$HOME/src/GitHub/owner/moved"
# Started in ~/first, then cd'd to ~/second: Claude resumes it in ~/first.
write_transcript 20000000-0000-4000-8000-000000000000 "$HOME/first" "$HOME/first" "$HOME/second"
# Moved, entry renamed, not resumed: no cwd names the entry, the first is gone.
write_transcript 30000000-0000-4000-8000-000000000000 "$HOME/src/GitHub/owner/vanished" \
  "$HOME/GitHub/owner/vanished" "$HOME/GitHub/owner/vanished/sub"
# Deleted: its entry still names it. Not listed: restart could do nothing with it.
write_transcript 50000000-0000-4000-8000-000000000000 "$HOME/deleted" "$HOME/deleted"
# A folder name out of ASCII, Claude making each character one -; moved and resumed.
write_transcript 60000000-0000-4000-8000-000000000000 "$HOME/équipe" "$HOME/first" "$HOME/équipe"
# Runs now, started in ~/live, cd'd to ~/live/sub: not stopped.
write_transcript 40000000-0000-4000-8000-000000000000 "$HOME/live" "$HOME/live" "$HOME/live/sub"
# A stub claude whose "claude agents --json" lists one session, started in ~/live: a real
# session cannot run in the sandbox. Claude lists the folder a session started in, not
# where it cd'd to (checked with claude 2.1.347).
mkdir -p "$sandbox/bin"
printf '#!/bin/sh\necho %q\n' \
  "[{\"pid\": 4242, \"cwd\": \"$HOME/live\", \"sessionId\": \"40000000-0000-4000-8000-000000000000\", \"name\": \"live\"}]" \
  >"$sandbox/bin/claude"
chmod +x "$sandbox/bin/claude"
export PATH=$sandbox/bin:$PATH

list=$("$revive_script" list)
check "revive list, moved and resumed: the folder it moved to" \
  $'moved\t'"$HOME/src/GitHub/owner/moved"$'\t10000000-0000-4000-8000-000000000000' echo "$list"
check "revive list, cd'd elsewhere: the folder it started in" \
  $'first\t'"$HOME/first"$'\t20000000' echo "$list"
check "revive list, moved, not resumed: the first cwd, missing" \
  $'vanished\t'"$HOME/GitHub/owner/vanished"$'\t30000000-0000-4000-8000-000000000000\t' echo "$list"
check "revive list, moved, not resumed: state missing" $'\tmissing' grep -F vanished <(echo "$list")
check "revive list, deleted folder: not listed" "" \
  test "$(grep -cF "$HOME/deleted" <<<"$list" || true)" -eq 0
check "revive list, folder out of ASCII: the folder its entry names" \
  $'_quipe\t'"$HOME/équipe"$'\t60000000' echo "$list"
check "revive list, running and cd'd elsewhere: not listed" "" \
  test "$(grep -cF "$HOME/live" <<<"$list" || true)" -eq 0

check "spawn find, ~/<host>/<owner>/<repo>" $'find\t'"$HOME/GitHub/owner/today" \
  "$spawn_script" find today
check "spawn find, ~/src/<host>/<owner>/<repo>" $'find\t'"$HOME/src/GitHub/owner/by-role" \
  "$spawn_script" find by-role
code=0
output=$(TOOLSHED_SPAWN_FIND_MAX_DEPTH=2 "$spawn_script" find today 2>&1) || code=$?
check "spawn find, depth from the settings: nothing below it" \
  "exit 1: spawn: no folder named 'today' under $HOME (depth 2)" echo "exit $code: $output"

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
