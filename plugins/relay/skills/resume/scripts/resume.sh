#!/usr/bin/env bash
# Start again the sessions wrapup closed: fresh ones, through spawn.sh, each told to read
# its resume note.
#
#   resume.sh list                          One line per closed session, the last closed first.
#   resume.sh start <name> <folder> <note>  Start that one, and take it off the list.
#   resume.sh drop <name> <folder> <note>   Take it off the list without starting it.
#
# list prints "<name><TAB><folder><TAB><resume note><TAB><closed at><TAB><state>" (states:
# SKILL.md). start exits 1 on an error, else with spawn.sh's code. A session stays on the list until it is started or
# dropped, so those not picked are offered next time.
set -Eeuo pipefail
# Name the command errexit stops on, so the script never exits without a message; once,
# in the main shell (a failing command substitution is reported by its caller's line).
trap '((BASH_SUBSHELL == 0)) && echo "resume: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

script_dir=$(dirname "$(realpath "$0")")
# shellcheck source=SCRIPTDIR/../../../scripts/closed-sessions.sh
source "$script_dir/../../../scripts/closed-sessions.sh"
readonly spawn_script=$script_dir/../../spawn/scripts/spawn.sh

die() { echo "resume: $*" >&2; exit 1; }

# Prints "<name><TAB><folder><TAB><note, or - without one><TAB><closed at>" per closed
# session, the last closed first.
closed_sessions() {
  local sessions
  sessions=$(read_closed_sessions) || die "$CLOSED_SESSIONS_FILE is not a readable list"
  jq -r 'reverse | .[] | [.name, .folder, (if .note == "" then "-" else .note end), .closed_at] | join("\t")' <<<"$sessions"
}

# Prints the folder of each running Claude session, its links resolved, one per line.
running_folders() {
  "$spawn_script" claude-sessions | cut -f2 || die "cannot list the running sessions"
}

# Succeeds when <folder> is one of <running folders>.
is_among() {
  grep -qxF -- "$(realpath -m -- "$1")" <<<"$2"
}

command_list() {
  local sessions running name folder note closed_at state
  sessions=$(closed_sessions) || exit
  running=$(running_folders) || exit
  while IFS=$'\t' read -r name folder note closed_at; do
    [[ -n $name ]] || continue
    if [[ ! -d $folder ]]; then state=missing
    elif is_among "$folder" "$running"; then state=running
    elif [[ $note != - && ! -f $note ]]; then state="note-gone"
    else state=ready
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$folder" "$note" "$closed_at" "$state"
  done <<<"$sessions"
}

# Dies unless closed session <name> of <folder>, with <note> as list prints it, is listed.
require_closed_session() {
  local sessions
  sessions=$(closed_sessions) || exit
  # Read to its end before grep, which stops at the first match.
  sessions=$(cut -f1-3 <<<"$sessions")
  grep -qxF -- "$1"$'\t'"$2"$'\t'"$3" <<<"$sessions" ||
    die "no closed session '$1' in $2 with resume note $3 on the list"
}

# Prints a tmux session name for closed session <name>: without the characters spawn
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

command_start() {
  local name=$1 folder=$2 note=$3 prompt=() running session_name
  require_closed_session "$name" "$folder" "$note"
  [[ -d $folder ]] || die "no folder $folder"
  running=$(running_folders) || exit
  ! is_among "$folder" "$running" || die "a Claude session already runs in $folder: nothing started"
  if [[ -f $note ]]; then
    prompt=(--prompt "Read your resume note $note, then continue the work from its next step.")
  fi
  session_name=$(free_session_name "$name")
  "$spawn_script" start "$folder" --name "$session_name" "${prompt[@]}" || exit
  # spawn also returns 0 when Claude did not show in time: keep the entry then.
  running=$(running_folders) || exit
  is_among "$folder" "$running" || die "no Claude session runs in $folder yet: '$name' stays on the list; if it shows in tmux session $session_name, drop it from the list"
  command_drop "$name" "$folder" "$note"
}

command_drop() {
  require_closed_session "$@"
  remove_closed_session "$2" "$1" "${3#-}"
}

readonly usage="usage: resume.sh list | start <name> <folder> <note> | drop <name> <folder> <note>"
command -v jq >/dev/null || die "jq is not installed: it reads the list of closed sessions"
case "${1:-}" in
  list) (($# == 1)) || die "$usage"; command_list ;;
  start) shift; (($# == 3)) || die "$usage"; command_start "$@" ;;
  drop) shift; (($# == 3)) || die "$usage"; command_drop "$@" ;;
  *) die "$usage" ;;
esac
