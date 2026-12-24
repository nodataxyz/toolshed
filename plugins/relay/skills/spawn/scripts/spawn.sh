#!/bin/bash
set -Eeuo pipefail

# Open a detached tmux session in a folder and start Claude with Remote Control.
# The session is named after the folder's basename, or --name; in the Claude app, the
# Remote Control session is <user>@<host>-<that name>.
#
#   spawn.sh lookup <word-or-path>  Resolve a folder: a path as given, else z, else find.
#   spawn.sh find <word>            Find folders named exactly <word> under $HOME.
#   spawn.sh name <dir>             Print the tmux session name start gives <dir>.
#   spawn.sh free-name <name>       Print a tmux session name no session has for a Claude
#                                   session called <name>, for start's --name.
#   spawn.sh trusted <dir>          Exit 0 when start would meet no trust prompt in <dir>.
#   spawn.sh sessions               Print "<start folder><TAB><name>" per tmux session.
#   spawn.sh claude-sessions        Print "<pid><TAB><folder><TAB><session id><TAB><name>"
#                                   per running Claude session (claude agents).
#   spawn.sh worktree <dir> <name>  Add a git worktree for a second session; print it.
#   spawn.sh start <dir> [--name <name>] [--resume <session-id>] [--prompt <text>]
#                                   Create the session, start Claude (resuming that
#                                   conversation, sending it that first prompt, if
#                                   given), print the pane.
#
# lookup/find print one "<source><TAB><dir>" line per candidate, source being
# path, z or find. The caller approves z and find results before start.
#
# start warns and starts nothing when a tmux session or a Claude session (the Claude
# app's too) is already open in <dir> (EXIT_FOLDER_OPEN; --name skips this check; no
# tmux server running means no tmux session is) or the name is taken (EXIT_NAME_TAKEN);
# worktree, when one is open in the worktree. On Claude's trust prompt, start stops the new
# session and fails. When Remote Control does not show as active in time, it leaves the
# session open and exits EXIT_NOT_ACTIVE.

# Name the command errexit stops on, so the script never exits without a message; once,
# in the main shell (a failing command substitution is reported by its caller's line).
# x="$(f)" where f can die takes "|| exit", so die's message is not followed by this one.
trap '((BASH_SUBSHELL == 0)) && echo "spawn: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

# shellcheck source=SCRIPTDIR/../../../scripts/config.sh
source "$(dirname "$(realpath "$0")")/../../../scripts/config.sh"
# Seconds to wait for each expected screen before giving up and printing the pane.
SCREEN_TIMEOUT_SECONDS=20
# Seconds between two reads of the pane while waiting for a screen.
SCREEN_POLL_SECONDS=0.5
# Seconds for a session shown as active to have its URL in Claude's registry.
URL_TIMEOUT_SECONDS=3
# Characters allowed in a session name: tmux forbids . and :, and a leading -
# would make claude read the name as an option.
SESSION_NAME_CHARS='A-Za-z0-9_-'
# Screen text Claude Code (v2.1) shows once Remote Control runs, and on the trust prompt
# (it goes on with "folder" or "repository").
REMOTE_CONTROL_ACTIVE_TEXT='remote-control is active'
TRUST_PROMPT_TEXT='Yes, I trust this '
# Where Claude records the folders the user trusted.
CLAUDE_STATE_FILE="$HOME/.claude.json"
EXIT_NOT_ACTIVE=3
EXIT_FOLDER_OPEN=4
EXIT_NAME_TAKEN=5

die() {
  echo "spawn: $*" >&2
  exit 1
}

# Print the folder z ranks best for <word>; non-zero if z is missing or has no match.
lookup_with_z() {
  local word="$1"
  local z_script="${_Z_SCRIPT:-$HOME/.z.sh}"
  if [[ ! -r "$z_script" ]]; then
    echo "spawn: z not installed ($z_script); using find" >&2
    return 1
  fi
  # z.sh is not written for set -u; it also must not install its prompt hook.
  (
    set +u
    _Z_NO_PROMPT_COMMAND=1
    # shellcheck source=/dev/null
    . "$z_script"
    _z -e "$word"
  )
}

