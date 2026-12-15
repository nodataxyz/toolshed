#!/usr/bin/env bash
# spawn start, scratch and revive list work for a user with no tmux server running: no
# socket at all, then the stale socket a crashed server leaves; spawn names the Remote
# Control session <user>@<host>-<name>, whatever Remote Control's prefix variable. Runs against a private tmux socket folder and
# HOME, with a stub claude that shows Remote Control as active and records its arguments,
# so it never reaches the caller's tmux server, sessions or Claude.
#
#   plugins/relay/tests/no-tmux-server.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

skills=$(dirname "$(realpath "$0")")/../skills
readonly spawn_script=$skills/spawn/scripts/spawn.sh
readonly scratch_script=$skills/scratch/scripts/scratch.sh
readonly revive_script=$skills/revive/scripts/revive.sh
# Exit code spawn.sh gives when a tmux session is already open in the folder.
readonly EXIT_FOLDER_OPEN=4
# Prefix of the Remote Control names spawn gives, as Remote Control joins its own.
remote_control_prefix=$(id -un)@$(hostname -s)-
readonly remote_control_prefix
readonly resume_id=11111111-1111-4111-8111-111111111111

sandbox=$(mktemp -d)
readonly sandbox
remove_sandbox() {
  tmux kill-server 2>/dev/null || true
  rm -rf -- "$sandbox"
}
trap remove_sandbox EXIT

unset TMUX # set inside tmux, it would point tmux at the caller's server
export CLAUDE_REMOTE_CONTROL_SESSION_NAME_PREFIX=ignored # spawn must not read it
export TMUX_TMPDIR=$sandbox/tmux HOME=$sandbox/home XDG_CONFIG_HOME=$sandbox/home/.config
export SHELL=/bin/bash PATH=$sandbox/bin:$PATH
# The preferences this test relies on, whatever the user's settings file says (a
# malformed file still fails it: ~/.config/toolshed/config is read, as in real use).
export TOOLSHED_SCRATCH_ROOT=$HOME/scratch TOOLSHED_REVIVE_DEFAULT_DAYS=3
mkdir -p "$TMUX_TMPDIR" "$HOME" "$sandbox/bin" "$sandbox/project" "$sandbox/other"
cat >"$sandbox/bin/claude" <<'STUB'
#!/bin/sh
[ "$*" = 'agents --json' ] && { echo '[]'; exit; }
echo "$*" >>"$HOME/claude-arguments"
echo 'remote-control is active'
exec sleep 300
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

check "spawn start, no tmux server" 0 \
  "Session 'project' started in $sandbox/project, in the Claude app as '${remote_control_prefix}project'" \
  "$spawn_script" start "$sandbox/project" --trust
check "spawn start, session already open in the folder" "$EXIT_FOLDER_OPEN" \
  "already open in $sandbox/project" "$spawn_script" start "$sandbox/project"
check "spawn start --name --resume" 0 "Session 'second' started" \
  "$spawn_script" start "$sandbox/project" --name second --resume "$resume_id"
check "claude got the Remote Control name and --resume" 0 \
  "--remote-control ${remote_control_prefix}second --resume $resume_id" tail -n 1 "$HOME/claude-arguments"
tmux kill-server 2>/dev/null || true

check "scratch, no tmux server" 0 "Session 'topic' started" "$scratch_script" topic

# A crashed server leaves its socket behind: tmux then says "no server running".
server_pid=$(tmux display-message -p '#{pid}' 2>/dev/null) || {
  echo "$failures check(s) failed; no tmux server left to crash for the next ones" >&2
  exit 1
}
kill -KILL "$server_pid"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  tmux list-sessions &>/dev/null || break
  sleep 0.2
done
socket=$TMUX_TMPDIR/tmux-$(id -u)/default
[[ -S $socket ]] || {
  echo "$failures check(s) failed; no stale socket at $socket for the next ones" >&2
  exit 1
}

transcript_folder=$HOME/.claude/projects/other
mkdir -p "$transcript_folder"
printf '{"cwd":"%s"}\n{"type":"bridge-session"}\n' "$sandbox/other" \
  >"$transcript_folder/00000000-0000-4000-8000-000000000000.jsonl"
check "revive list, stale socket" 0 $'other\t'"$sandbox/other" "$revive_script" list
check "spawn start, stale socket" 0 "Session 'other' started" \
  "$spawn_script" start "$sandbox/other" --trust
# The stub claude execs sleep: the pane runs a command, not a shell or claude.
check "revive list, session open in the folder" 0 $'\tbusy' "$revive_script" list

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
