#!/usr/bin/env bash
# restart lists the sessions under the Remote Control services and no other, refuses a
# list that changed, restarts the services from a unit of its own, launched by a session
# that this restart ends, and resumes each conversation in tmux: the launcher last, told
# to report, those cut off mid-turn told to continue. Uses stand-in services, transient
# units of the user's systemd named after this run, a private tmux socket folder and HOME,
# and a stub claude: it never reaches the real services, the caller's sessions or Claude.
#
#   plugins/relay/tests/restart.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

restart_script=$(dirname "$(realpath "$0")")/../skills/restart/scripts/restart.sh
restart_script=$(realpath "$restart_script")
readonly restart_script
readonly service=relay-test-$$@one.service

sandbox=$(mktemp -d)
readonly sandbox
outside_pid=''
remove_sandbox() {
  systemctl --user stop "$service" 2>/dev/null || true
  if [[ -n $outside_pid ]]; then
    kill "$outside_pid" 2>/dev/null || true
    systemctl --user stop relay-restart.service 2>/dev/null || true # launched below, if it runs
  fi
  tmux kill-server 2>/dev/null || true
  rm -rf -- "$sandbox"
}
trap remove_sandbox EXIT

if systemctl --user --quiet is-active relay-restart.service; then
  echo "a real restart runs now: not tested" >&2
  exit 1
fi

unset TMUX TMUX_PANE # set inside tmux, they would point at the caller's server
export TMUX_TMPDIR=$sandbox/tmux HOME=$sandbox/home XDG_CONFIG_HOME=$sandbox/home/.config
export SHELL=/bin/bash PATH=$sandbox/bin:$PATH
export TOOLSHED_REMOTE_CONTROL_SERVICES="relay-test-$$@*"
readonly registry=$HOME/.claude/sessions projects=$HOME/.claude/projects
mkdir -p "$TMUX_TMPDIR" "$registry" "$projects" "$sandbox/bin" "$sandbox/shared"
git init -q "$sandbox/repo"
jq -n --arg folder "$sandbox" '{projects: {($folder): {hasTrustDialogAccepted: true}}}' >"$HOME/.claude.json"

readonly idle=00000000-0000-4000-8000-000000000001 busy=00000000-0000-4000-8000-000000000002
readonly caller=00000000-0000-4000-8000-000000000003 empty=00000000-0000-4000-8000-000000000004
readonly background=00000000-0000-4000-8000-000000000006
readonly outside=00000000-0000-4000-8000-000000000005

