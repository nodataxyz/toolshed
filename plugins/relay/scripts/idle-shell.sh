# Whether a tmux pane's shell is idle, so its session can be closed. Sourced by wrapup
# and revive.
# shellcheck shell=bash

readonly SHELLS_PATTERN='^(bash|zsh|sh|fish)$'

# Succeeds when process <pid> is an interactive shell with nothing running in it.
is_idle_shell() {
  local pid=$1 command arguments argument code=0
  command=$(cat "/proc/$pid/comm" 2>/dev/null) || return 1
  [[ $command =~ $SHELLS_PATTERN ]] || return 1
  # An argument other than an option is a script it runs, -c a command.
  mapfile -d '' -t arguments <"/proc/$pid/cmdline"
  for argument in "${arguments[@]:1}"; do
    [[ $argument == -* && $argument != -c ]] || return 1
  done
  pgrep -P "$pid" >/dev/null || code=$?
  ((code == 1)) # no child; any other failure tells nothing
}
