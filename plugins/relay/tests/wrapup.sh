#!/usr/bin/env bash
# wrapup closes the idle session it is given and keeps it for resume, unless it is
# finished; it leaves open one with unsent text, a notice, a dialog, or that is outside
# tmux; it closes the tmux sessions left at a shell and no other; it reports work left in
# a repository. Runs against a private tmux socket folder and HOME, with a stub claude, so
# it never reaches the caller's sessions or Claude.
#
#   plugins/relay/tests/wrapup.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

wrapup_script=$(dirname "$(realpath "$0")")/../skills/wrapup/scripts/wrapup.sh
readonly wrapup_script

sandbox=$(mktemp -d)
readonly sandbox
app_job=''
remove_sandbox() {
  tmux kill-server 2>/dev/null || true
  if [[ -n $app_job ]]; then kill "$app_job" 2>/dev/null || true; fi
  rm -rf -- "$sandbox"
}
trap remove_sandbox EXIT

unset TMUX TMUX_PANE # set inside tmux, they would point at the caller's server
export TMUX_TMPDIR=$sandbox/tmux HOME=$sandbox/home XDG_CONFIG_HOME=$sandbox/home/.config
export SHELL=/bin/bash PATH=$sandbox/bin:$PATH
readonly registry=$HOME/.claude/sessions closed_list=$HOME/.local/state/toolshed/closed-sessions.json
mkdir -p "$TMUX_TMPDIR" "$registry" "$sandbox/bin"