# Print every folder under $HOME named exactly <word>, sorted, within the find settings.
find_in_home() {
  local word="$1"
  local prune=() name pruned_names
  read -ra pruned_names <<<"${SETTINGS[SPAWN_FIND_PRUNED_NAMES]}"
  for name in "${pruned_names[@]}"; do
    prune+=(-o -name "$name")
  done
  find "$HOME" -mindepth 1 -maxdepth "${SETTINGS[SPAWN_FIND_MAX_DEPTH]}" \
    \( "${prune[@]:1}" \) -prune -o -type d -name "$word" -print 2>/dev/null | sort
}

# Reject words find or z would read as patterns.
require_plain_word() {
  [[ "$1" =~ ^[A-Za-z0-9._-]+$ ]] || die "not a folder name: '$1' (letters, digits, . _ - only)"
}

# Print the canonical path of existing directory <path>; die otherwise.
resolve_dir() {
  local dir
  dir="$(realpath -e -- "$1" 2>/dev/null)" || die "no such path: $1"
  [[ -d "$dir" ]] || die "not a directory: $dir"
  echo "$dir"
}

command_find() {
  local word="$1" matches
  require_plain_word "$word"
  # Only find reads settings: the other commands run often, from revive and scratch.
  load_settings SPAWN_FIND_MAX_DEPTH SPAWN_FIND_PRUNED_NAMES
  mapfile -t matches < <(find_in_home "$word")
  ((${#matches[@]} > 0)) ||
    die "no folder named '$word' under $HOME (depth ${SETTINGS[SPAWN_FIND_MAX_DEPTH]})"
  printf 'find\t%s\n' "${matches[@]}"
}

command_lookup() {
  local query="$1" dir
  # Anything with a slash, or ~ / ., is a path: use it as given.
  if [[ "$query" == */* || "$query" == "~" || "$query" == "." ]]; then
    # Only ~ and ~/... are expanded; ~user stays literal and fails as a path.
    if [[ "$query" == \~ || "$query" == \~/* ]]; then
      query="$HOME${query#\~}"
    fi
    dir="$(resolve_dir "$query")" || exit
    printf 'path\t%s\n' "$dir"
    return
  fi
  require_plain_word "$query"
  if dir="$(lookup_with_z "$query")" && [[ -n "$dir" ]]; then
    printf 'z\t%s\n' "$dir"
    return
  fi
  command_find "$query"
}

pane_text() {
  tmux capture-pane -p -t "=$1:"
}

# Wait until the pane of session <name> shows one of the given texts; print the
# matching text, or nothing on timeout.
wait_for_screen() {
  local name="$1" deadline=$((SECONDS + SCREEN_TIMEOUT_SECONDS)) pane text
  shift
  while ((SECONDS < deadline)); do
    pane="$(pane_text "$name")"
    for text in "$@"; do
      if [[ "$pane" == *"$text"* ]]; then
        echo "$text"
        return
      fi
    done
    sleep "$SCREEN_POLL_SECONDS"
  done
}

# Print a warning and exit with <code>.
warn_and_exit() {
  local code="$1"
  shift
  echo "spawn: WARNING: $*" >&2
  exit "$code"
}

# Run tmux listing command <args>: print its output, nothing when no tmux server runs
# (no socket, or a stale one), and die with tmux's message on any other failure: an
# empty list read as "no session" would skip the folder check, or revive's states.
tmux_list() {
  local error
  { error="$(tmux "$@" 2>&1 >&3 3>&-)"; } 3>&1 && return
  [[ "$error" == "no server running on "* ||
    "$error" == "error connecting to "*" (No such file or directory)" ]] && return
  die "tmux $1 failed: $error"
}

# Print one line per tmux pane whose session started in <dir> or which is now in it.
list_panes_in_folder() {
  local dir="$1" target session_path pane_path command
  tmux_list list-panes -a -F \
    $'#{session_name}:#{window_index}.#{pane_index}\t#{session_path}\t#{pane_current_path}\t#{pane_current_command}' |
    while IFS=$'\t' read -r target session_path pane_path command; do
      if [[ "$session_path" == "$dir" || "$pane_path" == "$dir" ]]; then
        echo "  $target in $pane_path (session started in $session_path), running $command"
      fi
    done
}

# Print "<pid><TAB><folder><TAB><session id><TAB><name>" per running Claude session, the
# Claude app's included, as Claude lists them (not Remote Control servers); the folder
# is the one it started in, its links resolved.
list_claude_sessions() {
  local sessions pid folder id session_name
  command -v jq >/dev/null || die "jq is not installed: it reads 'claude agents --json'"
  sessions="$(claude agents --json)" || die "claude agents --json failed"
  jq -r '.[] | [.pid, .cwd, .sessionId, .name] | @tsv' <<<"$sessions" |
    while IFS=$'\t' read -r pid folder id session_name; do
      printf '%s\t%s\t%s\t%s\n' "$pid" "$(realpath -m -- "$folder")" "$id" "$session_name"
    done
}

# Exit with EXIT_FOLDER_OPEN, listing them, if tmux or Claude sessions are open in <dir>.
exit_if_folder_open() {
  local dir="$1" panes sessions pid folder id session_name
  panes="$(list_panes_in_folder "$dir")" || exit
  sessions="$(list_claude_sessions)" || exit
  while IFS=$'\t' read -r pid folder id session_name; do
    [[ "$folder" == "$dir" ]] && panes+=$'\n'"  Claude session '$session_name', pid $pid, id $id"
  done <<<"$sessions"
  if [[ -n "${panes#$'\n'}" ]]; then
    warn_and_exit "$EXIT_FOLDER_OPEN" "a session is already open in $dir:"$'\n'"${panes#$'\n'}"$'\n'"Nothing started. Use it, or start a second session in a new worktree (spawn.sh worktree)."
  fi
}

# Add worktree <name> for a second session in <dir>'s repository where Claude puts its
# own: .claude/worktrees/<name> of the main worktree, on branch worktree-<name> (new,
# from <dir>'s HEAD, unless it exists). Not Claude's --worktree: it refuses a folder
# trusted only through a parent folder, as the Claude app's sessions are. A worktree an
# earlier call left (its start stopped at the trust prompt) is used as is, unless a
# session is open in it. Prints the worktree's folder.
command_worktree() {
  local dir worktrees main_dir worktree_dir name="$2" branch="worktree-$2"
  dir="$(resolve_dir "$1")" || exit
  require_session_name "worktree name" "$name"
  worktrees="$(git -C "$dir" worktree list --porcelain 2>/dev/null)" ||
    die "$dir is not in a git repository"
  main_dir="$(sed -n '1s/^worktree //p' <<<"$worktrees")"
  worktree_dir="$main_dir/.claude/worktrees/$name"
  if grep -qxF "worktree $worktree_dir" <<<"$worktrees"; then
    exit_if_folder_open "$worktree_dir"
    echo "Worktree $worktree_dir exists: used as is." >&2
  elif [[ -e "$worktree_dir" ]]; then
    die "$worktree_dir exists and is not a worktree of $main_dir"
  elif git -C "$dir" show-ref --verify --quiet "refs/heads/$branch"; then
    git -C "$dir" worktree add --quiet "$worktree_dir" "$branch" >&2 ||
      die "could not add worktree $worktree_dir on branch $branch (above)"
    echo "Worktree $worktree_dir added, on existing branch $branch." >&2
  else
    git -C "$dir" worktree add --quiet -b "$branch" "$worktree_dir" HEAD >&2 ||
      die "could not add worktree $worktree_dir (above)"
    echo "Worktree $worktree_dir added, on new branch $branch." >&2
  fi
  echo "$worktree_dir"
}

# Create detached tmux session <name> in <dir>, a new tmux server in its own systemd scope.
# Started from the Remote Control service, a server would otherwise join its unit and die
# with it on a restart or a crash; a server already running keeps its unit (warned).
new_tmux_session() {
  local name="$1" dir="$2" server_pid
  if server_pid="$(tmux display-message -p '#{pid}' 2>/dev/null)"; then
    if [[ "$(<"/proc/$server_pid/cgroup")" == "$(<"/proc/$$/cgroup")" ]]; then
      echo "spawn: the running tmux server shares this caller's systemd unit: its sessions end" \
        "when that unit restarts (the next server spawn starts gets a scope of its own)." >&2
    fi
  elif systemctl --user show-environment &>/dev/null; then
    systemd-run --user --scope --quiet --collect --description="tmux server (spawn)" \
      -- tmux new-session -d -s "$name" -c "$dir" && return
    echo "spawn: could not start tmux in a systemd scope (above): it runs in the caller's unit." >&2
  fi
  tmux new-session -d -s "$name" -c "$dir"
}

# Print <name> with what tmux or claude would misread made into _.
clean_session_name() {
  local name="${1//[^$SESSION_NAME_CHARS]/_}"
  printf '%s\n' "${name/#-/_}"
}

# Print the session name for folder <dir>: its basename, cleaned.
session_name_for() {
  clean_session_name "$(basename "$1")"
}

# Print what start puts before a session's name in the Claude app. Remote Control names its
# own sessions <prefix>-<generated>; this form, with the prefix <user>@<host>, shows whose
# session it is. Remote Control's prefix variable is not read: it may differ in the tmux
# shell, and is never checked.
remote_control_prefix() {
  echo "$(id -un)@$(hostname -s)-"
}

# Print a session name for a Claude session called <name>: without the prefix start would
# add again, cleaned, and numbered when another tmux session has it.
command_free_name() {
  local base name number=2
  base="$(clean_session_name "${1#"$(remote_control_prefix)"}")"
  name="$base"
  while tmux has-session -t "=$name" 2>/dev/null; do
    name="$base-$number"
    number=$((number + 1))
  done
  echo "$name"
}

# Succeed when Claude, started in a terminal in <dir>, shows no trust prompt: it or a folder
# above is trusted, up to the git root, where trust stops. The Claude app's sessions need
# no trust, so one may run in a folder where start fails.
command_trusted() {
  local dir root
  dir="$(realpath -m -- "$1")"
  root="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || root=/
  while true; do
    if jq -e --arg dir "$dir" '.projects[$dir].hasTrustDialogAccepted == true' \
      "$CLAUDE_STATE_FILE" &>/dev/null; then return; fi
    [[ "$dir" != "$root" && "$dir" != / ]] || return 1
    dir="$(dirname "$dir")"
  done
}

# Die unless <value> is a valid <label>: tmux and claude read the name as given.
require_session_name() {
  [[ "$2" =~ ^[$SESSION_NAME_CHARS]+$ && "$2" != -* ]] ||
    die "invalid $1: '$2' (letters, digits, _ - only, not starting with -)"
}

# Print the claude.ai URL of the Claude session in tmux session <name>, from Claude's
# registry (a resumed conversation may show other URLs on screen); fail when it has none
# in time.
session_url() {
  local pane deadline=$((SECONDS + URL_TIMEOUT_SECONDS)) file bridge
  pane="$(tmux display-message -p -t "=$1:" '#{pane_id}')"
  while true; do
    for file in "$HOME"/.claude/sessions/*.json; do
      # A session that crashed leaves its file; its pane id may be used again.
      [[ -d "/proc/$(basename "$file" .json)" ]] || continue
      bridge="$(jq -r --arg pane ".$pane" \
        'select((.tmux // "") | endswith($pane)) | .bridgeSessionId // empty' "$file" 2>/dev/null)" || continue
      if [[ -n "$bridge" ]]; then
        echo "https://claude.ai/code/$bridge"
        return
      fi
    done
    ((SECONDS < deadline)) || return 1
    sleep "$SCREEN_POLL_SECONDS"
  done
}

command_start() {
  local dir name="" resume_id="" prompt="" screen remote_control_name url
  dir="$(resolve_dir "$1")" || exit
  shift
  while (($# > 0)); do
    case "$1" in
      --name)
        [[ $# -ge 2 ]] || die "--name needs a value"
        require_session_name name "$2"
        name="$2"
        shift
        ;;
      --resume)
        [[ $# -ge 2 && "$2" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] ||
          die "--resume needs a session id (a UUID)"
        resume_id="$2"
        shift
        ;;
      --prompt)
        # Typed on a shell line; claude would read a leading - as an option.
        [[ $# -ge 2 && -n "$2" && "$2" != -* && "$2" != *[[:cntrl:]]* ]] ||
          die "--prompt needs one line of text, not starting with -"
        prompt="$2"
        shift
        ;;
      *) die "unknown start option: $1 (--name <name>, --resume <session-id>, --prompt <text>)" ;;
    esac
    shift
  done

  # An explicit --name means a second session in the folder is deliberate.
  if [[ -z "$name" ]]; then
    name="$(session_name_for "$dir")"
    exit_if_folder_open "$dir"
  fi

  if tmux has-session -t "=$name" 2>/dev/null; then
    warn_and_exit "$EXIT_NAME_TAKEN" "a tmux session named '$name' already exists" \
      "(started in $(tmux display-message -p -t "=$name:" '#{session_path}'))." \
      "Nothing started. Rerun with --name <other-name>."
  fi

  remote_control_name="$(remote_control_prefix)$name"
  # Interactive shell first, so bashrc (mise, direnv) loads before claude runs.
  new_tmux_session "$name" "$dir"
  tmux send-keys -t "=$name:" -l "claude --remote-control $(printf '%q' "$remote_control_name")${resume_id:+ --resume $resume_id}${prompt:+ $(printf '%q' "$prompt")}"
  tmux send-keys -t "=$name:" Enter

  screen="$(wait_for_screen "$name" "$REMOTE_CONTROL_ACTIVE_TEXT" "$TRUST_PROMPT_TEXT")"
  if [[ "$screen" == "$TRUST_PROMPT_TEXT" ]]; then
    tmux kill-session -t "=$name"
    die "Claude does not trust $dir: it is outside the trusted roots, or a git repository" \
      "Claude never opened. Session '$name' stopped. To trust it, run claude there once in a" \
      "terminal and answer its prompt."
  fi

  if [[ "$screen" == "$REMOTE_CONTROL_ACTIVE_TEXT" ]]; then
    echo "Session '$name' started in $dir, in the Claude app as '$remote_control_name'. Pane:"
  else
    echo "Session '$name' created in $dir. Pane:"
  fi
  echo "----"
  # A pane still blank at the timeout makes grep fail.
  pane_text "$name" | { grep -v '^[[:space:]]*$' || true; } | tail -n 25
  echo "----"
  if [[ "$screen" == "$REMOTE_CONTROL_ACTIVE_TEXT" ]] && url="$(session_url "$name")"; then
    echo "URL: $url"
  fi
  echo "Attach: tmux attach -t $name"
  [[ "$screen" == "$REMOTE_CONTROL_ACTIVE_TEXT" ]] ||
    warn_and_exit "$EXIT_NOT_ACTIVE" "Remote Control did not show as active within" \
      "${SCREEN_TIMEOUT_SECONDS}s; session '$name' is left open."
}

usage="usage: spawn.sh lookup|find|name|free-name|trusted <arg> | spawn.sh sessions | spawn.sh claude-sessions | spawn.sh worktree <dir> <name> | spawn.sh start <dir> [--name <name>] [--resume <session-id>] [--prompt <text>]"
[[ $# -ge 1 ]] || die "$usage"
case "$1" in
  lookup) [[ $# -eq 2 ]] || die "$usage"; command_lookup "$2" ;;
  find) [[ $# -eq 2 ]] || die "$usage"; command_find "$2" ;;
  name) [[ $# -eq 2 ]] || die "$usage"; session_name_for "$2" ;;
  free-name) [[ $# -eq 2 ]] || die "$usage"; command_free_name "$2" ;;
  trusted) [[ $# -eq 2 ]] || die "$usage"; command_trusted "$2" || exit 1 ;;
  sessions) [[ $# -eq 1 ]] || die "$usage"; tmux_list list-sessions -F $'#{session_path}\t#{session_name}' ;;
  claude-sessions) [[ $# -eq 1 ]] || die "$usage"; list_claude_sessions ;;
  worktree) [[ $# -eq 3 ]] || die "$usage"; command_worktree "$2" "$3" ;;
  start) [[ $# -ge 2 ]] || die "$usage"; shift; command_start "$@" ;;
  *) die "unknown command: $1 (lookup, find, name, free-name, trusted, sessions, claude-sessions, worktree or start)" ;;
esac
