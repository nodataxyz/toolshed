#!/usr/bin/env bash
# Close the running Claude sessions once they have saved their work. SKILL.md drives it:
# it asks each session to wrap up, then closes the ones that answer ready.
#
#   wrapup.sh inventory                      Print, tab-separated, per Claude session:
#                                            "claude <pid> <session id> <name> <place>
#                                            <status> <folder>", place being this (the
#                                            caller), a tmux pane (%<n>), app, terminal or
#                                            unreachable; then per tmux session without
#                                            Claude: "tmux <name> <idle|running> <folder>".
#   wrapup.sh close <pid> <session-id> [<resume-note>]
#                                            Type /exit into that session's pane, once it is
#                                            idle, and add it to the list resume reads;
#                                            print "<closed|open><TAB><name><TAB><detail>".
#   wrapup.sh close-tmux                     Close each tmux session whose panes run only a
#                                            shell with nothing in it; print
#                                            "<closed|open><TAB><name><TAB><detail>".
#   wrapup.sh check <folder>...              Print "<folder><TAB><finding>" per uncommitted or
#                                            unpushed work, stash or extra worktree left.
#
# close never closes the caller. scripts/session-pane.sh says when keys may go to a pane.
set -Eeuo pipefail
# Name the command errexit stops on, so the script never exits without a message; once,
# in the main shell (a failing command substitution is reported by its caller's line).
trap '((BASH_SUBSHELL == 0)) && echo "wrapup: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

script_dir=$(dirname "$(realpath "$0")")
# shellcheck source=SCRIPTDIR/../../../scripts/session-pane.sh
source "$script_dir/../../../scripts/session-pane.sh"
# shellcheck source=SCRIPTDIR/../../../scripts/closed-sessions.sh
source "$script_dir/../../../scripts/closed-sessions.sh"
readonly spawn_script=$script_dir/../../spawn/scripts/spawn.sh
readonly EXIT_COMMAND=/exit
readonly SHELLS_PATTERN='^(bash|zsh|sh|fish)$'
# Seconds for a session that answered to end its turn, and for Claude to exit (its
# session-end hooks run first).
readonly IDLE_TIMEOUT_SECONDS=60
readonly EXIT_TIMEOUT_SECONDS=30

die() { echo "wrapup: $*" >&2; exit 1; }

