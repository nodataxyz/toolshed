#!/usr/bin/env bash
# Restart the Remote Control services, then resume in tmux the Claude sessions that ran
# under them. SKILL.md drives it: the user approves the list before the restart.
#
#   restart.sh list                       List the services and the sessions under them.
#   restart.sh run [<id>:<status>...]     Launch the restart the user approved, given the
#                                         sessions as list printed them.
#   restart.sh report                     Wait for the restart to end; print its results.
#   restart.sh work <caller id> <service>...   The restart itself; run launches it.
#
# SKILL.md gives what list and report print, tab-separated.
# A service's restart ends every process under it, maybe the session that runs this
# script: run hands the work to a systemd unit of its own, which outlives the caller and
# resumes it last. A session is under a service when it or a process above it is in the
# service's cgroup: a tmux server in there takes its sessions along, wherever their panes
# run.
# shellcheck disable=SC2119  # claude_sessions takes claude's options, none needed here
set -Eeuo pipefail
# Name the command errexit stops on, so the script never exits without a message; once,
# in the main shell (a failing command substitution is reported by its caller's line).
trap '((BASH_SUBSHELL == 0)) && echo "restart: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

script=$(realpath "$0")
script_dir=$(dirname "$script")
readonly script script_dir
# shellcheck source=SCRIPTDIR/../../../scripts/config.sh
source "$script_dir/../../../scripts/config.sh"
# shellcheck source=SCRIPTDIR/../../../scripts/session-pane.sh
source "$script_dir/../../../scripts/session-pane.sh"
# shellcheck source=SCRIPTDIR/../../../scripts/transcripts.sh
source "$script_dir/../../../scripts/transcripts.sh"
readonly spawn_script=$script_dir/../../spawn/scripts/spawn.sh
readonly STATE_DIR=$HOME/.local/state/toolshed
# The sessions to resume, written before the restart, and the results, one line each.
readonly PLAN_FILE=$STATE_DIR/restart-plan.tsv
readonly RESULTS_FILE=$STATE_DIR/restart-results.tsv
# One name, so systemd refuses a second restart while one runs.
readonly WORK_UNIT=relay-restart.service
# What the work needs from the caller's environment: systemd's own may lack claude's PATH.
readonly PASSED_VARIABLES=(HOME PATH SHELL LANG LC_ALL TMUX_TMPDIR)
# Seconds for a stopped session to be gone from Claude's list.
readonly END_TIMEOUT_SECONDS=30
readonly SPAWN_NOT_ACTIVE=3
# First message of the session that launched the restart, and of those cut off mid-turn.
readonly CALLER_PROMPT='/relay:restart report'
readonly INTERRUPTED_PROMPT='A restart of the Remote Control services interrupted you; you now run in tmux. Check the state of your last step, then continue; if you were waiting for an answer, ask again.'

die() { echo "restart: $*" >&2; exit 1; }

# Prints the running Remote Control services, one per line; dies when there is none.
running_services() {
  local patterns services
  load_settings REMOTE_CONTROL_SERVICES
  read -ra patterns <<<"${SETTINGS[REMOTE_CONTROL_SERVICES]}"
  services=$(systemctl --user list-units --type=service --state=active,activating --plain \
    --no-legend --full -- "${patterns[@]}" | awk '{ print $1 }') || die "systemctl --user failed (above)"
  [[ -n $services ]] || die "no Remote Control service runs (setting REMOTE_CONTROL_SERVICES)"
  echo "$services"
}

# Prints which of <service...> process <pid> ends with; fails when none.
service_of() {
  local pid=$1 cgroup service
  shift
  while [[ -n $pid ]] && ((pid > 1)); do
    cgroup=$(cat "/proc/$pid/cgroup" 2>/dev/null) || return 1
    for service in "$@"; do
      if [[ $cgroup/ == *"/$service/"* ]]; then echo "$service"; return; fi
    done
    pid=$(proc_stat_field "$pid" 4) || return 1
  done
  return 1
}

# Prints "<id><TAB><status><TAB><name><TAB><service><TAB><folder><TAB><this|->" per Claude
# session that ends with one of <service...>; this: it runs this script.
sessions_under() {
  local sessions pid id name folder service status caller
  sessions=$(claude_sessions) || exit
  while IFS=$'\t' read -r pid id name folder; do
    [[ -n $pid ]] || continue
    service=$(service_of "$pid" "$@") || continue
    status=$(session_status "$pid")
    if is_descendant $$ "$pid"; then caller=this; else caller=-; fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "${status:-unknown}" "$name" "$service" "$folder" "$caller"
  done <<<"$sessions"
}

