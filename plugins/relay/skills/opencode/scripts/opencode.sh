#!/usr/bin/env bash
# shellcheck disable=SC2016 # the single-quoted $names are jq variables
# Find opencode models and send them read-only prompts.
#
# Usage:
#   opencode.sh models <dir> [<word>...]
#     Print the model ids (provider/model) containing every word, case-insensitive.
#   opencode.sh default <dir>
#     Print the default model id, if opencode lists it.
#   opencode.sh ask [--approved[=<n>]] <dir> <model> [<session>] < prompt
#     Send the prompt on stdin, print the reply, then
#     `session=<id> cost=<usd> total=<usd> limit=<usd>`: this call's cost, the
#     session's total, and the limit on that total, set by the policy below from n,
#     the times the user approved this session (--approved alone is 1). A call that
#     could pass its limit sends nothing more and exits 3, with the trailer if it
#     stopped mid-run.
# <dir> is the folder opencode runs in: the repository the model can read; its
# opencode config is ignored. Prompts run in a private opencode server
# (`--standalone`) with this script's own agent, which can only glob, grep and read
# files, never .env files.
# Exit codes: 0 done, 1 no model matches, the cost cannot be bounded (no price or no
# session cost), or opencode failed, 2 a required tool missing, 3 needs the user's
# approval (the message says why), 64 usage.
set -euo pipefail

# The policy, from toolshed's settings, in whole USD for a session's total:
# - DEFAULT_MODEL: the model used when none is named;
# - without approval, only AUTO_PROVIDER's models run, up to AUTO_MAX_USD;
# - with n approvals, any model with a price runs, up to n * APPROVAL_MAX_USD.
# shellcheck source=SCRIPTDIR/../../../scripts/config.sh
source "$(dirname "$(realpath "$0")")/../../../scripts/config.sh"
load_settings OPENCODE_DEFAULT_MODEL OPENCODE_AUTO_PROVIDER OPENCODE_AUTO_MAX_USD \
  OPENCODE_APPROVAL_MAX_USD OPENCODE_CHUNK_TIMEOUT_MINUTES
readonly DEFAULT_MODEL=${SETTINGS[OPENCODE_DEFAULT_MODEL]}
readonly AUTO_PROVIDER=${SETTINGS[OPENCODE_AUTO_PROVIDER]}
readonly AUTO_MAX_USD=${SETTINGS[OPENCODE_AUTO_MAX_USD]}
readonly APPROVAL_MAX_USD=${SETTINGS[OPENCODE_APPROVAL_MAX_USD]}

# opencode has no cost cap, so this script bounds each step before it is sent:
# output capped at STEP_OUTPUT_TOKENS (reasoning included; opencode continues a
# truncated reply in a new step), input counted from the previous step's tokens and
# the tool output it read (CHARS_PER_TOKEN is conservative: text averages about 4),
# or for the first step from the session's last step or opencode's system prompt and
# tool definitions, plus the prompt. All at the model's highest price tier, uncached.
# opencode sends a step as soon as the previous one ends, before this script can stop
# it, so each check keeps room for two steps: the one already sent and the next.
# The run stops as soon as those could take the session's total over its limit. Not
# counted in this call: opencode's session title, a call of a few tokens to a small
# model (it is in the session's total for the next call).
readonly STEP_OUTPUT_TOKENS=32768
readonly CHARS_PER_TOKEN=3
readonly SYSTEM_PROMPT_TOKENS=4000

# The agent is defined here, not borrowed: opencode's `plan` preset allows bash
# and web fetches, and a project config could redefine it. It cannot read images or
# PDFs either: they reach the model as attachments, which the bound does not count.
readonly AGENT=relay-readonly
readonly AGENT_CONFIG='{"agent":{"relay-readonly":{
  "description":"Read-only agent for prompts relayed from Claude Code.",
  "mode":"primary",
  "permission":{"*":"deny","glob":"allow","grep":"allow",
                "read":{"*":"allow","*.env":"deny","*.env.*":"deny",
                        "*.png":"deny","*.jpg":"deny","*.jpeg":"deny","*.gif":"deny",
                        "*.webp":"deny","*.bmp":"deny","*.pdf":"deny"}}}}}'

