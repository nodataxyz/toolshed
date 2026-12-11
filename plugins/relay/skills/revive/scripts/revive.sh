#!/usr/bin/env bash
# Find Claude Remote Control sessions that stopped (a crash, a killed tmux session, an
# exit) and restart one with its conversation, through spawn.sh.
#
#   revive.sh list [days]                  One line per stopped session, newest first.
#   revive.sh restart <name> <dir> <id>    Resume conversation <id> in <dir> as <name>.
#
# list prints "<name><TAB><dir><TAB><id><TAB><last activity><TAB><state>", state gone,
# shell, busy or missing (SKILL.md says what each means); restart exits 1 on an error,
# EXIT_BUSY when something runs the conversation or the tmux session, else with
# spawn.sh's code.
# A stopped session is the newest transcript (~/.claude/projects/*/<id>.jsonl) of a
# folder that runs no claude, with a bridge-session record (Remote Control, interactive;
# the Remote Control server's own sessions have none).
# A transcript's folder is the one Claude resumes it in: the cwd that names its projects
# entry, not a later cwd (they follow cd), so a moved folder shows once its entry is
# renamed and its cwds rewritten, or once the session is resumed there.
set -Eeuo pipefail
# Name the command errexit stops on, so the script never exits without a message; once,
# in the main shell (a failing command substitution is reported by its caller's line).
# x=$(f) where f can die takes "|| exit", so die's message is not followed by this one.
trap '((BASH_SUBSHELL == 0)) && echo "revive: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

readonly PROJECTS_DIR=$HOME/.claude/projects
readonly DEFAULT_DAYS=3
readonly SHELLS_PATTERN='^(bash|zsh|sh|fish)$'
readonly EXIT_BUSY=4
spawn_script=$(dirname "$(realpath "$0")")/../../spawn/scripts/spawn.sh
readonly spawn_script

die() { echo "revive: $*" >&2; exit 1; }

# Prints the PIDs of running claude processes: the claude command, or a version binary.
claude_pids() {
  { pgrep -x claude; pgrep -f "^$HOME/\.local/share/claude/versions/"; } 2>/dev/null | sort -u
}

# Prints the working folder of each running claude process, one per line.
live_folders() {
  local pid
  for pid in $(claude_pids); do readlink "/proc/$pid/cwd" 2>/dev/null || true; done | sort -u
}

# Succeeds when every pane of tmux session <name> runs a shell.
is_idle() {
  local command
  while IFS= read -r command; do
    [[ $command =~ $SHELLS_PATTERN ]] || return 1
  done < <(tmux list-panes -s -t "=$1" -F '#{pane_current_command}')
}

# Prints the folder of transcript <file>: the last of its cwds that names its projects
# entry (as Claude does, each character but a letter or digit made a -) and exists.
# With none naming it (the entry renamed by a move, or named in a way this misses), the
# first cwd, which may be gone. Fails when it has no cwd, or when the cwds naming the
# entry are all gone: a deleted folder, not a moved one.
transcript_folder() {
  local LC_ALL=C.UTF-8 # set before the expansions below: a - per character
  local entry cwd first='' named='' existing=''
  entry=$(basename "$(dirname "$1")")
  while IFS= read -r cwd; do
    if [[ -z $first ]]; then first=$cwd; fi
    if [[ ${cwd//[^A-Za-z0-9]/-} == "$entry" ]]; then
      named=$cwd
      if [[ -d $cwd ]]; then existing=$cwd; fi
    fi
  done < <(grep -o '"cwd":"[^"]*"' "$1" | cut -d'"' -f4 | uniq)
  if [[ -n $existing ]]; then echo "$existing"
  elif [[ -n $first && -z $named ]]; then echo "$first"
  else return 1
  fi
}

command_list() {
  local days=${1:-$DEFAULT_DAYS} modified transcript folder id name state live sessions
  local -A seen session_in
  [[ $days =~ ^[1-9][0-9]*$ ]] || die "days must be a whole number, 1 or more"
  live=$(live_folders)
  # The tmux session started in each folder, the first if several; spawn prints the
  # sessions (none when no tmux server runs) or says why it cannot.
  sessions=$("$spawn_script" sessions) || exit
  while IFS=$'\t' read -r folder name; do
    if [[ -n $folder && ! -v session_in[$folder] ]]; then session_in[$folder]=$name; fi
  done <<<"$sessions"
  while IFS=$'\t' read -r modified transcript; do
    folder=$(transcript_folder "$transcript") || continue
    [[ ! -v seen[$folder] ]] || continue
    grep -qxF "$folder" <<<"$live" && continue
    grep -q '"type":"bridge-session"' "$transcript" || continue
    seen[$folder]=1   # newest first: older transcripts of the folder are skipped
    id=$(basename "$transcript" .jsonl)
    name=${session_in[$folder]:-}
    if [[ -z $name || ! -d $folder ]]; then
      name=$("$spawn_script" name "$folder") state=gone
      [[ -d $folder ]] || state=missing
    elif is_idle "$name"; then state=shell
    else state=busy
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$folder" "$id" "$modified" "$state"
  done < <(find "$PROJECTS_DIR" -mindepth 2 -maxdepth 2 -name '*.jsonl' -mtime "-$days" \
             -printf '%T@\t%TY-%Tm-%Td %TH:%TM\t%p\n' 2>/dev/null | sort -rn | cut -f2-)
}

command_restart() {
  local name=$1 folder=$2 id=$3 pid session_folder
  # Checked before a tmux session is closed below; spawn checks both again.
  [[ -d $folder ]] || die "no folder $folder"
  [[ $id =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || die "invalid session id: $id"
  if grep -qxF "$folder" <<<"$(live_folders)"; then
    echo "revive: claude runs in $folder: nothing done." >&2
    exit "$EXIT_BUSY"
  fi
  for pid in $(claude_pids); do
    if tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -qF "$id"; then
      echo "revive: claude runs conversation $id (pid $pid): nothing done." >&2
      exit "$EXIT_BUSY"
    fi
  done
  if tmux has-session -t "=$name" 2>/dev/null; then
    session_folder=$(tmux display-message -p -t "=$name:" '#{session_path}')
    if [[ $session_folder != "$folder" ]] || ! is_idle "$name"; then
      echo "revive: tmux session $name is busy or in $session_folder: nothing done." >&2
      exit "$EXIT_BUSY"
    fi
    tmux kill-session -t "=$name"
    echo "Closed tmux session $name (idle at a shell in $folder)."
  fi
  exec "$spawn_script" start "$folder" --name "$name" --resume "$id"
}

case "${1:-}" in
  list) shift; (($# <= 1)) || die "usage: revive.sh list [days]"; command_list "$@" ;;
  restart) shift; (($# == 3)) || die "usage: revive.sh restart <name> <dir> <id>"; command_restart "$@" ;;
  *) die "usage: revive.sh list [days] | revive.sh restart <name> <dir> <id>" ;;
esac
