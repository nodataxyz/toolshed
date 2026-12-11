#!/usr/bin/env bash
# waiting.py lists the open You items of managed TODO.md files, folded onto one line,
# and its three pull request sections; it reads stores beside the clones and in folio's
# layout by role. Runs against a private HOME holding notebook stores; GitHub is read
# for real through the caller's gh login (GH_CONFIG_DIR), and an unreadable GitHub must
# show as "not read" in its section, not stop the rest.
#
#   plugins/debrief/tests/waiting.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

waiting_script=$(dirname "$(realpath "$0")")/../skills/waiting/scripts/waiting.py
readonly waiting_script

sandbox=$(mktemp -d)
readonly sandbox
trap 'rm -rf -- "$sandbox"' EXIT

export GH_CONFIG_DIR=${GH_CONFIG_DIR:-$HOME/.config/gh}
export HOME=$sandbox
store=$HOME/GitHub/nodataxyz/notebooks
mkdir -p "$store/project" "$store/unmanaged"
touch "$store/.folio"
cat >"$store/project/TODO.md" <<'TODO'
<!-- managed by /todo -->
# TODO

## You
- [ ] ! An action only the user can do.
- [x] ! An action the user ticked.
- [ ] ? A question for the user,
  folded onto one line. Recommended: yes.

## Now
- [ ] The agent's own item.
TODO
mkdir -p "$store/binary"
printf '\377\376 not UTF-8\n' >"$store/binary/TODO.md"
cat >"$store/unmanaged/TODO.md" <<'TODO'
# TODO

## You
- [ ] ! An item of an unmanaged file.
TODO

output=$("$waiting_script" 2>&1) && code=0 || code=$?

failures=0
# Check <condition-command...> holds; print ok or FAIL with <description>.
check() {
  local description=$1
  shift
  if "$@"; then
    echo "ok   $description"
  else
    echo "FAIL $description"
    failures=$((failures + 1))
  fi
}
contains() { [[ $output == *"$1"* ]]; }
lacks() { [[ $output != *"$1"* ]]; }

check "exit 0" test "$code" -eq 0
check "managed notebook listed" contains "### nodataxyz/project · $store/project/TODO.md"
check "open item folded onto one line" \
  contains "- ? A question for the user, folded onto one line. Recommended: yes."
check "questions before actions" contains $'- ? A question for the user, folded onto one line. Recommended: yes.\n- ! An action only the user can do.'
check "ticked item left out" lacks "ticked"
check "other sections left out" lacks "agent's own item"
check "unmanaged TODO.md left out" lacks "unmanaged"
check "unreadable TODO.md reported, the rest still read" contains "- not read: $store/binary/TODO.md: "
check "missing store reported" contains "- not read: no notebook store at ~/*/polygonteam/notebooks"
check "review requested section" contains "## Review requested from alxn0"
check "approved section" contains "## Approved, waiting for your merge"
check "relay-console section" contains "## nodataxyz/relay-console, waiting for your go to finn"
signed_out_output=$(GH_CONFIG_DIR=$sandbox/no-gh GH_TOKEN='' GITHUB_TOKEN='' "$waiting_script" 2>&1) &&
  code=0 || code=$?
check "no gh login: exit 0" test "$code" -eq 0
check "no gh login: the 3 pull request sections say not read, as the bad file and store do" \
  test "$(grep -c '^- not read: ' <<<"$signed_out_output")" -eq 5
check "no gh login: notebooks still read" grep -qF -- "- ! An action only the user can do." <<<"$signed_out_output"
# Mid-move, a store in each layout: both are read; a notebooks/ folio did not mark is not.
mkdir -p "$HOME/notes/nodataxyz" "$HOME/Other/nodataxyz/notebooks/unmarked"
cp -r "$store" "$HOME/notes/nodataxyz/notebooks"
cp "$store/project/TODO.md" "$HOME/Other/nodataxyz/notebooks/unmarked/TODO.md"
output=$(GH_CONFIG_DIR=$sandbox/no-gh GH_TOKEN='' GITHUB_TOKEN='' "$waiting_script" 2>&1) || true
check "store by role read" contains "### nodataxyz/project · $HOME/notes/nodataxyz/notebooks/project/TODO.md"
check "store beside the clones still read" contains "### nodataxyz/project · $store/project/TODO.md"
check "unmarked notebooks/ left out" lacks "unmarked"
code=0
"$waiting_script" extra &>/dev/null || code=$?
check "an argument is a usage error (64)" test "$code" -eq 64

if ((failures > 0)); then
  printf '%s check(s) failed; output:\n%s\n' "$failures" "$output" >&2
  exit 1
fi
echo "all checks passed"
