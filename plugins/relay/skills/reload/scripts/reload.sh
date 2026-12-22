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
# Sessions are those `claude agents` lists; their tmux pane comes from Claude's registry
# (~/.claude/sessions/<pid>.json, field tmux: <session>:@<window>.%<pane>), which that
# command does not print. Keys go to a pane only when the session runs inside it, its
# status is idle or busy (waiting: a dialog is open), and the pane shows Claude's input
# box, empty, at its bottom: a menu or dialog would take the Enter as its answer. The
# command is typed, read back from the input, then sent; its transcript confirms it.
set -Eeuo pipefail
# Name the command errexit stops on, so the script never exits without a message; once,
# in the main shell (a failing command substitution is reported by its caller's line).
trap '((BASH_SUBSHELL == 0)) && echo "reload: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

readonly SESSIONS_DIR=$HOME/.claude/sessions
readonly PROJECTS_DIR=$HOME/.claude/projects
readonly RELOAD_COMMAND=/reload-plugins
# Transcript entries Claude Code (v2.1) appends once plugins are reloaded, and when a
# busy session queues the command.
readonly RELOADED_ENTRY_MARKS=('"subtype":"local_command"' 'Reloaded: ')
readonly QUEUED_ENTRY_MARKS=('"operation":"enqueue"' "\"content\":\"$RELOAD_COMMAND\"")
# Claude's input box: a rule line, the input starting with the prompt mark, a rule line,
# then its footer (mode, hints, a custom status line). More lines below it: a menu or a
# dialog is open.
readonly RULE_PREFIX='────────'
readonly PROMPT_MARK='❯'
readonly FOOTER_MAX_LINES=6
readonly NO_BREAK_SPACE=$'\xc2\xa0'
# Separates the two forms of a screen line.
readonly SEPARATOR=$'\x1f'
# Seconds to wait for the typed command to show, and for the transcript to confirm it.
readonly TYPED_TIMEOUT_SECONDS=3
readonly CONFIRM_TIMEOUT_SECONDS=15
readonly POLL_SECONDS=0.5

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

# Prints field <index> (1-based, as proc(5) numbers them) of /proc/<pid>/stat; fails
# when the process is gone. The command name, field 2, may hold spaces: fields are
# counted after its closing parenthesis.
proc_stat_field() {
  local stat fields
  stat=$(<"/proc/$1/stat") 2>/dev/null || return 1
  read -ra fields <<<"${stat##*) }"
  echo "${fields[$2 - 3]}"
}

# Succeeds when process <pid> is <ancestor> or runs below it.
is_descendant() {
  local pid=$1 ancestor=$2
  while ((pid > 1)); do
    [[ $pid == "$ancestor" ]] && return 0
    pid=$(proc_stat_field "$pid" 4) || return 1
  done
  return 1
}

# Prints each line of pane <pane>'s screen twice, separated by SEPARATOR: as shown, then
# with its dim text (Claude's placeholders and hints) removed: what a user typed is never
# dim. Escape sequences are removed from both.
screen_lines() {
  tmux capture-pane -p -e -t "$1" | awk -v separator="$SEPARATOR" '
    {
      gsub(/\033\]8;[^\033]*\033\\/, "")  # hyperlinks
      plain = ""; undimmed = ""; is_dim = 0; rest = $0
      while (match(rest, /\033\[[0-9;]*m/)) {
        plain = plain substr(rest, 1, RSTART - 1)
        if (!is_dim) undimmed = undimmed substr(rest, 1, RSTART - 1)
        count = split(substr(rest, RSTART + 2, RLENGTH - 3), params, ";")
        if (count == 0) is_dim = 0
        for (i = 1; i <= count; i++) {
          code = params[i]
          if (code == "38" || code == "48" || code == "58") { i += (params[i + 1] == "5") ? 2 : 4 }
          else if (code == "2") is_dim = 1
          else if (code == "" || code == "0" || code == "22") is_dim = 0
        }
        rest = substr(rest, RSTART + RLENGTH)
      }
      plain = plain rest
      if (!is_dim) undimmed = undimmed rest
      gsub(/\033[^a-zA-Z]*[a-zA-Z]/, "", plain)
      gsub(/\033[^a-zA-Z]*[a-zA-Z]/, "", undimmed)
      print plain separator undimmed
    }'
}

