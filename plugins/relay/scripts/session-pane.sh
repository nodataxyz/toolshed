# The running Claude sessions, and their tmux pane: finding it, reading its input box,
# typing a command into it. Sourced by reload, wrapup and restart (which types nothing);
# they define die.
# shellcheck shell=bash
#
# A session's pane comes from Claude's registry (~/.claude/sessions/<pid>.json, field
# tmux: <session>:@<window>.%<pane>), which `claude agents` does not print. Keys go to a
# pane only when the session runs inside it, its status allows it, and the pane shows
# Claude's input box, empty, at its bottom: a menu, dialog or notice would take the keys.

readonly SESSIONS_DIR=$HOME/.claude/sessions
# Claude's input box: a rule line, the input starting with the prompt mark, a rule line,
# then its footer (mode, hints, a custom status line). More lines below it: a menu or a
# dialog is open.
readonly RULE_PREFIX='────────'
readonly PROMPT_MARK='❯'
readonly FOOTER_MAX_LINES=6
# Ends the choices of a notice ("Heads up · …") shown right above the input box: the box
# looks usable, but Enter does nothing until the notice is answered.
readonly NOTICE_DISMISS_TEXT='0: Dismiss'
readonly EXIT_NOTICE=2
readonly NO_BREAK_SPACE=$'\xc2\xa0'
# Separates the two forms of a screen line.
readonly SEPARATOR=$'\x1f'
# Seconds to wait for a typed command to show in the input.
readonly TYPED_TIMEOUT_SECONDS=3
readonly POLL_SECONDS=0.5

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
# placeholders removed, lines joined; fails when the pane shows no such box, or a notice
# right above it that holds its keys (EXIT_NOTICE). The box is
# found on the lines as shown (a busy session dims its prompt mark), its text read
# without the dim parts.
input_text() {
  local line plain=() undimmed=() last bottom index above text=''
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
  above=$((index - 2))
  while ((above >= 0)) && [[ -z ${plain[above]//[[:space:]$NO_BREAK_SPACE]/} ]]; do
    above=$((above - 1))
  done
  ((above < 0)) || [[ ! ${plain[above]} =~ ${NOTICE_DISMISS_TEXT}[[:space:]]*$ ]] || return "$EXIT_NOTICE"
  undimmed[index]=${undimmed[index]#"$PROMPT_MARK"}
  for ((; index < bottom; index++)); do
    text+=" ${undimmed[index]//$NO_BREAK_SPACE/ }"
  done
  read -r text <<<"$text" # trims the ends
  echo "$text"
}

# Prints session <pid>'s status from its registry file, nothing when it has none.
session_status() {
  jq -r '.status // ""' "$SESSIONS_DIR/$1.json" 2>/dev/null || true
}

# Prints "<pid><TAB><session id><TAB><name><TAB><folder>" per interactive session that
# `claude agents` lists (<args>: its options). Control characters become spaces and an
# empty field, which read would merge with the next, a -.
claude_sessions() {
  local sessions
  sessions=$(claude agents --json "$@") || die "claude agents --json failed"
  jq -r '.[] | select(.kind == "interactive") | [.pid, .sessionId, .name, .cwd]
    | map(. // "" | tostring | gsub("[[:cntrl:]]"; " ") | if . == "" then "-" else . end) | @tsv' <<<"$sessions"
}

# Prints where session <pid> runs: its tmux pane (%<n>) when keys can be sent there, else
# app (Remote Control, no tmux), terminal (no tmux), or "unreachable<TAB><reason>".
session_place() {
  local pid=$1 pane='' bridge='' pane_pid is_in_mode
  # One per line: either may be empty.
  { read -r pane; read -r bridge; } < <(jq -r '.tmux // "", .bridgeSessionId // ""' \
    "$SESSIONS_DIR/$pid.json" 2>/dev/null) || true
  if [[ -z $pane ]]; then
    if [[ -n $bridge ]]; then echo app; else echo terminal; fi
    return
  fi
  pane=${pane##*.}
  if [[ ! $pane =~ ^%[0-9]+$ ]]; then
    printf 'unreachable\tunreadable tmux pane in its registry entry\n'
  elif ! IFS=$'\t' read -r pane_pid is_in_mode < <(tmux display-message -p -t "$pane" \
    $'#{pane_pid}\t#{pane_in_mode}' 2>/dev/null) || ! is_descendant "$pid" "$pane_pid"; then
    printf 'unreachable\tdoes not run in pane %s (another tmux server, or the pane is gone)\n' "$pane"
  elif [[ $is_in_mode == 1 ]]; then
    printf 'unreachable\tits pane %s is in tmux copy mode (scrolled back): the keys would go there\n' "$pane"
  else
    echo "$pane"
  fi
}

# Types <command> into pane <pane> of session <pid>, whose status must be one of the
# <allowed status>es (idle, busy; waiting: a dialog is open), and sends it once it reads back from the input. When it does not
# send it, prints why and fails.
send_command() {
  local pane=$1 pid=$2 command=$3 allowed status text deadline code=0
  shift 3
  allowed=" $* " status=$(session_status "$pid")
  [[ -n $status && $allowed == *" $status "* ]] ||
    { echo "status ${status:-unknown}: it is busy, or a dialog or prompt may be open"; return 1; }
  text=$(input_text "$pane") || code=$?
  if ((code == EXIT_NOTICE)); then
    echo "a notice above its input waits for an answer (0 dismisses it)"
    return 1
  elif ((code != 0)); then
    echo "no empty input box at the bottom of its pane: a dialog or menu may be open"
    return 1
  fi
  # The draft itself is not printed: it may hold something pasted.
  [[ -z $text ]] || { echo "unsent text in its input (${#text} characters)"; return 1; }
  tmux send-keys -t "$pane" -l "$command"
  deadline=$((SECONDS + TYPED_TIMEOUT_SECONDS))
  until text=$(input_text "$pane") && [[ $text == "$command" ]]; do
    if ((SECONDS >= deadline)); then
      echo "typed $command, but its input did not read it back: not sent, what was typed stays in the input, check the pane"
      return 1
    fi
    sleep "$POLL_SECONDS"
  done
  status=$(session_status "$pid")
  [[ -n $status && $allowed == *" $status "* ]] ||
    { echo "status ${status:-unknown} once typed: $command left in its input, not sent"; return 1; }
  tmux send-keys -t "$pane" Enter
}