fail() { echo "opencode.sh: $1" >&2; exit "${2:-1}"; }
usage() { echo "usage: opencode.sh models <dir> [<word>...] | default <dir> | ask [--approved[=<n>]] <dir> <model> [<session>] < prompt" >&2; exit 64; }

# opencode's installer puts it in ~/.opencode/bin, which non-login shells may not have.
PATH=$PATH:$HOME/.opencode/bin
for tool in opencode jq curl; do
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

# A reviewed folder's opencode config could set prices to 0 (opencode then reports
# a cost of 0) or redirect a provider, so no command loads it.
export OPENCODE_DISABLE_PROJECT_CONFIG=1

# Print {input, output, context} for a model: its highest price, in USD per million
# tokens, and its context size. `opencode models` prints no prices, so this downloads
# the catalog opencode takes them from (about 1 MB). Not the copy in opencode's
# database: its key and format change between releases, and it leaves out some
# surcharges. The highest price is the largest of the base price, the context tiers, cache writes and
# reasoning, times the largest multiplier above 1 (time of day, region), leaving out
# tiers and multipliers that need an option this script never sets (service_tier,
# batch), alone or with other conditions. A model missing from the catalog, a failed download, or a
# catalog in another format, prints no price and fails. Price overrides in the user's
# opencode config, or another catalog set in OPENCODE_MODELS_URL or
# OPENCODE_MODELS_PATH, are not read: the bound would then use this catalog's prices.
readonly CATALOG_URL='https://models.opencode.ai/experimental/v2.0/api.json?type=chat'
readonly PRICING_FILTER='
  def is_opt_in: .when | type == "object" and (has("service_tier") or has("batch"));
  def highest_price: [., (.overrides[]? | select(is_opt_in | not))
    | .price, .reasoning, (.cache | ..) | numbers] | max;
  .[$provider].models[$id]
  | ([.cost.multipliers[]? | select(is_opt_in | not) | .factor | .. | numbers] + [1] | max) as $factor
  | {input: (.cost.text.input | highest_price), output: (.cost.text.output | highest_price),
     context: .limit.context}
  | select(.input and .output and .context)
  | .input *= $factor | .output *= $factor'
model_pricing() {
  local model=$1
  curl -fsS --compressed --max-time 60 "$CATALOG_URL" \
    | jq -ce --arg provider "${model%%/*}" --arg id "${model#*/}" "$PRICING_FILTER"
}

# The cost bound, shared by the check before sending and the one during the run.
readonly COST_DEFS='
  def context_tokens: .input + .output + .reasoning + .cache.read + .cache.write;
  def to_tokens: . / $chars_per_token | ceil;
  def step_cost_bound($input_tokens):
    ($input_tokens * $pricing.input + $output_tokens * $pricing.output) / 1000000;
  def two_steps_bound($input_tokens): 2 * step_cost_bound($input_tokens);
  def passes_limit($cost): $earlier + $cost > $limit;'

# jq with the bound's arguments: the model's $pricing, the session's $limit and its
# cost before this call ($earlier), and the policy. check_policy sets them.
earlier=0
run_jq() {
  jq --argjson pricing "$pricing" --argjson limit "$limit" --argjson earlier "$earlier" \
    --argjson output_tokens "$STEP_OUTPUT_TOKENS" --argjson chars_per_token "$CHARS_PER_TOKEN" \
    "$@"
}

