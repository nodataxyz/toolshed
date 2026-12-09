#!/usr/bin/env bash
# shellcheck disable=SC2016 # the single-quoted $names are jq variables
# Find opencode models and send them read-only prompts.
#
# Usage:
#   opencode.sh models <dir> [<word>...]
#     Print the model ids (provider/model) containing every word, case-insensitive.
#   opencode.sh default <dir>
#     Print the default model id, if opencode lists it.
#   opencode.sh ask [--approved] <dir> <model> [<session>] < prompt
#     Send the prompt on stdin, print the reply, then `session=<id> cost=<usd>`.
#     Without --approved (the user has not approved the call), it runs only within
#     the auto-approval policy below, without <dir>'s opencode config, and the trailer
#     adds `limit=<usd>`; otherwise it sends nothing more and exits 3, with the
#     trailer if it stopped mid-run.
# <dir> is the folder opencode runs in: the repository the model can read, and the
# project config that may add providers. Prompts run in a private opencode server
# with this script's own agent, which can only glob, grep and read files, never
# .env files.
# Exit codes: 0 done, 1 no model matches or opencode failed, 2 opencode or jq
# missing, 3 needs the user's approval (the message says why), 64 usage.
set -euo pipefail

# The policy, in one place: the model used when none is named, and the calls that
# need no approval: this provider's models, kept at or under this many USD a call.
readonly DEFAULT_MODEL=google/gemini-4-neon
readonly AUTO_PROVIDER=google
readonly AUTO_MAX_USD=2

# opencode has no cost cap, so an unapproved call bounds each step before it is sent:
# output capped at AUTO_STEP_OUTPUT_TOKENS (reasoning included; opencode continues a
# truncated reply in a new step), input counted from the previous step's tokens and
# the tool output it read (CHARS_PER_TOKEN is conservative: text averages about 4),
# or for the first step from the session's last step or opencode's system prompt and
# tool definitions, plus the prompt. All at the model's highest price tier, uncached.
# opencode sends a step as soon as the previous one ends, before this script can stop
# it, so each check keeps room for two steps: the one already sent and the next.
# The run stops as soon as those could take the total over AUTO_MAX_USD. Not counted:
# opencode's session title, a call of a few tokens to a small model.
readonly AUTO_STEP_OUTPUT_TOKENS=32768
readonly CHARS_PER_TOKEN=3
readonly SYSTEM_PROMPT_TOKENS=4000

# The agent is defined here, not borrowed: opencode's `plan` preset allows bash
# and web fetches, and a project config could redefine it.
readonly AGENT=relay-readonly
readonly AGENT_CONFIG='{"agent":{"relay-readonly":{
  "description":"Read-only agent for prompts relayed from Claude Code.",
  "mode":"primary",
  "permission":{"*":"deny","glob":"allow","grep":"allow",
                "read":{"*":"allow","*.env":"deny","*.env.*":"deny"}}}}}'

fail() { echo "opencode.sh: $1" >&2; exit "${2:-1}"; }
usage() { echo "usage: opencode.sh models <dir> [<word>...] | default <dir> | ask [--approved] <dir> <model> [<session>] < prompt" >&2; exit 64; }

# opencode's installer puts it in ~/.opencode/bin, which non-login shells may not have.
PATH=$PATH:$HOME/.opencode/bin
for tool in opencode jq; do
  command -v "$tool" >/dev/null || { echo "$tool is not installed (see toolshed's README)" >&2; exit 2; }
done

list_models() {
  local all matches word
  all=$(opencode models --standalone) || fail "could not list models"
  matches=$all
  for word in "$@"; do
    matches=$(grep -iF -- "$word" <<<"$matches" || true)
  done
  [[ -n $matches ]] || fail "no model matches: $*. Available:"$'\n'"$all"
  echo "$matches"
}

print_default_model() {
  local models
  models=$(list_models)
  grep -qxF -- "$DEFAULT_MODEL" <<<"$models" || fail "the default model $DEFAULT_MODEL is not available"
  echo "$DEFAULT_MODEL"
}

# Print {input, output, context} for a model: its highest price tier, in USD per
# million tokens, and its context size. `opencode models` prints no prices, so this
# asks opencode's background service, retrying while it loads the models (a private
# server would answer before it has loaded them). It asks at the service's default
# location, not <dir>: a project config there could set prices.
model_pricing() {
  local model=$1 attempt models
  for attempt in 1 2 3 4 5; do
    models=$(opencode api GET /api/model 2>/dev/null) || models=
    if jq -e '.data | length > 0' <<<"$models" >/dev/null 2>&1; then
      jq -ce --arg provider "${model%%/*}" --arg id "${model#*/}" '
        first(.data[] | select(.providerID == $provider and .id == $id and (.cost | length) > 0))
        | {input: (.cost | map(.input) | max), output: (.cost | map(.output) | max),
           context: .limit.context}' <<<"$models"
      return
    fi
    ((attempt < 5)) && sleep 1
  done
  return 1
}

# The cost bound, shared by the check before sending and the one during the run.
readonly COST_DEFS='
  def context_tokens: .input + .output + .reasoning + .cache.read + .cache.write;
  def to_tokens: . / $chars_per_token | ceil;
  def step_cost_bound($input_tokens):
    ($input_tokens * $pricing.input + $output_tokens * $pricing.output) / 1000000;
  def two_steps_bound($input_tokens): 2 * step_cost_bound($input_tokens);'

