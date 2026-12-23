#!/usr/bin/env bash
# spawn start stops at the trust prompt, for a folder or a repository, and exits non-zero,
# the session left open, when Remote Control does not show in time; revive closes a tmux
# session only when its shell is idle; spawn and revive see a Claude session open in a
# folder outside tmux (a Claude app session), and spawn worktree makes room for a second
# session there. Runs against a private tmux socket folder and HOME, with a stub claude,
# so it never reaches the caller's sessions or Claude.
#
#   plugins/relay/tests/trust-and-open-folders.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

skills=$(dirname "$(realpath "$0")")/../skills
readonly spawn_script=$skills/spawn/scripts/spawn.sh
readonly revive_script=$skills/revive/scripts/revive.sh
# Exit codes spawn.sh and revive.sh give.
readonly EXIT_NOT_ACTIVE=3 EXIT_FOLDER_OPEN=4 EXIT_BUSY=4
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
mkdir -p "$TMUX_TMPDIR" "$HOME" "$sandbox/bin" "$sandbox/untrusted" \
  "$sandbox/untrusted-repository" "$sandbox/slow" "$sandbox/app"
echo folder >"$sandbox/untrusted/.untrusted"
echo repository >"$sandbox/untrusted-repository/.untrusted"
touch "$sandbox/slow/.slow"
git init -q "$sandbox/app"
git -C "$sandbox/app" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m init
# A stub claude: "claude agents --json" prints $HOME/claude-agents.json. In a folder
# holding .untrusted it shows the trust prompt as Claude does, for the word in that file;
# holding .slow, a blank screen. Else it shows Remote Control as active and waits.
cat >"$sandbox/bin/claude" <<'STUB'
#!/bin/bash
if [[ $* == 'agents --json' ]]; then
  cat "$HOME/claude-agents.json" 2>/dev/null || echo '[]'
  exit
fi
if [[ -e .untrusted ]]; then
  printf ' Trust this %s?\n ❯ No, exit\n   Yes, I trust this %s\n' "$(<.untrusted)" "$(<.untrusted)"
elif [[ -e .slow ]]; then
  clear
else
  echo 'remote-control is active'
fi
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

check "spawn start, untrusted folder" 1 "does not trust $sandbox/untrusted:" \
  "$spawn_script" start "$sandbox/untrusted"
check "spawn start, untrusted repository" 1 "does not trust $sandbox/untrusted-repository:" \
  "$spawn_script" start "$sandbox/untrusted-repository"
check "the untrusted sessions are stopped" 1 "" tmux list-sessions
check "spawn start --trust: no such option" 1 "unknown start option" \
  "$spawn_script" start "$sandbox/untrusted" --trust
check "spawn start, Remote Control not shown in time" "$EXIT_NOT_ACTIVE" "Attach: tmux attach -t slow" \
  "$spawn_script" start "$sandbox/slow"
check "its session is left open" 0 "" tmux has-session -t =slow

# Shells whose command name alone says idle: a script waiting in a builtin, a shell with a
# background job, then a really idle one.
mkdir "$sandbox/script" "$sandbox/job" "$sandbox/idle"
tmux new-session -d -s script -c "$sandbox/script" "exec bash -c 'read -r _; true'"
tmux new-session -d -s job -c "$sandbox/job" bash --norc
tmux send-keys -t =job: 'sleep 300 &' Enter
tmux new-session -d -s idle -c "$sandbox/idle" bash --norc
for _ in {1..50}; do
  if pgrep -P "$(tmux display-message -p -t =job: '#{pane_pid}')" >/dev/null; then break; fi
  sleep 0.1
done
for name in script job; do
  check "revive restart, $name in the tmux session" "$EXIT_BUSY" "tmux session $name is busy" \
    "$revive_script" restart "$name" "$sandbox/$name" "$resume_id"
  check "the $name session is left open" 0 "" tmux has-session -t "=$name"
done
check "revive restart, idle shell" 0 "Closed tmux session idle" \
  "$revive_script" restart idle "$sandbox/idle" "$resume_id"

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