# Check that the first steps of a call fit its limit; set $pricing, $limit and
# $earlier. $approvals is 0 for an unapproved call.
check_policy() {
  local model=$1 session=$2 prompt_chars=$3 approvals=$4 resent=$SYSTEM_PROMPT_TOKENS session_costs first_steps
  pricing=$(model_pricing "$model") \
    || fail "no price for $model from opencode's models catalog ($CATALOG_URL), so its cost cannot be bounded"
  limit=$((approvals > 0 ? approvals * APPROVAL_MAX_USD : AUTO_MAX_USD))
  if [[ -n $session ]]; then
    # A follow-up resends the session's largest context and spends from its total. A
    # step cut off by a stop or an error is billed but has no cost: count its bound.
    session_costs=$(opencode session export --standalone "$session" 2>/dev/null \
      | run_jq -er --argjson resent "$resent" "$COST_DEFS"'
          (.info.cost | numbers) as $cost
          | [.messages[] | .info // .] as $messages
          | ([$messages[] | .tokens // empty | context_tokens] | max // $resent) as $context
          | [$messages[] | select(.finish == "error" and (.cost // 0) == 0)] | length
          | [$context, $cost + . * step_cost_bound($context)] | @tsv') \
      || fail "no cost or token count for session $session, so its cost cannot be bounded"
    read -r resent earlier <<<"$session_costs"
  fi
  first_steps=$(run_jq -n --argjson resent "$resent" --argjson prompt_chars "$prompt_chars" \
    "$COST_DEFS"' two_steps_bound($resent + ($prompt_chars | to_tokens))') \
    || fail "could not compute the cost bound"
  ((approvals > 0)) || [[ ${model%%/*} == "$AUTO_PROVIDER" ]] \
    || fail "needs approval: only $AUTO_PROVIDER models run without approval; its first two steps could cost up to $first_steps USD" 3
  run_jq -en --argjson cost "$first_steps" "$COST_DEFS"' passes_limit($cost) | not' >/dev/null \
    || fail "needs approval: the session has cost $earlier USD and its first two steps could cost up to $first_steps USD, past the $limit USD limit" 3
}

# A reasoning model on a long review can think for half an hour before its first byte,
# so there is no deadline for the reply to start (opencode's is 5 minutes): a provider
# failure still comes back as an error at once. Streamed chunks may be
# CHUNK_TIMEOUT_MINUTES apart, a setting (opencode's limit is 15 minutes, and takes no
# "none").
readonly CHUNK_TIMEOUT_MINUTES=${SETTINGS[OPENCODE_CHUNK_TIMEOUT_MINUTES]}

# Print a run's opencode config: the agent, the timeouts and the output cap.
run_config() {
  local model=$1
  run_jq -c --arg provider "${model%%/*}" --arg id "${model#*/}" \
    --argjson chunk_ms $((CHUNK_TIMEOUT_MINUTES * 60000)) '
    . * {provider: {($provider): {options: {headerTimeout: false, chunkTimeout: $chunk_ms},
      models: {($id): {limit: {context: $pricing.context, output: $output_tokens}}}}}}' \
    <<<"$AGENT_CONFIG"
}

# Reads opencode's JSON events; prints the reply, then the trailer. Exits 3 as soon
# as the step being sent (after tool calls or a truncated reply) could take the
# session's total over the limit.
readonly EVENTS_FILTER='
  def trailer: "session=\(.session) cost=\(.spent) total=\($earlier + .spent) limit=\($limit)";
  reduce inputs as $event ({spent: 0, text: [], tool_chars: 0, session: null};
    .session //= $event.sessionID
    | if $event.type == "error" then
        "opencode.sh: \($event.error.message)\n" | halt_error(1)
      elif $event.type == "text" then .text += [$event.part.text]
      elif $event.type == "tool_use" then
        .tool_chars += ($event.part.state.output // "" | length)
      elif $event.type == "step_finish" then
        .spent += $event.part.cost
        | if $event.part.reason | IN("tool-calls", "length") then
            two_steps_bound(($event.part.tokens | context_tokens) + (.tool_chars | to_tokens)) as $next
            | if passes_limit(.spent + $next) then
                "opencode.sh: needs approval: stopped at \($earlier + .spent) USD for the session, as the next two steps could cost up to \($next) USD, past the \($limit) USD limit\n\(trailer)\n"
                | halt_error(3)
              end
          end
        | .tool_chars = 0
      end)
  | (.text | join("\n") | if . == "" then "opencode.sh: no reply\n" | halt_error(1) end),
    trailer'

ask() {
  local approvals=$1 model=$2 session=${3:-} prompt config opencode_pid status=0
  local args=(run --standalone --agent "$AGENT" --archived --format json -m "$model")
  [[ -n $session ]] && args+=(-s "$session")
  prompt=$(cat)
  check_policy "$model" "$session" "${#prompt}" "$approvals"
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

approvals=0
if [[ ${1:-} == ask && ${2:-} == --approved* ]]; then
  [[ $2 =~ ^--approved(=([1-9][0-9]*))?$ ]] || usage
  approvals=${BASH_REMATCH[2]:-1}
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
  ask) (($# == 1 || $# == 2)) || usage; ask "$approvals" "$@" ;;
  *) usage ;;
esac
