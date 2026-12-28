#!/usr/bin/env bash
# relay's opencode.sh prices a model from the live catalog, and refuses one it cannot
# price. Downloads the catalog; sends no prompt: a stub stands in for opencode.
#
#   plugins/relay/tests/opencode-pricing.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

script=$(dirname "$(realpath "$0")")/../skills/opencode/scripts/opencode.sh
readonly script
sandbox=$(mktemp -d)
readonly sandbox
trap 'rm -rf -- "$sandbox"' EXIT

mkdir "$sandbox/live" "$sandbox/faulty"
# Records any run, so the checks can tell that nothing was sent.
printf '#!/bin/sh\ntouch "%s/sent"\nexit 1\n' "$sandbox" >"$sandbox/live/opencode"
# Stands in for the download: prints $CATALOG, exits $CURL_CODE.
# shellcheck disable=SC2016 # expanded by the stub
printf '#!/bin/sh\nprintf "%%s" "$CATALOG"\nexit "$CURL_CODE"\n' >"$sandbox/faulty/curl"
chmod +x "$sandbox/live/opencode" "$sandbox/faulty/curl"

failures=0
# Ask <model> with the environment <name=value...>; check that it exits
# <expected-code>, its output matches <expected-pattern>, and nothing was sent.
check() {
  local description=$1 expected_code=$2 expected_pattern=$3 model=$4 output code=0
  shift 4
  output=$(env "PATH=$sandbox/live:$PATH" "$@" "$script" ask "$sandbox" "$model" <<<hello 2>&1) || code=$?
  if [[ $code == "$expected_code" && $output =~ $expected_pattern && ! -e $sandbox/sent ]]; then
    echo "ok   $description"
  else
    echo "FAIL $description (exit $code, expected $expected_code)"$'\n'"$output" | sed '2,$s/^/     /'
    failures=$((failures + 1))
  fi
  rm -f "$sandbox/sent"
}

# A provider the policy does not auto-approve: the script stops after pricing it.
# shellcheck source=SCRIPTDIR/../scripts/config.sh
source "$(dirname "$script")/../../../scripts/config.sh"
load_settings OPENCODE_AUTO_PROVIDER
priced=anthropic/claude-opus-5
[[ ${SETTINGS[OPENCODE_AUTO_PROVIDER]} != anthropic ]] || priced=google/gemini-4-neon
readonly priced provider=${priced%%/*} id=${priced#*/}

# Print a catalog holding only $priced, with <cost> as its cost.
catalog_with() { printf '{"%s":{"models":{"%s":{"cost":%s,"limit":{"context":1000}}}}}' "$provider" "$id" "$1"; }
readonly plain_cost='{"text":{"input":{"price":1},"output":{"price":10}}}'
readonly tiered_cost='{"text":{"input":{"price":1},"output":{"price":10}},"multipliers":[
  {"when":{"service_tier":{"equals":"ultrafast"},"date":{"gte":"2027-03-01"}},"factor":{"text":6}},
  {"when":{"not":{"region":{"equals":"global"}}},"factor":{"text":2}}]}'
# As check, for $priced, when the download prints <catalog> and exits <curl-code>.
check_download() {
  local description=$1 expected_code=$2 expected_pattern=$3 catalog=$4 curl_code=$5
  check "$description" "$expected_code" "$expected_pattern" "$priced" \
    "PATH=$sandbox/faulty:$sandbox/live:$PATH" "CATALOG=$catalog" "CURL_CODE=$curl_code"
}

check "a listed model is priced" 3 'could cost up to [0-9.]*[1-9]' "$priced"
check "a model not in the catalog is refused" 1 'no price for' "$provider/no-such-model"
check_download "a failed download is refused" 1 'no price for' "$(catalog_with "$plain_cost")" 22
check_download "a catalog in another format is refused" 1 'no price for' '[{"info":{"id":"anthropic"}}]' 0
check_download "a model without a price is refused" 1 'no price for' "$(catalog_with '{}')" 0
# 2 steps * (4002 input tokens * 1 + 32768 output tokens * 10) / 1e6, times the region's 2.
check_download "a region surcharge counts, a dated service tier does not" 3 'cost up to 1\.32' \
  "$(catalog_with "$tiered_cost")" 0

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
