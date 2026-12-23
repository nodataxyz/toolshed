#!/usr/bin/env bash
# resume lists the sessions wrapup closed and starts one in tmux, told to read its resume
# note; it takes off the list only the one started or dropped, and starts nothing in a
# folder where Claude runs. Runs against a private tmux socket folder and HOME, with a
# stub claude, so it never reaches the caller's sessions or Claude.
#
#   plugins/relay/tests/resume.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

resume_script=$(dirname "$(realpath "$0")")/../skills/resume/scripts/resume.sh
readonly resume_script

sandbox=$(mktemp -d)
readonly sandbox
remove_sandbox() {
  tmux kill-server 2>/dev/null || true
  rm -rf -- "$sandbox"
}
trap remove_sandbox EXIT

unset TMUX TMUX_PANE # set inside tmux, they would point at the caller's server
export TMUX_TMPDIR=$sandbox/tmux HOME=$sandbox/home XDG_CONFIG_HOME=$sandbox/home/.config
export SHELL=/bin/bash PATH=$sandbox/bin:$PATH
readonly closed_list=$HOME/.local/state/toolshed/closed-sessions.json
mkdir -p "$TMUX_TMPDIR" "$HOME/running" "${closed_list%/*}" "$sandbox/bin" "$sandbox"/{noted,plain,slow,gone-note,'back\slash'}
# A stub claude: records its last argument, then runs until killed; "agents --json" lists
# the stubs that run.
cat >"$sandbox/bin/claude" <<'STUB'
#!/bin/bash
if [[ $* == 'agents --json' ]]; then
  for file in "$HOME"/running/*; do
    if [[ -d /proc/${file##*/} ]]; then
      jq -n --argjson pid "${file##*/}" --arg cwd "$(<"$file")" '{pid: $pid, cwd: $cwd, sessionId: "id", name: "stub"}'
    fi
  done | jq -s .
  exit
fi
printf '%s\n' "$PWD" >"$HOME/running/$$"
printf '%s\n' "${!#}" >"$HOME/last-argument"
[[ $PWD == */slow ]] || echo 'remote-control is active'
exec sleep 300
STUB
chmod +x "$sandbox/bin/claude"

failures=0
# Run <command...>; check it exits <expected-code> and its output holds <expected-text>
# (is empty, when that is empty).
check() {
  local description=$1 expected_code=$2 expected_text=$3 output code=0
  shift 3
  output=$("$@" 2>&1 </dev/null) || code=$?
  if [[ $code == "$expected_code" && $output == *"$expected_text"* && (-n $expected_text || -z $output) ]]; then
    echo "ok   $description"
  else
    echo "FAIL $description (exit $code, expected $expected_code)"$'\n'"$output" | sed '2,$s/^/     /'
    failures=$((failures + 1))
  fi
}

if tmux list-sessions &>/dev/null; then
  echo "a tmux server already answers on $TMUX_TMPDIR: not a clean sandbox" >&2
  exit 1
fi

check "no list" 0 '' "$resume_script" list

readonly note="$sandbox/it's a note.md"
echo 'Next step: none.' >"$note"
jq -n --arg root "$sandbox" --arg note "$note" '[
  {folder: "\($root)/noted", name: "-my/work", note: $note, closed_at: "t1"},
  {folder: "\($root)/plain", name: "plain", note: "", closed_at: "t2"},
  {folder: "\($root)/gone-note", name: "gone", note: "/nowhere.md", closed_at: "t3"},
  {folder: "\($root)/back\\slash", name: "back", note: "", closed_at: "t0"},
  {folder: "\($root)/no-folder", name: "lost", note: "", closed_at: "t4"}]' >"$closed_list"

check "list: ready, with its note" 0 $'-my/work\t'"$sandbox/noted"$'\t'"$note"$'\tt1\tready' "$resume_script" list
check "list: ready, without a note" 0 $'plain\t'"$sandbox/plain"$'\t-\tt2\tready' "$resume_script" list
check "list: note deleted" 0 $'\tt3\tnote-gone' "$resume_script" list
check "list: a backslash in the folder" 0 $'back\t'"$sandbox/back\\slash"$'\t-\tt0\tready' "$resume_script" list
check "list: folder gone" 0 $'\tt4\tmissing' "$resume_script" list

check "start: not on the list" 1 "no closed session" "$resume_script" start other "$sandbox/noted" "$note"
check "start: folder gone" 1 "no folder" "$resume_script" start lost "$sandbox/no-folder" -
tmux new-session -d -s _my_work -c "$HOME" # the name is taken
check "start: in tmux, by its name, cleaned and numbered" 0 "Session '_my_work-2' started in $sandbox/noted" \
  "$resume_script" start '-my/work' "$sandbox/noted" "$note"
check "start: told to read its note" 0 "Read your resume note $note, then continue" cat "$HOME/last-argument"
check "start: without a note, no prompt" 0 "Session 'plain' started" "$resume_script" start plain "$sandbox/plain" -
check "start: without a note, only its name" 0 "-plain" cat "$HOME/last-argument"
check "the started ones left the list" 0 '["gone","back","lost"]' jq -c 'map(.name)' "$closed_list"

jq --arg folder "$sandbox/slow" '. + [{folder: $folder, name: "slow", note: "", closed_at: "t6"}]' \
  "$closed_list" >"$sandbox/list" && mv "$sandbox/list" "$closed_list"
check "start: Remote Control not shown in time" 3 "is left open" "$resume_script" start slow "$sandbox/slow" -
check "it stays on the list" 0 $'slow\t' "$resume_script" list
check "drop: it came up" 0 '' "$resume_script" drop slow "$sandbox/slow" -

jq --arg folder "$sandbox/plain" '. + [{folder: $folder, name: "again", note: "", closed_at: "t5"}]' \
  "$closed_list" >"$sandbox/list" && mv "$sandbox/list" "$closed_list"
check "list: Claude runs in the folder" 0 $'\tt5\trunning' "$resume_script" list
check "start: Claude runs in the folder" 1 "already runs" "$resume_script" start again "$sandbox/plain" -
check "drop" 0 '' "$resume_script" drop lost "$sandbox/no-folder" -
check "the others stay on the list" 0 '["gone","back","again"]' jq -c 'map(.name)' "$closed_list"

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