# Prints the folder conversation <id> resumes in; fails when it has none yet, or its folder
# is gone.
conversation_folder() {
  local transcript folder
  transcript=$(transcript_of "$1") && folder=$(transcript_folder "$transcript") && [[ -d $folder ]] &&
    echo "$folder"
}

command_list() {
  local lines services service sessions id status name folder caller resume_folder obstacle others pid kind server_pid
  lines=$(running_services) || exit
  mapfile -t services <<<"$lines"
  sessions=$(sessions_under "${services[@]}") || exit
  printf 'service\t%s\n' "${services[@]}"
  while IFS=$'\t' read -r id status name service folder caller; do
    [[ -n $id ]] || continue
    obstacle=-
    if ! resume_folder=$(conversation_folder "$id"); then resume_folder=$folder obstacle=no-conversation
    elif ! "$spawn_script" trusted "$resume_folder"; then obstacle=untrusted
    fi
    printf 'session\t%s:%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$status" "$name" "$service" "$resume_folder" "$caller" "$obstacle"
  done <<<"$sessions"
  others=$(claude agents --json | jq -r '.[] | select(.kind != "interactive" and .pid != null)
    | [.pid, .kind, .name // "-", .cwd // "-"] | @tsv') || die "claude agents --json failed"
  while IFS=$'\t' read -r pid kind name folder; do
    [[ -n $pid ]] || continue
    service=$(service_of "$pid" "${services[@]}") || continue
    printf 'other\t%s\t%s\t%s\t%s\n' "$kind" "$name" "$service" "$folder"
  done <<<"$others"
  if server_pid=$(tmux display-message -p '#{pid}' 2>/dev/null) &&
    service=$(service_of "$server_pid" "${services[@]}"); then
    printf 'tmux\t%s\t%s\n' "$service" "$(tmux list-sessions -F '#{session_name}' | paste -sd ' ')"
  fi
}

command_run() {
  local lines services sessions argument id status name caller caller_id=- changes=() environment=() variable
  local -A approved=()
  for argument in "$@"; do
    [[ $argument =~ ^([0-9a-f-]{36}):([a-z]+)$ ]] || die "not a session as list prints it: '$argument' (<id>:<status>)"
    approved[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
  done
  lines=$(running_services) || exit
  mapfile -t services <<<"$lines"
  sessions=$(sessions_under "${services[@]}") || exit
  # What the user approved may have changed since: a session they did not see, or one that
  # started to work.
  while IFS=$'\t' read -r id status name _ _ caller; do
    [[ -n $id ]] || continue
    if [[ $caller == this ]]; then caller_id=$id; fi
    if [[ ! -v approved[$id] ]]; then changes+=("$name was not on it")
    elif [[ $caller != this && $status != idle && ${approved[$id]} == idle ]]; then
      changes+=("$name is now $status")
    fi
  done <<<"$sessions"
  ((${#changes[@]} == 0)) ||
    die "the list the user approved has changed: $(printf '%s; ' "${changes[@]}")nothing restarted"
  for variable in "${PASSED_VARIABLES[@]}"; do
    if [[ -v $variable ]]; then environment+=(--setenv="$variable"); fi
  done
  ! systemctl --user --quiet is-active "$WORK_UNIT" || die "a restart already runs: nothing launched"
  # Else report would show an earlier restart's results if this one stopped at its start.
  rm -f -- "$PLAN_FILE" "$RESULTS_FILE"
  systemd-run --user --quiet --collect --unit="$WORK_UNIT" --description="relay restart" \
    "${environment[@]}" -- "$script" work "$caller_id" "${services[@]}" ||
    die "could not launch it (above): nothing restarted"
  echo "Restart launched. Results: $script report"
}

# Adds a line to the results.
add_result() {
  local IFS=$'\t'
  printf '%s\n' "$*" >>"$RESULTS_FILE"
}

# Succeeds once Claude lists no session <id>; fails when it still does in time.
wait_until_ended() {
  local id=$1 deadline=$((SECONDS + END_TIMEOUT_SECONDS)) sessions
  # A list that cannot be read tells nothing: tried again.
  until sessions=$(claude_sessions) && ! cut -f2 <<<"$sessions" | grep -qxF -- "$id"; do
    ((SECONDS < deadline)) || return 1
    sleep "$POLL_SECONDS"
  done
}

# Resumes in tmux the conversation of stopped session <id> (its line in the plan); adds its
# result.
resume_session() {
  local id=$1 status=$2 name=$3 caller_id=$4 folder prompt=() output code=0 session_name url
  if ! wait_until_ended "$id"; then
    add_result not-resumed "$id" "$name" "it still runs, or Claude's list cannot be read"
    return
  fi
  if ! folder=$(conversation_folder "$id"); then
    add_result not-resumed "$id" "$name" "it had no conversation yet, or its folder is gone"
    return
  fi
  if [[ $id == "$caller_id" ]]; then prompt=(--prompt "$CALLER_PROMPT")
  elif [[ $status != idle ]]; then prompt=(--prompt "$INTERRUPTED_PROMPT")
  fi
  session_name=$("$spawn_script" free-name "$name")
  output=$("$spawn_script" start "$folder" --name "$session_name" --resume "$id" "${prompt[@]}" 2>&1) || code=$?
  url=$(sed -n 's/^URL: //p' <<<"$output" | tail -n 1)
  if ((code == 0)); then
    add_result resumed "$id" "$name" "was $status; tmux attach -t $session_name${url:+; $url}"
  elif ((code == SPAWN_NOT_ACTIVE)); then
    add_result unconfirmed "$id" "$name" "Remote Control not shown in time: tmux attach -t $session_name"
  else
    add_result not-resumed "$id" "$name" "$(grep '^spawn: ' <<<"$output" | tail -n 1 || true) (in $folder: claude --resume $id)"
  fi
}

command_work() {
  local caller_id=$1 sessions id status name service state
  shift
  mkdir -p "$STATE_DIR"
  sessions=$(sessions_under "$@") || exit
  # The caller last: it reports on the others.
  awk -F '\t' -v id="$caller_id" '$1 == id { caller = $0; next } NF; END { if (caller) print caller }' \
    <<<"$sessions" >"$PLAN_FILE"
  : >"$RESULTS_FILE"
  # Whatever it says, the sessions that ended are resumed.
  systemctl --user restart -- "$@" || true
  while IFS=$'\t' read -r id status name _; do
    resume_session "$id" "$status" "$name" "$caller_id" </dev/null ||
      add_result not-resumed "$id" "$name" "failed: journalctl --user -u $WORK_UNIT"
  done <"$PLAN_FILE"
  for service in "$@"; do
    state=$(systemctl --user show --property=ActiveState --value -- "$service")
    if [[ $state == active ]]; then add_result restarted - "$service" "$state"
    else add_result service-down - "$service" "$state: journalctl --user -u $service"
    fi
  done
}

command_report() {
  local id name
  while systemctl --user --quiet is-active "$WORK_UNIT"; do sleep "$POLL_SECONDS"; done
  [[ -f $PLAN_FILE && -f $RESULTS_FILE ]] || die "no restart has run, or it stopped before it ended a session: journalctl --user -u $WORK_UNIT"
  echo "at"$'\t'"$(date -r "$PLAN_FILE" '+%F %T')"
  cat "$RESULTS_FILE"
  # A session with no result: the work stopped before it.
  while IFS=$'\t' read -r id _ name _; do
    cut -f2 "$RESULTS_FILE" | grep -qxF -- "$id" ||
      printf 'not-resumed\t%s\t%s\tthe restart stopped before it: journalctl --user -u %s\n' "$id" "$name" "$WORK_UNIT"
  done <"$PLAN_FILE"
}

readonly usage="usage: restart.sh list | run [<id>:<status>...] | report"
for tool in jq tmux systemctl systemd-run; do
  command -v "$tool" >/dev/null || die "$tool is not installed"
done
case "${1:-}" in
  list) (($# == 1)) || die "$usage"; command_list ;;
  run) shift; command_run "$@" ;;
  report) (($# == 1)) || die "$usage"; command_report ;;
  work) shift; (($# >= 2)) || die "$usage"; command_work "$@" ;;
  *) die "$usage" ;;
esac
