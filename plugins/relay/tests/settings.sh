#!/usr/bin/env bash
# toolshed's settings reader (plugins/relay/scripts/config.sh): defaults with no file,
# the file's values, the environment over a preference but never over a limit, bad
# files refused, the modes plugin's copy identical, and every key in the README. Reads
# test files in a private folder, never ~/.config/toolshed/config.
#
#   plugins/relay/tests/settings.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

relay=$(dirname "$(realpath "$0")")/..
readonly config_script=$relay/scripts/config.sh
readonly modes_config_script=$relay/../modes/scripts/config.sh
readonly readme=$relay/../../README.md

sandbox=$(mktemp -d)
readonly sandbox
trap 'rm -rf -- "$sandbox"' EXIT
# The environment must not leak a setting into the checks.
while IFS= read -r name; do unset "$name"; done < <(compgen -e | grep '^TOOLSHED_' || true)

failures=0
# Run <command...>; check it exits <expected-code> and its output (stdout and stderr)
# holds <expected-text>.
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

# Print "<key>=<value>" for <key>, as load_settings reads it from <file>, with the
# environment's variables <name=value...> set.
settings_of() {
  local file=$1 key=${2:-OPENCODE_DEFAULT_MODEL}
  shift 2 || shift
  # shellcheck disable=SC2016 # expanded by the inner bash
  env "$@" bash -c 'set -euo pipefail; source "$1"; load_settings --file "$2" "$3"; echo "$3=${SETTINGS[$3]}"' \
    settings "$config_script" "$file" "$key"
}

# Write <line...> to test file <name>, mode 600; print its path.
write_file() {
  local file=$sandbox/$1
  shift
  printf '%s\n' "$@" >"$file"
  chmod 600 "$file"
  echo "$file"
}

missing=$sandbox/missing
check "no file: a preference's default" 0 "OPENCODE_DEFAULT_MODEL=google/gemini-4-neon" \
  settings_of "$missing" OPENCODE_DEFAULT_MODEL
check "no file: a limit's default" 0 "OPENCODE_AUTO_MAX_USD=2" \
  settings_of "$missing" OPENCODE_AUTO_MAX_USD
check "no file: a list's default" 0 "SPAWN_FIND_PRUNED_NAMES=.* node_modules go R target" \
  settings_of "$missing" SPAWN_FIND_PRUNED_NAMES
check "no file: a path's default, under \$HOME" 0 "SCRATCH_ROOT=$HOME/scratch" \
  settings_of "$missing" SCRATCH_ROOT
check "no file, no \$HOME: the keys that do not need it" 0 "OPENCODE_AUTO_MAX_USD=2" \
  settings_of "$missing" OPENCODE_AUTO_MAX_USD -u HOME

# shellcheck disable=SC2016 # the last value must never run
values=$(write_file values '# comment' '' '  # indented comment' \
  'OPENCODE_DEFAULT_MODEL=openrouter/vendor/model-1.5' 'OPENCODE_AUTO_MAX_USD=0' \
  'OPENCODE_AUTO_PROVIDER=anthropic' 'GO_DEVELOPMENT_BRANCH_NAMES=release/next staging' \
  'SCRATCH_ROOT=/srv/$(touch '"$sandbox"'/ran) `touch '"$sandbox"'/ran`')
check "file: a preference" 0 "OPENCODE_DEFAULT_MODEL=openrouter/vendor/model-1.5" \
  settings_of "$values" OPENCODE_DEFAULT_MODEL
check "file: a limit, 0 allowed" 0 "OPENCODE_AUTO_MAX_USD=0" \
  settings_of "$values" OPENCODE_AUTO_MAX_USD
check "file: a list" 0 "GO_DEVELOPMENT_BRANCH_NAMES=release/next staging" \
  settings_of "$values" GO_DEVELOPMENT_BRANCH_NAMES
check "file: a key it leaves out keeps its default" 0 "REVIVE_DEFAULT_DAYS=3" \
  settings_of "$values" REVIVE_DEFAULT_DAYS
check "file: a value is kept as written, never run" 0 \
  "SCRATCH_ROOT=/srv/\$(touch $sandbox/ran) \`touch $sandbox/ran\`" \
  settings_of "$values" SCRATCH_ROOT
check "file: nothing in a value ran" 0 "" test ! -e "$sandbox/ran"

check "environment: wins over the file for a preference" 0 \
  "OPENCODE_DEFAULT_MODEL=google/gemini-9" \
  settings_of "$values" OPENCODE_DEFAULT_MODEL TOOLSHED_OPENCODE_DEFAULT_MODEL=google/gemini-9
check "environment: sets a preference the file leaves out" 0 "REVIVE_DEFAULT_DAYS=7" \
  settings_of "$missing" REVIVE_DEFAULT_DAYS TOOLSHED_REVIVE_DEFAULT_DAYS=7
check "environment: a bad preference value is refused" 1 \
  "\$TOOLSHED_REVIVE_DEFAULT_DAYS: REVIVE_DEFAULT_DAYS is not of kind count" \
  settings_of "$missing" REVIVE_DEFAULT_DAYS TOOLSHED_REVIVE_DEFAULT_DAYS='3; touch x'
check "environment: ignored for a limit the file sets" 0 "OPENCODE_AUTO_MAX_USD=0" \
  settings_of "$values" OPENCODE_AUTO_MAX_USD TOOLSHED_OPENCODE_AUTO_MAX_USD=100
check "environment: ignored for a limit the file leaves out" 0 "OPENCODE_APPROVAL_MAX_USD=5" \
  settings_of "$values" OPENCODE_APPROVAL_MAX_USD TOOLSHED_OPENCODE_APPROVAL_MAX_USD=100