# jq with the bound's arguments: $pricing (null for an approved call) and the policy.
pricing=null
run_jq() {
  jq --argjson pricing "$pricing" --argjson budget "$AUTO_MAX_USD" \
    --argjson output_tokens "$AUTO_STEP_OUTPUT_TOKENS" --argjson chars_per_token "$CHARS_PER_TOKEN" \
    "$@"
}

# Check that the first step of an unapproved call fits the policy; set $pricing.
check_policy() {
  local model=$1 session=$2 prompt_chars=$3 resent first_steps
  pricing=$(model_pricing "$model") || fail "needs approval: opencode gives no price for $model" 3
  resent=$SYSTEM_PROMPT_TOKENS
  if [[ -n $session ]]; then
    resent=$(opencode session export --standalone "$session" 2>/dev/null \
      | run_jq -e "$COST_DEFS"' [.messages[] | .info // . | .tokens // empty | context_tokens] | max') \
      || fail "needs approval: no token count for session $session" 3
  fi
  first_steps=$(run_jq -n --argjson resent "$resent" --argjson prompt_chars "$prompt_chars" \
    "$COST_DEFS"' two_steps_bound($resent + ($prompt_chars | to_tokens))') \
    || fail "could not compute the cost bound"
  [[ ${model%%/*} == "$AUTO_PROVIDER" ]] \
    || fail "needs approval: only $AUTO_PROVIDER models run without approval; its first two steps could cost up to $first_steps USD" 3
  run_jq -en --argjson cost "$first_steps" '$cost <= $budget' >/dev/null \
    || fail "needs approval: its first two steps could cost up to $first_steps USD, past the $AUTO_MAX_USD USD limit" 3
}

# A reasoning model on a long review can think for half an hour before its first byte,
# so there is no deadline for the reply to start (opencode's is 5 minutes): a provider
# failure still comes back as an error at once. Streamed chunks may be 2 hours apart
# (opencode's limit is 15 minutes, and takes no "none").
readonly CHUNK_TIMEOUT_MINUTES=120

# Print a run's opencode config: the agent, the timeouts and, for an unapproved call,
# the output cap.
run_config() {
  local model=$1
  run_jq -c --arg provider "${model%%/*}" --arg id "${model#*/}" \
    --argjson chunk_ms $((CHUNK_TIMEOUT_MINUTES * 60000)) '
    . * {provider: {($provider): {options: {headerTimeout: false, chunkTimeout: $chunk_ms}}}}
    | if $pricing then
        . * {provider: {($provider): {models: {($id): {limit:
          {context: $pricing.context, output: $output_tokens}}}}}}
      end' <<<"$AGENT_CONFIG"
}

# Reads opencode's JSON events; prints the reply, then the trailer. For an unapproved
# call, exits 3 as soon as the step being sent (after tool calls or a truncated
# reply) could take the total over the limit.
readonly EVENTS_FILTER='
  def trailer: "session=\(.session) cost=\(.spent)\(if $pricing then " limit=\($budget)" else "" end)";
  reduce inputs as $event ({spent: 0, text: [], tool_chars: 0, session: null};
    .session //= $event.sessionID
    | if $event.type == "error" then
        "opencode.sh: \($event.error.message)\n" | halt_error(1)
      elif $event.type == "text" then .text += [$event.part.text]
      elif $event.type == "tool_use" then
        .tool_chars += ($event.part.state.output // "" | length)
      elif $event.type == "step_finish" then
        .spent += $event.part.cost
        | if $pricing and ($event.part.reason | IN("tool-calls", "length")) then
            two_steps_bound(($event.part.tokens | context_tokens) + (.tool_chars | to_tokens)) as $next
            | if .spent + $next > $budget then
                "opencode.sh: needs approval: stopped at \(.spent) USD, as the next two steps could cost up to \($next) USD, past the \($budget) USD limit\n\(trailer)\n"
                | halt_error(3)
              end
          end
        | .tool_chars = 0
      end)
  | (.text | join("\n") | if . == "" then "opencode.sh: no reply\n" | halt_error(1) end),
    trailer'

ask() {
  local is_approved=$1 model=$2 session=${3:-} prompt config opencode_pid status=0
  local args=(run --standalone --agent "$AGENT" --archived --format json -m "$model")
  [[ -n $session ]] && args+=(-s "$session")
  prompt=$(cat)
  if [[ $is_approved != true ]]; then
    check_policy "$model" "$session" "${#prompt}"
    # A project config in <dir> could change the prices or the provider's endpoint.
    export OPENCODE_DISABLE_PROJECT_CONFIG=1
  fi
  config=$(run_config "$model") || fail "could not build the opencode config"

  # A stop kills opencode at once: the next step is already on its way.
  run_jq -nr "$COST_DEFS $EVENTS_FILTER" \
    < <(OPENCODE_CONFIG_CONTENT=$config exec opencode "${args[@]}" <<<"$prompt") \
    || status=$?
  opencode_pid=$!
  if ((status != 0)); then
    kill "$opencode_pid" 2>/dev/null || true
    exit "$status"
  fi
  wait "$opencode_pid" || fail "opencode exited with status $?"
}

is_approved=false
if [[ ${1:-} == ask && ${2:-} == --approved ]]; then
  is_approved=true
  set -- ask "${@:3}"
fi
(($# >= 2)) || usage
command=$1 dir=$2
shift 2
[[ -d $dir ]] || fail "no such folder: $dir"
cd "$dir"
case $command in
  models) list_models "$@" ;;
  default) (($# == 0)) || usage; print_default_model ;;
  ask) (($# == 1 || $# == 2)) || usage; ask "$is_approved" "$@" ;;
  *) usage ;;
esac