# A stub claude: "agents --json" lists the registry's sessions that run. Else it registers
# itself, shows Claude's input box as its first argument says (empty, draft, notice,
# dialog; finished is as empty; stays ignores /exit; app is outside tmux) and ends when /exit is entered.
cat >"$sandbox/bin/claude" <<'STUB'
#!/bin/bash
registry=$HOME/.claude/sessions
if [[ $* == 'agents --json' ]]; then
  for file in "$registry"/*.json; do
    if [[ -e $file && -d /proc/$(basename "$file" .json) ]]; then cat "$file"; fi
  done | jq -s .
  exit
fi
mode=$1 text='' rule=$(printf '─%.0s' {1..60})
[[ $mode == draft ]] && text='half-typed words'
draw() {
  printf '\033[2J\033[H● Done.\n\n'
  [[ $mode == notice ]] && printf '  Heads up · Something to know.\n  1: Learn more   2: Knew this already   0: Dismiss\n'
  if [[ $mode == dialog ]]; then printf ' ❯ 1. Yes\n   2. No\n'; return; fi
  printf '%s\n❯ %s\n%s\n  auto mode on\n' "$rule" "$text" "$rule"
}
[[ $mode == app ]] || stty -echo -icanon
draw
jq -n --argjson pid $$ --arg id "id-$mode" --arg name "claude-$mode" --arg cwd "$PWD" \
  --arg pane "${TMUX_PANE:+x:@0.$TMUX_PANE}" \
  '{pid: $pid, sessionId: $id, name: $name, cwd: $cwd, kind: "interactive", status: "idle", tmux: $pane, bridgeSessionId: "b"}
    | if .tmux == "" then del(.tmux) else . end' \
  >"$registry/$$.new" && mv "$registry/$$.new" "$registry/$$.json"
[[ $mode == app ]] && exec sleep 300
while IFS= read -rs -n 1 -d '' key; do
  if [[ $key != $'\n' && $key != $'\r' ]]; then text+=$key
  elif [[ $text == /exit && $mode != notice && $mode != stays ]]; then exit
  fi
  draw
done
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

# Print the pid of the stub in <mode>, once it is registered.
pid_of() {
  local file
  for _ in {1..50}; do
    file=$(grep -ls "\"id-$1\"" "$registry"/*.json) && { basename "$file" .json; return; }
    sleep 0.1
  done
  echo "stub $1 did not start" >&2
  return 1
}

if tmux list-sessions &>/dev/null; then
  echo "a tmux server already answers on $TMUX_TMPDIR: not a clean sandbox" >&2
  exit 1
fi

# Each stub runs under a shell, as spawn starts Claude.
for mode in empty draft notice dialog stays finished; do
  mkdir "$sandbox/$mode"
  tmux new-session -d -s "$mode" -c "$sandbox/$mode" -x 100 -y 30 bash --norc
  tmux send-keys -t "=$mode:" "claude $mode" Enter
done
tmux new-session -d -s idle -c "$sandbox" bash --norc
tmux new-session -d -s running -c "$sandbox" bash --norc
tmux send-keys -t =running: 'sleep 300' Enter
# A script waiting in a builtin has no child process, as an idle shell.
tmux new-session -d -s script -c "$sandbox" "exec bash -c 'read -r _; true'"
claude app >/dev/null 2>&1 &
app_job=$!
note=$sandbox/note.md
echo 'Next step: none.' >"$note"
empty=$(pid_of empty)
draft=$(pid_of draft)
notice=$(pid_of notice)
dialog=$(pid_of dialog)
stays=$(pid_of stays)
finished=$(pid_of finished)
app=$(pid_of app)

# The finished session's entries from earlier closes: without a note, and with other work's.
mkdir -p "${closed_list%/*}"
jq -n --arg folder "$sandbox/finished" \
  '[{$folder, name: "finished", note: "", closed_at: "x"}, {$folder, name: "finished", note: "/other.md", closed_at: "x"}]' \
  >"$closed_list"

# Waits the whole time /exit gets: run beside the other checks, read after them.
"$wrapup_script" close "$stays" id-stays >"$sandbox/stays-output" 2>&1 &
stays_job=$!

check "inventory: a session in tmux" 0 $'claude\t'"$empty"$'\tid-empty\tclaude-empty\t%0\tidle\t'"$sandbox/empty" \
  "$wrapup_script" inventory
check "inventory: a session outside tmux" 0 $'\tclaude-app\tapp\tidle\t' "$wrapup_script" inventory
check "inventory: a tmux session at a shell" 0 $'tmux\tidle\tidle\t' "$wrapup_script" inventory
check "inventory: a tmux session running a command" 0 $'tmux\trunning\trunning\t' "$wrapup_script" inventory

check "close: resume note missing" 1 "no resume note at" "$wrapup_script" close "$empty" id-empty /nowhere.md
check "close: pid of another session" 1 "no running session" "$wrapup_script" close "$draft" id-empty
check "close: idle session" 0 $'closed\tclaude-empty\t'"$note" "$wrapup_script" close "$empty" id-empty "$note"
check "close: finished session" 0 $'closed\tclaude-finished\tfinished' "$wrapup_script" close "$finished" id-finished --finished
check "close: unsent text" 0 $'open\tclaude-draft\tunsent text' "$wrapup_script" close "$draft" id-draft
check "close: a notice holds the keys" 0 $'open\tclaude-notice\ta notice' "$wrapup_script" close "$notice" id-notice
check "close: dialog open" 0 $'open\tclaude-dialog\tno empty input box' "$wrapup_script" close "$dialog" id-dialog
check "close: outside tmux" 0 $'open\tclaude-app\tnot in tmux' "$wrapup_script" close "$app" id-app
check "the closed session is kept for resume, with its note; the finished one is not, its other work is" 0 \
  "[[\"$sandbox/finished\",\"finished\",\"/other.md\"],[\"$sandbox/empty\",\"empty\",\"$note\"]]" \
  jq -c 'map(select(.name != "stays") | [.folder, .name, .note])' "$closed_list"

check "close-tmux: running ones reported" 0 $'open\trunning\t' "$wrapup_script" close-tmux
check "close-tmux: closed the shells, kept Claude, commands and scripts" 0 \
  $'dialog\ndraft\nnotice\nrunning\nscript\nstays' tmux list-sessions -F '#{session_name}'

# Make an empty commit <message> in repository <folder>.
commit() {
  git -C "$1" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m "$2"
}
git init -q "$sandbox/origin"
commit "$sandbox/origin" first
git clone -q "$sandbox/origin" "$sandbox/repository"
check "check: nothing left" 0 '' "$wrapup_script" check "$sandbox/repository" "$sandbox/empty"
commit "$sandbox/repository" second
touch "$sandbox/repository/new"
git -C "$sandbox/repository" worktree add -q "$sandbox/extra" 2>/dev/null
check "check: uncommitted file" 0 "1 uncommitted file(s)" "$wrapup_script" check "$sandbox/repository"
check "check: commit on no remote" 0 "1 commit(s) on no remote branch" "$wrapup_script" check "$sandbox/repository"
check "check: worktree" 0 "worktree $sandbox/extra" "$wrapup_script" check "$sandbox/repository"

wait "$stays_job" || true
check "close: /exit without effect" 0 $'open\tclaude-stays\t/exit sent' cat "$sandbox/stays-output"
check "close: one still ending is kept for resume too" 0 '["empty","finished","stays"]' jq -c 'map(.name) | sort' "$closed_list"

git init -q --bare "$sandbox/bare.git"
mkdir "$sandbox/broken"
git init -q "$sandbox/broken"
echo 'not a config' >"$sandbox/broken/.git/config"
check "check: goes on after a bare and a broken repository" 0 "1 uncommitted file(s)" \
  "$wrapup_script" check "$sandbox/bare.git" "$sandbox/broken" "$sandbox/repository"
check "check: a repository git cannot read is reported" 0 "not checked" "$wrapup_script" check "$sandbox/broken"
git -C "$sandbox/repository" checkout -q --orphan unborn
check "check: commit on no remote, HEAD without a commit" 0 "1 commit(s) on no remote branch" \
  "$wrapup_script" check "$sandbox/repository"

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