# Prints "<pid><TAB><session id><TAB><name><TAB><folder>" per interactive Claude session;
# control characters become spaces and an empty field a -, so read keeps the fields apart.
claude_sessions() {
  local sessions
  sessions=$(claude agents --json) || die "claude agents --json failed"
  jq -r '.[] | select(.kind == "interactive") | [.pid, .sessionId, .name, .cwd]
    | map(. // "" | tostring | gsub("[[:cntrl:]]"; " ") | if . == "" then "-" else . end) | @tsv' <<<"$sessions"
}

# Succeeds when process <pid> is an interactive shell with nothing running in it.
is_idle_shell() {
  local pid=$1 command arguments argument
  command=$(cat "/proc/$pid/comm" 2>/dev/null) || return 1
  [[ $command =~ $SHELLS_PATTERN ]] || return 1
  # An argument other than an option is a script it runs, -c a command.
  mapfile -d '' -t arguments <"/proc/$pid/cmdline"
  for argument in "${arguments[@]:1}"; do
    [[ $argument == -* && $argument != -c ]] || return 1
  done
  ! pgrep -P "$pid" >/dev/null
}

# Prints "<name><TAB><idle|running><TAB><folder>" per tmux session in which none of the
# Claude processes <pid>... runs; idle when all its panes are idle shells.
tmux_without_claude() {
  local folder name pane_pid pid state sessions
  sessions=$("$spawn_script" sessions) || exit
  while IFS=$'\t' read -r folder name; do
    [[ -n $name ]] || continue
    state=idle
    while read -r pane_pid; do
      for pid in "$@"; do
        if is_descendant "$pid" "$pane_pid"; then continue 3; fi
      done
      is_idle_shell "$pane_pid" || state=running
    done < <(tmux list-panes -s -t "=$name" -F '#{pane_pid}')
    printf '%s\t%s\t%s\n' "$name" "$state" "$folder"
  done <<<"$sessions"
}

command_inventory() {
  local sessions pid session_id name folder place status pids=()
  sessions=$(claude_sessions) || exit
  while IFS=$'\t' read -r pid session_id name folder; do
    [[ -n $pid ]] || continue
    pids+=("$pid")
    if is_descendant $$ "$pid"; then place=this; else place=$(session_place "$pid" | cut -f1); fi
    status=$(status_among "$pid") || true
    printf 'claude\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pid" "$session_id" "$name" "$place" "${status:--}" "$folder"
  done <<<"$sessions"
  tmux_without_claude "${pids[@]}" | sed 's/^/tmux\t/'
}

command_close() {
  local pid=$1 session_id=$2 note=${3:-} line name folder place detail tmux_name reason deadline
  line=$(claude_sessions | awk -F '\t' -v pid="$pid" -v id="$session_id" '$1 == pid && $2 == id')
  [[ -n $line ]] || die "no running session $session_id with pid $pid"
  IFS=$'\t' read -r _ _ name folder <<<"$line"
  ! is_descendant $$ "$pid" || die "session $name runs this script: not closed"
  # Checked first: a session closed without its note would have nothing to resume from.
  [[ -z $note || ( $note == /* && -f $note ) ]] || die "no resume note at '$note' (an absolute path): $name not closed"
  read_closed_sessions >/dev/null || die "$CLOSED_SESSIONS_FILE is not a readable list: $name not closed"
  IFS=$'\t' read -r place detail < <(session_place "$pid")
  if [[ $place != %* ]]; then
    printf 'open\t%s\t%s\n' "$name" "${detail:-not in tmux: close it in the Claude app or its terminal}"
    return
  fi
  tmux_name=$(tmux display-message -p -t "$place" '#{session_name}')
  deadline=$((SECONDS + IDLE_TIMEOUT_SECONDS))
  until status_among "$pid" idle >/dev/null || ((SECONDS >= deadline)); do sleep "$POLL_SECONDS"; done
  reason=$(send_command "$place" "$pid" "$EXIT_COMMAND" idle) ||
    { printf 'open\t%s\t%s\n' "$name" "$reason"; return; }
  deadline=$((SECONDS + EXIT_TIMEOUT_SECONDS))
  while [[ -d /proc/$pid ]]; do
    if ((SECONDS >= deadline)); then
      printf 'open\t%s\t/exit sent, still running after %ss: a confirmation may be open, check pane %s\n' \
        "$name" "$EXIT_TIMEOUT_SECONDS" "$place"
      return
    fi
    sleep "$POLL_SECONDS"
  done
  add_closed_session "$folder" "$tmux_name" "$note" ||
    die "$name closed, but not added to $CLOSED_SESSIONS_FILE: folder $folder, resume note ${note:-none}"
  printf 'closed\t%s\t%s\n' "$name" "${note:-no resume note}"
}

command_close_tmux() {
  local sessions pids lines name state folder
  sessions=$(claude_sessions) || exit
  mapfile -t pids < <(cut -f1 <<<"$sessions")
  lines=$(tmux_without_claude "${pids[@]}") || exit
  while IFS=$'\t' read -r name state folder; do
    [[ -n $name ]] || continue
    if [[ $state == idle ]]; then
      tmux kill-session -t "=$name"
      printf 'closed\t%s\tidle shell in %s\n' "$name" "$folder"
    else
      printf 'open\t%s\tsomething runs in it, in %s\n' "$name" "$folder"
    fi
  done <<<"$lines"
}

# Prints "<folder><TAB><finding>" for each kind of work left in <folder>'s repository.
check_folder() {
  local folder=$1 count
  [[ -d $folder ]] || { printf '%s\tthe folder is gone\n' "$folder"; return; }
  git -C "$folder" rev-parse --is-inside-work-tree &>/dev/null || return 0
  count=$(git -C "$folder" status --porcelain | wc -l)
  ((count == 0)) || printf '%s\t%s uncommitted file(s)\n' "$folder" "$count"
  if [[ -z $(git -C "$folder" remote) ]]; then
    printf '%s\tno remote: nothing is pushed\n' "$folder"
  else
    # HEAD too: a detached one is on no branch.
    count=$(git -C "$folder" rev-list --count HEAD --branches --not --remotes 2>/dev/null || echo 0)
    ((count == 0)) || printf '%s\t%s commit(s) on no remote branch\n' "$folder" "$count"
  fi
  count=$(git -C "$folder" stash list | wc -l)
  ((count == 0)) || printf '%s\t%s stash(es)\n' "$folder" "$count"
  # The first worktree listed is the main one.
  git -C "$folder" worktree list --porcelain | sed -n 's/^worktree //p' | tail -n +2 |
    while IFS= read -r worktree; do printf '%s\tworktree %s\n' "$folder" "$worktree"; done
}

command_check() {
  local folder
  for folder in "$@"; do check_folder "$folder"; done
}

readonly usage="usage: wrapup.sh inventory | close <pid> <session-id> [<resume-note>] | close-tmux | check <folder>..."
command -v jq >/dev/null || die "jq is not installed: it reads Claude's sessions"
command -v tmux >/dev/null || die "tmux is not installed"
case "${1:-}" in
  inventory) (($# == 1)) || die "$usage"; command_inventory ;;
  close) shift; (($# == 2 || $# == 3)) || die "$usage"; command_close "$@" ;;
  close-tmux) (($# == 1)) || die "$usage"; command_close_tmux ;;
  check) shift; (($# > 0)) || die "$usage"; command_check "$@" ;;
  *) die "$usage" ;;
esac