# Prints the text in the input box at the bottom of pane <pane>, the prompt mark and
# placeholders removed, lines joined; fails when the pane shows no such box. The box is
# found on the lines as shown (a busy session dims its prompt mark), its text read
# without the dim parts.
input_text() {
  local line plain=() undimmed=() last bottom index text=''
  while IFS= read -r line; do
    plain+=("${line%%"$SEPARATOR"*}")
    undimmed+=("${line#*"$SEPARATOR"}")
  done < <(screen_lines "$1")
  last=$((${#plain[@]} - 1))
  while ((last >= 0)) && [[ -z ${plain[last]//[[:space:]$NO_BREAK_SPACE]/} ]]; do
    last=$((last - 1))
  done
  bottom=$last
  while ((bottom >= 0 && last - bottom <= FOOTER_MAX_LINES)) && [[ ${plain[bottom]} != "$RULE_PREFIX"* ]]; do
    bottom=$((bottom - 1))
  done
  ((bottom > 0 && last - bottom <= FOOTER_MAX_LINES)) || return 1
  index=$((bottom - 1))
  while ((index > 0)) && [[ ${plain[index]} != "$PROMPT_MARK"* && ${plain[index]} != "$RULE_PREFIX"* ]]; do
    index=$((index - 1))
  done
  ((index > 0)) && [[ ${plain[index]} == "$PROMPT_MARK"* && ${plain[index - 1]} == "$RULE_PREFIX"* ]] ||
    return 1
  undimmed[index]=${undimmed[index]#"$PROMPT_MARK"}
  for ((; index < bottom; index++)); do
    text+=" ${undimmed[index]//$NO_BREAK_SPACE/ }"
  done
  read -r text <<<"$text" # trims the ends
  echo "$text"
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

# Prints session <pid>'s status from its registry file; fails unless it is idle or busy,
# the states in which its input box takes keys.
ready_status() {
  local status
  status=$(jq -r '.status // ""' "$SESSIONS_DIR/$1.json" 2>/dev/null) || true
  echo "$status"
  [[ $status == idle || $status == busy ]]
}

# Types the reload command into pane <pane> of session <pid>, sends it once it shows in
# the input, and prints "<result><TAB><detail>", confirmed by the entries appended to
# transcript of session <session id>: Claude redraws its screen and clears its history.
reload_pane() {
  local pane=$1 pid=$2 session_id=$3 status text transcript size=0 entries deadline
  status=$(ready_status "$pid") ||
    { printf 'skipped\tstatus %s: a dialog or prompt may be open\n' "$status"; return; }
  text=$(input_text "$pane") ||
    { printf 'skipped\tno empty input box at the bottom of its pane: a dialog or menu may be open\n'; return; }
  # The draft itself is not printed: it may hold something pasted.
  [[ -z $text ]] || { printf 'skipped\tunsent text in its input (%s characters)\n' "${#text}"; return; }
  if transcript=$(transcript_of "$session_id"); then size=$(stat -c %s -- "$transcript"); fi
  tmux send-keys -t "$pane" -l "$RELOAD_COMMAND"
  deadline=$((SECONDS + TYPED_TIMEOUT_SECONDS))
  until text=$(input_text "$pane") && [[ $text == "$RELOAD_COMMAND" ]]; do
    if ((SECONDS >= deadline)); then
      printf 'skipped\ttyped %s, but its input did not read it back: not sent, what was typed stays in the input, check the pane\n' \
        "$RELOAD_COMMAND"
      return
    fi
    sleep "$POLL_SECONDS"
  done
  status=$(ready_status "$pid") || {
    printf 'skipped\tstatus %s once typed: %s left in its input, not sent\n' "$status" "$RELOAD_COMMAND"
    return
  }
  tmux send-keys -t "$pane" Enter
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
  local pid=$1 session_id=$2 pane bridge pane_pid is_in_mode
  # One per line: either may be empty.
  { read -r pane; read -r bridge; } < <(jq -r '.tmux // "", .bridgeSessionId // ""' \
    "$SESSIONS_DIR/$pid.json" 2>/dev/null) || true
  if [[ -z $pane && -n $bridge ]]; then
    printf -- '-\tmanual\tRemote Control, no tmux: type /reload-plugins in the Claude app\n'
    return
  elif [[ -z $pane ]]; then
    printf -- '-\tmanual\tno tmux: type /reload-plugins in its terminal\n'
    return
  fi
  pane=${pane##*.}
  [[ $pane =~ ^%[0-9]+$ ]] ||
    { printf -- '-\tskipped\tunreadable tmux pane in its registry entry\n'; return; }
  if ! IFS=$'\t' read -r pane_pid is_in_mode < <(tmux display-message -p -t "$pane" \
    $'#{pane_pid}\t#{pane_in_mode}' 2>/dev/null) || ! is_descendant "$pid" "$pane_pid"; then
    printf '%s\tskipped\tdoes not run in that pane (another tmux server, or the pane is gone)\n' "$pane"
    return
  elif [[ $is_in_mode == 1 ]]; then
    printf '%s\tskipped\tits pane is in tmux copy mode (scrolled back): the keys would go there\n' "$pane"
    return
  fi
  printf '%s\t' "$pane"
  reload_pane "$pane" "$pid" "$session_id"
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