check "environment: a limit's variable draws a warning" 0 \
  "TOOLSHED_OPENCODE_AUTO_PROVIDER ignored: limits come only from $values" \
  settings_of "$values" OPENCODE_AUTO_PROVIDER TOOLSHED_OPENCODE_AUTO_PROVIDER=openai

check "refused: a line that is not KEY=value" 1 "$sandbox/garbage:2: not a KEY=value line" \
  settings_of "$(write_file garbage 'REVIVE_DEFAULT_DAYS=4' 'just words')"
check "refused: spaces around =" 1 "$sandbox/spaced:1: not a KEY=value line" \
  settings_of "$(write_file spaced 'REVIVE_DEFAULT_DAYS = 4')"
check "refused: an unknown key" 1 "$sandbox/unknown:1: unknown key REVIEW_MODEL" \
  settings_of "$(write_file unknown 'REVIEW_MODEL=neon')"
check "refused: a key set twice" 1 "$sandbox/twice:2: REVIVE_DEFAULT_DAYS is set twice" \
  settings_of "$(write_file twice 'REVIVE_DEFAULT_DAYS=4' 'REVIVE_DEFAULT_DAYS=5')"
check "refused: a quoted value" 1 "$sandbox/quoted:1: OPENCODE_AUTO_MAX_USD is not of kind usd" \
  settings_of "$(write_file quoted 'OPENCODE_AUTO_MAX_USD="3"')" OPENCODE_AUTO_MAX_USD
check "refused: a fractional limit" 1 "$sandbox/fraction:1: OPENCODE_APPROVAL_MAX_USD is not of kind usd" \
  settings_of "$(write_file fraction 'OPENCODE_APPROVAL_MAX_USD=2.5')" OPENCODE_APPROVAL_MAX_USD
check "refused: a USD limit with a leading zero (bash would read it in octal)" 1 \
  "$sandbox/octal:1: OPENCODE_AUTO_MAX_USD is not of kind usd" \
  settings_of "$(write_file octal 'OPENCODE_AUTO_MAX_USD=010')" OPENCODE_AUTO_MAX_USD
check "refused: a count past 9999" 1 "$sandbox/huge:1: OPENCODE_CHUNK_TIMEOUT_MINUTES is not of kind count" \
  settings_of "$(write_file huge 'OPENCODE_CHUNK_TIMEOUT_MINUTES=50000')" OPENCODE_CHUNK_TIMEOUT_MINUTES
check "refused: a relative path" 1 "$sandbox/relative:1: SCRATCH_ROOT is not of kind path" \
  settings_of "$(write_file relative 'SCRATCH_ROOT=~/scratch')" SCRATCH_ROOT
check "refused: a model without its provider" 1 "$sandbox/bare:1: OPENCODE_DEFAULT_MODEL is not of kind model" \
  settings_of "$(write_file bare 'OPENCODE_DEFAULT_MODEL=neon')" OPENCODE_DEFAULT_MODEL
check "refused: a branch name with a shell character" 1 \
  "$sandbox/branch:1: GO_DEVELOPMENT_BRANCH_NAMES is not of kind branches" \
  settings_of "$(write_file branch 'GO_DEVELOPMENT_BRANCH_NAMES=staging;rm')" GO_DEVELOPMENT_BRANCH_NAMES
writable=$(write_file writable 'REVIVE_DEFAULT_DAYS=4')
chmod 620 "$writable"
check "refused: a file its group can write" 1 "$writable and its folder must be yours" \
  settings_of "$writable"
mkdir -m 770 "$sandbox/shared"
printf 'REVIVE_DEFAULT_DAYS=4\n' >"$sandbox/shared/config"
chmod 600 "$sandbox/shared/config"
check "refused: a file in a folder its group can write" 1 "its folder must be yours and writable by you only" \
  settings_of "$sandbox/shared/config"
mkdir "$sandbox/folder"
check "refused: a folder in the file's place" 1 "$sandbox/folder is not a readable file" \
  settings_of "$sandbox/folder"

home=$(getent passwd "$(id -un)" | cut -d: -f6)
# shellcheck disable=SC2016 # expanded by the inner bash
check "path: from the user database, whatever \$HOME and \$XDG_CONFIG_HOME say" 0 \
  "$home/.config/toolshed/config" \
  env HOME="$sandbox" XDG_CONFIG_HOME="$sandbox" bash -c 'source "$1"; settings_file' path "$config_script"

bad_limit=$(write_file bad-limit 'OPENCODE_AUTO_MAX_USD=lots' 'REVIVE_DEFAULT_DAYS=4')
check "a bad value stops a script using its key" 1 "$bad_limit:1: OPENCODE_AUTO_MAX_USD is not of kind usd" \
  settings_of "$bad_limit" OPENCODE_AUTO_MAX_USD
check "a bad value leaves the other keys' scripts alone" 0 "REVIVE_DEFAULT_DAYS=4" \
  settings_of "$bad_limit" REVIVE_DEFAULT_DAYS
check "refused: a key the script asks for that does not exist" 1 "no setting named NO_SUCH_KEY" \
  settings_of "$missing" NO_SUCH_KEY

# Every key's row in the README: | `KEY` | kind | `default` | scope | (~ for $HOME).
# shellcheck source=SCRIPTDIR/../scripts/config.sh
source "$config_script"
for key in "${!SETTING_SPECS[@]}"; do
  read -r scope kind default <<<"${SETTING_SPECS[$key]}"
  check "README lists $key as in the reader" 0 "" \
    grep -qF "| \`$key\` | $kind | \`$default\` | $scope |" "$readme"
done
check "modes carries the same reader as relay" 0 "" cmp "$config_script" "$modes_config_script"

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
