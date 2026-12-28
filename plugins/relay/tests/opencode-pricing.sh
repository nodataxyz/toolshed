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
readonly priced=anthropic/claude-opus-5
# Check that $priced is refused when the download prints <catalog> and exits <code>.
check_refused() {
  local description=$1 catalog=$2 curl_code=$3
  check "$description" 1 'no price for' "$priced" \
    "PATH=$sandbox/faulty:$sandbox/live:$PATH" "CATALOG=$catalog" "CURL_CODE=$curl_code"
}

check "a listed model is priced" 3 'could cost up to [0-9.]*[1-9]' "$priced"
check "a model not in the catalog is refused" 1 'no price for' anthropic/no-such-model
check_refused "a failed download is refused" '' 22
check_refused "a catalog in another format is refused" '[{"info":{"id":"anthropic"}}]' 0
check_refused "a model without a price is refused" \
  '{"anthropic":{"models":{"claude-opus-5":{"limit":{"context":1000}}}}}' 0

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
