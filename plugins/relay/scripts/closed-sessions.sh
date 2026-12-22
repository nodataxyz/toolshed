# The list of the sessions wrapup closed, kept until resume starts them again. Sourced by
# wrapup, which adds to it, and by resume, which reads it.
# shellcheck shell=bash
#
# A JSON array of {folder, name, note, closed_at}: name is the tmux session's, note the
# resume note's path, "" when the session left none. One entry per folder and name.

readonly CLOSED_SESSIONS_FILE=$HOME/.local/state/toolshed/closed-sessions.json

# Prints the list, [] when there is none; fails when the file is not such a list.
read_closed_sessions() {
  [[ -e $CLOSED_SESSIONS_FILE ]] || { echo '[]'; return; }
  jq -e 'if type == "array" then . else error("not a list") end' "$CLOSED_SESSIONS_FILE"
}

# Replaces the list with <json>, whole or not at all.
write_closed_sessions() {
  mkdir -p "${CLOSED_SESSIONS_FILE%/*}" &&
    printf '%s\n' "$1" >"$CLOSED_SESSIONS_FILE.new" &&
    mv -- "$CLOSED_SESSIONS_FILE.new" "$CLOSED_SESSIONS_FILE"
}

# Adds the session <name> of <folder>, with its resume <note> (may be empty), in place of
# an earlier entry for it.
add_closed_session() {
  local sessions
  sessions=$(read_closed_sessions) &&
    sessions=$(jq --arg folder "$1" --arg name "$2" --arg note "$3" --arg closed_at "$(date -Iseconds)" \
      'map(select(.folder != $folder or .name != $name)) + [{$folder, $name, $note, $closed_at}]' <<<"$sessions") &&
    write_closed_sessions "$sessions"
}
