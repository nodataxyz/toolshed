#!/usr/bin/env bash
# spawn start answers the trust prompt with --trust even when Claude drops the keys sent
# while the prompt starts, or redraws it with "No, exit" selected after a key; spawn and
# revive see a Claude session open in a folder outside tmux (a Claude app session), and
# spawn worktree makes room for a second session there. Runs against a private tmux
# socket folder and HOME, with a stub claude, so it never reaches the caller's sessions
# or Claude.
#
#   plugins/relay/tests/trust-and-open-folders.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

skills=$(dirname "$(realpath "$0")")/../skills
readonly spawn_script=$skills/spawn/scripts/spawn.sh
readonly revive_script=$skills/revive/scripts/revive.sh
# Exit codes spawn.sh and revive.sh give.
readonly EXIT_UNTRUSTED=3 EXIT_FOLDER_OPEN=4 EXIT_BUSY=4
readonly resume_id=22222222-2222-4222-8222-222222222222

sandbox=$(mktemp -d)
readonly sandbox
remove_sandbox() {
  tmux kill-server 2>/dev/null || true
  rm -rf -- "$sandbox"
}
trap remove_sandbox EXIT

unset TMUX # set inside tmux, it would point tmux at the caller's server
export TMUX_TMPDIR=$sandbox/tmux HOME=$sandbox/home XDG_CONFIG_HOME=$sandbox/home/.config
export SHELL=/bin/bash PATH=$sandbox/bin:$PATH
mkdir -p "$TMUX_TMPDIR" "$HOME" "$sandbox/bin" "$sandbox/untrusted" "$sandbox/app"
touch "$sandbox/untrusted/.untrusted"
git init -q "$sandbox/app"
git -C "$sandbox/app" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m init
# A stub claude: "claude agents --json" prints $HOME/claude-agents.json. In a folder
# holding .untrusted it shows the trust prompt as Claude does ("No, exit" selected),
# drops the keys sent in its first 1.5 s, and redraws the prompt with "No" selected on
# the first Enter. The second Enter on "Yes" is taken, but the prompt stays 1.5 s on
# screen. Enter on "No", or any key once the prompt is taken (it would answer Claude's
# next dialog), exits. Then it shows Remote Control as active and waits.
cat >"$sandbox/bin/claude" <<'STUB'
#!/bin/bash
if [[ $* == 'agents --json' ]]; then
  cat "$HOME/claude-agents.json" 2>/dev/null || echo '[]'
  exit
fi
echo "$*" >>"$HOME/claude-arguments"
if [[ -e .untrusted ]]; then
  selected=No redraws=0
  draw() {
    local no='  ' yes='  '
    if [[ $selected == No ]]; then no='❯ '; else yes='❯ '; fi
    printf '\033[2J\033[H Accessing workspace:\n %sNo, exit\n %sYes, I trust this folder\n' "$no" "$yes"
  }
  stty -echo -icanon
  draw
  sleep 1.5
  while IFS= read -rs -t 0.05 -n 1 -d '' _; do :; done
  while IFS= read -rs -n 1 -d '' key; do
    if [[ $key == $'\e' ]]; then
      IFS= read -rs -n 2 -d '' key
      if [[ $key == '[B' ]]; then
        if [[ $selected == No ]]; then selected=Yes; else selected=No; fi
        draw
      fi
    elif [[ $key == $'\n' || $key == $'\r' ]]; then
      [[ $selected == Yes ]] || { echo 'answered No, exit'; exit 1; }
      ((redraws++ == 0)) || break
      selected=No
      draw
    fi
  done
  sleep 1.5
  printf '\033[2J\033[H'
  if IFS= read -rs -t 2 -n 1 -d '' _; then echo 'a key answered the next dialog'; exit 1; fi
fi
echo 'remote-control is active'
sleep 300
STUB
chmod +x "$sandbox/bin/claude"

failures=0
# Run <command...>; check it exits <expected-code> and its output holds <expected-text>.
check() {
  local description=$1 expected_code=$2 expected_text=$3 output code=0
  shift 3
  output=$("$@" 2>&1 </dev/null) || code=$?
  if [[ $code == "$expected_code" && $output == *"$expected_text"* ]]; then
    echo "ok   $description"
  else
    echo "FAIL $description (exit $code, expected $expected_code)"$'\n'"$output" |
      sed '2,$s/^/     /'
    failures=$((failures + 1))
  fi
}

if tmux list-sessions &>/dev/null; then
  echo "a tmux server already answers on $TMUX_TMPDIR: not a clean sandbox" >&2
  exit 1
fi

check "spawn start, untrusted folder, no --trust" "$EXIT_UNTRUSTED" \
  "never been trusted in $sandbox/untrusted" "$spawn_script" start "$sandbox/untrusted"
check "spawn start --trust, keys dropped then prompt redrawn" 0 \
  "Session 'untrusted' started" "$spawn_script" start "$sandbox/untrusted" --trust

# A Claude session outside tmux, as the Claude app runs one.
printf '[{"pid": 4242, "cwd": "%s", "kind": "interactive", "sessionId": "%s", "name": "app"}]' \
  "$sandbox/app" "$resume_id" >"$HOME/claude-agents.json"
check "spawn claude-sessions lists the app session" 0 \
  $'4242\t'"$sandbox/app"$'\t'"$resume_id"$'\tapp' "$spawn_script" claude-sessions
check "spawn start, app session open in the folder" "$EXIT_FOLDER_OPEN" \
  "Claude session 'app', pid 4242" "$spawn_script" start "$sandbox/app"
check "revive restart, app session open in the folder" "$EXIT_BUSY" \
  "claude runs in $sandbox/app" "$revive_script" restart app "$sandbox/app" "$resume_id"
check "revive restart, conversation running elsewhere" "$EXIT_BUSY" \
  "claude runs conversation $resume_id" "$revive_script" restart app "$sandbox/untrusted" "$resume_id"

readonly worktree=$sandbox/app/.claude/worktrees/second
check "spawn worktree, not a git repository" 1 "not in a git repository" \
  "$spawn_script" worktree "$sandbox/untrusted" second
check "spawn worktree adds it" 0 "$worktree" "$spawn_script" worktree "$sandbox/app" second
check "the worktree is on branch worktree-second" 0 "worktree-second" \
  git -C "$worktree" branch --show-current
check "spawn start in the worktree" 0 "Session 'app-second' started in $worktree" \
  "$spawn_script" start "$worktree" --name app-second
check "spawn worktree, session open in it" "$EXIT_FOLDER_OPEN" "already open in $worktree" \
  "$spawn_script" worktree "$sandbox/app" second
tmux kill-session -t =app-second
check "spawn worktree, one left by an earlier call" 0 "exists: used as is" \
  "$spawn_script" worktree "$sandbox/app" second
git -C "$sandbox/app" worktree remove "$worktree"
check "spawn worktree, branch left by a removed worktree" 0 "on existing branch worktree-second" \
  "$spawn_script" worktree "$sandbox/app" second
mkdir -p "$sandbox/app/.claude/worktrees/plain"
check "spawn worktree, a plain folder in its place" 1 "is not a worktree" \
  "$spawn_script" worktree "$sandbox/app" plain

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
