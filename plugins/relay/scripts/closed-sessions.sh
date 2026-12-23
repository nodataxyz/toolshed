# The list of the sessions wrapup closed, kept until resume starts them again. Sourced by
# wrapup, which adds to it, and by resume, which reads and removes them.
# shellcheck shell=bash
#
# A JSON array of {folder, name, note, closed_at}: name is the tmux session's, note the
# resume note's path, "" when the session left none. One entry per folder, name and note.

readonly CLOSED_SESSIONS_FILE=$HOME/.local/state/toolshed/closed-sessions.json

# Prints the list, [] when there is none; fails when the file is not such a list.
read_closed_sessions() {
  [[ -e $CLOSED_SESSIONS_FILE ]] || { echo '[]'; return; }
  jq -e 'if type == "array" then . else error("not a list") end' "$CLOSED_SESSIONS_FILE"
}

# Replaces the list by what jq makes of it with <jq arguments>, whole or not at all, one
# caller at a time: sessions are closed in parallel.
update_closed_sessions() {
  mkdir -p "${CLOSED_SESSIONS_FILE%/*}" || return
  (
    flock 9 &&
      sessions=$(read_closed_sessions) &&
      sessions=$(jq "$@" <<<"$sessions") &&
      printf '%s\n' "$sessions" >"$CLOSED_SESSIONS_FILE.new" &&
      mv -- "$CLOSED_SESSIONS_FILE.new" "$CLOSED_SESSIONS_FILE"
  ) 9>"$CLOSED_SESSIONS_FILE.lock"
}

# Adds the session <name> of <folder>, with its resume <note> (may be empty), in place of
# an earlier entry for it with the same note or none; one with another note is other work.
add_closed_session() {
  # shellcheck disable=SC2016  # jq's variables
  update_closed_sessions --arg folder "$1" --arg name "$2" --arg note "$3" --arg closed_at "$(date -Iseconds)" \
    'map(select(.folder != $folder or .name != $name or (.note != "" and .note != $note))) + [{$folder, $name, $note, $closed_at}]'
}

# Removes the session <name> of <folder>, with that <note>.
remove_closed_session() {
  # shellcheck disable=SC2016  # jq's variables
  update_closed_sessions --arg folder "$1" --arg name "$2" --arg note "$3" \
    'map(select(.folder != $folder or .name != $name or .note != $note))'
}
