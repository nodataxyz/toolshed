# The tmux session name for a Claude session started again. Sourced by resume and restart.
# shellcheck shell=bash

# Prints a tmux session name for a Claude session called <name>: without the characters spawn
# refuses, and numbered when another session has it.
free_session_name() {
  local base=${1//[^A-Za-z0-9_-]/_} name number=2
  base=${base/#-/_}
  name=$base
  while tmux has-session -t "=$name" 2>/dev/null; do
    name=$base-$number
    number=$((number + 1))
  done
  echo "$name"
}
