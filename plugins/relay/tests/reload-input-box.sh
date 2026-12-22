#!/usr/bin/env bash
# reload reads Claude's input box from a pane: empty with a dim placeholder or a dim
# prompt mark (busy), unsent text, none under a dialog or a notice. Each screen in reload-screens/,
# captured from real Claude Code (v2.1) panes (notice.txt retyped from one) with their escape sequences, is shown in a
# pane of a private tmux server, so the test never reaches the caller's tmux sessions.
#
#   plugins/relay/tests/reload-input-box.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

tests=$(dirname "$(realpath "$0")")
readonly screens=$tests/reload-screens
readonly reload_script=$tests/../skills/reload/scripts/reload.sh

sandbox=$(mktemp -d)
readonly sandbox
remove_sandbox() {
  tmux kill-server 2>/dev/null || true
  rm -rf -- "$sandbox"
}
trap remove_sandbox EXIT

unset TMUX # set inside tmux, it would point tmux at the caller's server
export TMUX_TMPDIR=$sandbox

failures=0
# Show screen <file> in a new pane; check reload.sh input exits <expected-code> and
# prints <expected-text>.
check() {
  local description=$1 file=$2 expected_code=$3 expected_text=$4 pane output code=0
  pane=$(tmux new-session -d -P -F '#{pane_id}' -x 100 -y 30 \
    "cat $(printf '%q' "$screens/$file"); exec sleep 60")
  for _ in {1..30}; do # until cat has drawn the screen
    [[ -n $(tmux capture-pane -p -t "$pane" | tr -d '[:space:]') ]] && break
    sleep 0.1
  done
  output=$("$reload_script" input "$pane" 2>&1) || code=$?
  if [[ $code == "$expected_code" && $output == "$expected_text" ]]; then
    echo "ok   $description"
  else
    echo "FAIL $description (exit $code, expected $expected_code): '$output'"
    failures=$((failures + 1))
  fi
}

check "idle, empty input" idle-empty.txt 0 ''
check "dim placeholder is no text" placeholder.txt 0 ''
check "busy: dim prompt mark" busy-empty.txt 0 ''
check "unsent text" unsent-text.txt 0 'half-typed words'
check "dialog open: no input box" dialog.txt 1 ''
check "notice above the box holds its keys" notice.txt 1 ''

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