# A stub claude. "agents --json": the registered sessions that run. "remote-control": a
# server, which starts its sessions the first time only, as the real one does not bring
# them back. "session <id> <name> <status>": one of them; it runs $HOME/launch when it
# appears, if it is the caller. Else: a session spawn starts; it records its arguments.
cat >"$sandbox/bin/claude" <<'STUB'
#!/bin/bash
register() {
  jq -n --argjson pid $$ --arg id "$1" --arg name "$2" --arg status "$3" --arg cwd "$PWD" --arg pane "${TMUX_PANE:+x:@0.$TMUX_PANE}" \
    '{pid: $pid, sessionId: $id, name: $name, cwd: $cwd, kind: (if $name == "background" then $name else "interactive" end), status: $status, tmux: $pane, bridgeSessionId: "session_stub"}' \
    >"$HOME/.claude/sessions/$$.new" && mv "$HOME/.claude/sessions/$$.new" "$HOME/.claude/sessions/$$.json"
}
case "$1" in
  agents)
    for file in "$HOME"/.claude/sessions/*.json; do
      if [[ -e $file && -d /proc/$(basename "$file" .json) ]]; then cat "$file"; fi
    done | jq -s . ;;
  remote-control)
    if [[ ! -e $HOME/served ]]; then
      touch "$HOME/served"
      while read -r id name status folder; do (cd "$folder" && exec claude session "$id" "$name" "$status") & done <"$HOME/sessions"
    fi
    exec sleep 300 ;;
  session)
    register "$2" "$3" "$4"
    if [[ $3 == caller ]]; then
      until [[ -e $HOME/launch ]]; do sleep 0.1; done
      bash "$HOME/launch" >"$HOME/launch-output" 2>&1
    fi
    exec sleep 300 ;;
  *)
    printf '%s\n' "$PWD $*" >>"$HOME/started"
    while (($# > 0)); do [[ $1 == --resume ]] && id=$2; [[ $1 == --remote-control ]] && name=$2; shift; done
    register "$id" "$name" idle
    echo 'remote-control is active'
    echo "URL: https://claude.ai/code/session_shown_by_the_conversation"
    exec sleep 300 ;;
esac
STUB
chmod +x "$sandbox/bin/claude"

# Two sessions share a folder, as two in ~/ops do.
readonly entry=$projects/${sandbox//[^A-Za-z0-9]/-}-shared
mkdir "$entry"
for id in "$idle" "$busy" "$caller"; do
  printf '{"type":"user","cwd":"%s"}\n' "$sandbox/shared" >"$entry/$id.jsonl"
done
cat >"$HOME/sessions" <<SESSIONS
$idle $(id -un)@$(hostname -s)-idle_one idle .
$busy busy busy .
$caller caller busy .
$empty empty idle ../repo
$background background idle .
SESSIONS

failures=0
# Run <command...>; check it exits <expected-code> and its output holds <expected-text>.
check() {
  local description=$1 expected_code=$2 expected_text=$3 output code=0
  shift 3
  output=$("$@" 2>&1 </dev/null) || code=$?
  if [[ $code == "$expected_code" && $output == *"$expected_text"* ]]; then
    echo "ok   $description"
  else
    echo "FAIL $description (exit $code, expected $expected_code)"$'\n'"$output" | sed '2,$s/^/     /'
    failures=$((failures + 1))
  fi
}

# Wait up to 60 s for <command...> to succeed.
wait_for() {
  for _ in {1..300}; do
    if "$@" &>/dev/null; then return; fi
    sleep 0.2
  done
  echo "timed out: $*" >&2
  return 1
}

registered() { (($(claude agents --json | jq length) == $1)); }

if tmux list-sessions &>/dev/null; then
  echo "a tmux server already answers on $TMUX_TMPDIR: not a clean sandbox" >&2
  exit 1
fi

check "list: no service runs" 1 "no Remote Control service runs" "$restart_script" list
check "report: before any restart" 1 "no restart has run" "$restart_script" report

systemd-run --user --quiet --collect --unit="$service" --setenv=HOME --setenv=PATH \
  --setenv=TMUX_TMPDIR --setenv=SHELL --setenv=TOOLSHED_REMOTE_CONTROL_SERVICES \
  --working-directory="$sandbox/shared" -- "$sandbox/bin/claude" remote-control
(cd "$sandbox" && exec claude session "$outside" outside idle) &
outside_pid=$!
wait_for registered 6
main_pid=$(systemctl --user show -p MainPID --value "$service")

check "list: the service" 0 $'service\t'"$service" "$restart_script" list
check "list: a session under it" 0 $'session\t'"$busy:busy"$'\tbusy\t'"$service"$'\t'"$sandbox/shared"$'\t-\t-' \
  "$restart_script" list
check "list: one without a conversation" 0 "$sandbox/repo"$'\t-\tno-conversation' "$restart_script" list
mkdir "$projects/${sandbox//[^A-Za-z0-9]/-}-repo"
printf '{"type":"user","cwd":"%s"}\n' "$sandbox/repo" >"$projects/${sandbox//[^A-Za-z0-9]/-}-repo/$empty.jsonl"
check "list: one in a git repository no terminal opened" 0 "$sandbox/repo"$'\t-\tuntrusted' "$restart_script" list
rm "$projects/${sandbox//[^A-Za-z0-9]/-}-repo/$empty.jsonl"
check "list: a background session" 0 $'other\tbackground\tbackground\t'"$service" "$restart_script" list
check "list: no session outside it" 0 4 bash -c "'$restart_script' list | grep -c ^session"
check "run: malformed session" 1 "not a session as list prints it" "$restart_script" run "$idle"
check "run: a session not approved" 1 "caller was not on it" "$restart_script" run "$idle:idle" "$busy:busy" "$empty:idle"
check "run: a session now busy" 1 "busy is now busy" "$restart_script" run "$idle:idle" "$busy:idle" "$caller:busy" "$empty:idle"
check "nothing restarted so far" 0 "$main_pid" systemctl --user show -p MainPID --value "$service"

# An earlier restart's files, which the report must not show.
mkdir -p "$HOME/.local/state/toolshed"
printf 'resumed\tearlier-run\t-\t-\n' | tee "$HOME/.local/state/toolshed/restart-plan.tsv" >"$HOME/.local/state/toolshed/restart-results.tsv"

# The session under the service launches it, and ends with it.
echo "exec '$restart_script' run $idle:idle $busy:busy $caller:idle $empty:idle" >"$HOME/launch.new"
mv "$HOME/launch.new" "$HOME/launch"
wait_for grep -q "$idle" "$HOME/.local/state/toolshed/restart-results.tsv"
report=$("$restart_script" report) || true
readonly report

check "the results are this restart's" 1 '' grep earlier-run "$HOME/.local/state/toolshed/restart-results.tsv"
check "the service restarted" 0 $'restarted\t-\t'"$service" echo "$report"
check "its process is a new one" 0 yes bash -c "[[ \$(systemctl --user show -p MainPID --value '$service') != '$main_pid' ]] && echo yes"
check "an idle session resumed, without the name's prefix" 0 \
  "was idle; tmux attach -t idle_one; https://claude.ai/code/session_stub" echo "$report"
check "a session without conversation reported" 0 $'not-resumed\t'"$empty"$'\tempty\tit had no conversation' echo "$report"
check "the launcher resumed too" 0 $'resumed\t'"$caller" echo "$report"
check "an idle session gets no message" 0 "--resume $idle"$'\n' cat "$HOME/started"
check "one cut off is told to continue" 0 "--resume $busy A restart of the Remote Control services interrupted you" cat "$HOME/started"
check "the launcher, last, is told to report" 0 "--resume $caller /relay:restart report" tail -n 1 "$HOME/started"
check "each resumed in its folder" 0 3 grep -c "^$sandbox/shared --remote-control" "$HOME/started"
check "they run in tmux" 0 $'busy\ncaller\nidle_one' tmux list-sessions -F '#{session_name}'
check "no session is left under the service" 0 0 bash -c "'$restart_script' list | grep -c ^session || true"
check "a session outside the service still runs" 0 '' kill -0 "$outside_pid"

# The work died after its plan: the report says which sessions were not resumed.
sed -i "/$busy/d" "$HOME/.local/state/toolshed/restart-results.tsv"
check "report: a session with no result" 0 $'not-resumed\t'"$busy"$'\tbusy\tthe restart stopped' "$restart_script" report

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
