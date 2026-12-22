#!/usr/bin/env bash
# Update a plugin, then reload the plugins of the running Claude sessions.
#
#   reload.sh update <plugin>@<marketplace>   Refresh the marketplace, update the plugin;
#                                             print "<old version><TAB><new version>".
#   reload.sh sessions [--under <folder>]     Type /reload-plugins into each running
#                                             Claude session in tmux (only those started
#                                             in <folder> or below it, if given); print
#                                             "<result><TAB><name><TAB><pane><TAB><folder>
#                                             <TAB><detail>" per session (results: SKILL.md).
#   reload.sh input <pane>                    Print the text in the pane's Claude input
#                                             box; exit 1 when it shows none (diagnostic).
#
# Sessions are those `claude agents` lists; scripts/session-pane.sh finds their pane and
# says when keys may go to it. The transcript confirms the reload.
set -Eeuo pipefail
# Name the command errexit stops on, so the script never exits without a message; once,
# in the main shell (a failing command substitution is reported by its caller's line).
trap '((BASH_SUBSHELL == 0)) && echo "reload: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

readonly PROJECTS_DIR=$HOME/.claude/projects
readonly RELOAD_COMMAND=/reload-plugins
# Transcript entries Claude Code (v2.1) appends once plugins are reloaded, and when a
# busy session queues the command.
readonly RELOADED_ENTRY_MARKS=('"subtype":"local_command"' 'Reloaded: ')
readonly QUEUED_ENTRY_MARKS=('"operation":"enqueue"' "\"content\":\"$RELOAD_COMMAND\"")
# Seconds to wait for the transcript to confirm the reload.
readonly CONFIRM_TIMEOUT_SECONDS=15

# shellcheck source=SCRIPTDIR/../../../scripts/session-pane.sh
source "$(dirname "$(realpath "$0")")/../../../scripts/session-pane.sh"

die() { echo "reload: $*" >&2; exit 1; }

# Prints the message of claude's JSON result line <result>, if any.
message_of() {
  jq -r '.message // empty' <<<"$1" 2>/dev/null || true
}

command_update() {
  local plugin_id=$1 marketplace result
  [[ $plugin_id =~ ^[A-Za-z0-9._-]+@([A-Za-z0-9._-]+)$ ]] ||
    die "not a plugin id: '$plugin_id' (<plugin>@<marketplace>)"
  marketplace=${BASH_REMATCH[1]}
  command -v jq >/dev/null || die "jq is not installed: it reads claude's --json results"
  # With --json, the last line on stdout is the result.
  result=$(claude plugin marketplace update "$marketplace" --json | tail -n 1) ||
    die "marketplace $marketplace not updated: $(message_of "$result")"
  result=$(claude plugin update "$plugin_id" --json | tail -n 1) ||
    die "$plugin_id not updated: $(message_of "$result")"
  jq -r '[.oldVersion, .newVersion] | @tsv' <<<"$result"
}

# Prints the transcript file of session <session id>; fails before its first entry.
transcript_of() {
  local transcripts=("$PROJECTS_DIR"/*/"$1.jsonl")
  [[ -e ${transcripts[0]} ]] && echo "${transcripts[0]}"
}

# Succeeds when a line of <entries> holds every one of the marks that follow.
has_entry() {
  local entries=$1 mark
  shift
  for mark in "$@"; do
    entries=$(grep -F -- "$mark" <<<"$entries") || return 1
  done
}

# Types the reload command into pane <pane> of session <pid> and prints
# "<result><TAB><detail>", confirmed by the entries appended to the transcript of
# session <session id>: Claude redraws its screen and clears its history.
reload_pane() {
  local pane=$1 pid=$2 session_id=$3 reason transcript size=0 entries deadline
  if transcript=$(transcript_of "$session_id"); then size=$(stat -c %s -- "$transcript"); fi
  reason=$(send_command "$pane" "$pid" "$RELOAD_COMMAND" idle busy) ||
    { printf 'skipped\t%s\n' "$reason"; return; }
  deadline=$((SECONDS + CONFIRM_TIMEOUT_SECONDS))
  while ((SECONDS < deadline)); do
    if [[ -n $transcript ]] || transcript=$(transcript_of "$session_id"); then
      entries=$(tail -c "+$((size + 1))" -- "$transcript")
      if has_entry "$entries" "${RELOADED_ENTRY_MARKS[@]}"; then
        printf 'reloaded\t\n'
        return
      elif has_entry "$entries" "${QUEUED_ENTRY_MARKS[@]}"; then
        printf 'queued\truns when its turn ends\n'
        return
      fi
    fi
    sleep "$POLL_SECONDS"
  done
  printf 'skipped\tsent, but its transcript shows no reload within %ss: check the pane\n' "$CONFIRM_TIMEOUT_SECONDS"
}

# Reloads session <pid> (<session id>) if it runs in tmux; prints
# "<pane><TAB><result><TAB><detail>".
reload_session() {
  local pid=$1 session_id=$2 place detail
  IFS=$'\t' read -r place detail < <(session_place "$pid")
  case $place in
    app) printf -- '-\tmanual\tRemote Control, no tmux: type /reload-plugins in the Claude app\n' ;;
    terminal) printf -- '-\tmanual\tno tmux: type /reload-plugins in its terminal\n' ;;
    unreachable) printf -- '-\tskipped\t%s\n' "$detail" ;;
    %*) printf '%s\t' "$place"; reload_pane "$place" "$pid" "$session_id" ;;
  esac
}

command_sessions() {
  local under=() sessions pid session_id name folder result pane detail
  if (($# == 2)) && [[ $1 == --under ]]; then
    [[ -d $2 ]] || die "no such folder: $2"
    under=(--cwd "$2")
  elif (($# > 0)); then
    die "usage: reload.sh sessions [--under <folder>]"
  fi
  command -v jq >/dev/null || die "jq is not installed: it reads Claude's sessions"
  command -v tmux >/dev/null || die "tmux is not installed"
  sessions=$(claude agents --json "${under[@]}") || die "claude agents --json failed"
  # Control characters in a name or folder (a tab, a newline) become spaces; an empty
  # field, which read would merge with the next, a -.
  while IFS=$'\t' read -r pid session_id name folder; do
    # A command failing midway (the pane closed) ends that subshell, not the run.
    IFS=$'\t' read -r pane result detail < <(reload_session "$pid" "$session_id") || true
    if [[ -z $result ]]; then
      result=skipped detail="failed while reloading it: check the pane"
    fi
    if is_descendant $$ "$pid"; then detail="this session${detail:+; $detail}"; fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$result" "$name" "$pane" "$folder" "$detail"
  done < <(jq -r '.[] | select(.kind == "interactive")
    | [.pid, .sessionId, .name, .cwd] | map(. // "" | tostring | gsub("[[:cntrl:]]"; " ") | if . == "" then "-" else . end) | @tsv' \
    <<<"$sessions")
}

case "${1:-}" in
  update) shift; (($# == 1)) || die "usage: reload.sh update <plugin>@<marketplace>"; command_update "$1" ;;
  sessions) shift; command_sessions "$@" ;;
  input) shift; (($# == 1)) || die "usage: reload.sh input <pane>"; input_text "$1" || exit 1 ;;
  *) die "usage: reload.sh update <plugin>@<marketplace> | reload.sh sessions [--under <folder>] | reload.sh input <pane>" ;;
esac
