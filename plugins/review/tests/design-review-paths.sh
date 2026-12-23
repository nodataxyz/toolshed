#!/usr/bin/env bash
# design-review reads a relative assessment path from the folder it is called in, not
# from the top of the repository. Runs in a throwaway repository.
#
#   plugins/review/tests/design-review-paths.sh     Prints each check; exit 1 on a failure.
set -euo pipefail

design_review_script=$(dirname "$(realpath "$0")")/../skills/design-review/scripts/design-review.sh
readonly design_review_script

sandbox=$(mktemp -d)
readonly sandbox
trap 'rm -rf -- "$sandbox"' EXIT

readonly repository=$sandbox/repository
git init -q "$repository"
# Commit <message> in the repository, with everything in it.
commit() {
  git -C "$repository" add .
  git -C "$repository" -c user.name=test -c user.email=test@example.invalid commit -q -m "$1"
}
mkdir "$repository/sub"
echo 'tmp/' >"$repository/.gitignore"
commit first
echo code >"$repository/sub/code"
commit second
mkdir "$repository/tmp" "$repository/sub/tmp"
echo 'assessment at the top' >"$repository/tmp/assessment.md"
echo 'assessment in sub' >"$repository/sub/tmp/assessment.md"
echo 'only at the top' >"$repository/tmp/top-only.md"

failures=0
# Prepare a review from <folder> with <assessment>; check it exits <expected-code> and that
# the prompt it wrote, or else its output, holds <expected-text>.
check() {
  local description=$1 folder=$2 assessment=$3 expected_code=$4 expected_text=$5 output prompt code=0
  output=$(cd "$folder" && "$design_review_script" prepare HEAD~1..HEAD "$assessment" 2>&1) || code=$?
  prompt=$(sed -n 's/^prompt=//p' <<<"$output")
  if [[ -n $prompt ]]; then output=$(<"$prompt"); fi
  if [[ $code == "$expected_code" && $output == *"$expected_text"* ]]; then
    echo "ok   $description"
  else
    echo "FAIL $description (exit $code, expected $expected_code)"$'\n'"$output" | sed '2,$s/^/     /'
    failures=$((failures + 1))
  fi
}

check "relative, from the top" "$repository" tmp/assessment.md 0 "assessment at the top"
check "relative, from a subfolder" "$repository/sub" tmp/assessment.md 0 "assessment in sub"
check "relative, not in the subfolder" "$repository/sub" tmp/top-only.md 1 "no assessment in $repository/sub/tmp/top-only.md"
check "absolute, from a subfolder" "$repository/sub" "$repository/tmp/assessment.md" 0 "assessment at the top"

((failures == 0)) || { echo "$failures check(s) failed" >&2; exit 1; }
echo "all checks passed"
