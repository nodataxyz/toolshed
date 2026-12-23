#!/usr/bin/env bash
# Prepare a feature's design for a second-model counter-assessment, and clean up after it.
#
# Usage (from inside the repository):
#   design-review.sh prepare <base>..<head> <assessment.md> [<design-ref>...]
#     <base>..<head>: the feature's commits (or a release's: origin/master..origin/staging).
#     <assessment.md>: your own assessment, written first; a relative path is read from
#     the folder you run this in.
#     <design-ref>: the design document sections the feature follows, as the model should
#     find them (e.g. "db/docs/DESIGN.md #38").
#     Writes tmp/design-review/<name>/prompt.md (criteria.md, the scope, your assessment),
#     scans it with gitleaks, and checks out the head in tmp/design-review/<name>/tree (a
#     detached worktree), so the model reads the feature's code and no git-ignored file.
#     Prints key=value lines: name, dir (the folder the model reads), prompt and files
#     (files the range touches).
#   design-review.sh cleanup <name>
#     Removes tmp/design-review/<name> and its worktree.
# Exit codes: 0 done, 1 error, 3 nothing to review, 4 gitleaks found a secret, 64 usage.
set -euo pipefail

SKILL_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly SKILL_DIR
# shellcheck source=SCRIPTDIR/../../../scripts/review-run.sh
source "$SKILL_DIR/../../scripts/review-run.sh"
readonly WORK_ROOT=tmp/design-review
# The caller's folder, before enter_repository leaves it.
readonly CALLER_DIR=$PWD

# Prints the usage and exits 64.
usage() {
  echo "usage: design-review.sh prepare <base>..<head> <assessment.md> [<design-ref>...] | cleanup <name>" >&2
  exit 64
}

# Writes the prompt, checks it for secrets, checks out the head.
prepare() {
  local range=$1 assessment=$2
  shift 2
  [[ $range == *..* && $range != *...* ]] || fail "expected a range <base>..<head>: $range"
  local base_ref=${range%%..*} head_ref=${range#*..} head
  resolve_commit "$base_ref" >/dev/null
  head=$(resolve_commit "$head_ref") || exit
  [[ $assessment == /* ]] || assessment=$CALLER_DIR/$assessment
  [[ -s $assessment ]] || fail "no assessment in $assessment: write yours first"

  local work name prompt files file_count
  start_run "$WORK_ROOT" design
  work=$RUN_WORK name=${RUN_WORK##*/} prompt="$work/prompt.md"

  files=$(git diff --name-only "$range" -- "${REVIEW_PATHSPEC[@]}")
  [[ -n $files ]] || fail "nothing to review in $range" 3
  file_count=$(wc -l <<<"$files")

  # The scope: what to read, not the diff (the model reads the code at the head).
  { cat "$SKILL_DIR/criteria.md"
    printf '\n## The scope\n\nCommits %s, %s files changed:\n\n' "$range" "$file_count"
    git log --no-merges --format='- %h %s' "$range"
    printf '\nFiles changed:\n\n'
    while IFS= read -r file; do printf -- '- %s\n' "$file"; done <<<"$files"
    if (($# > 0)); then
      printf '\nDesign documents to read first:\n\n'
      printf -- '- %s\n' "$@"
    fi
    printf '\n## The assessment to counter\n\n'
    cat "$assessment"
  } >"$prompt"

  scan_prompt "$prompt"
  finish_run "$work" "$head"
  printf 'name=%s\ndir=%s\nprompt=%s\nfiles=%s\n' "$name" "$PWD/$work/tree" "$PWD/$prompt" "$file_count"
}

(($# >= 1)) || usage
enter_repository
case $1 in
  prepare) (($# >= 3)) || usage; shift; prepare "$@" ;;
  cleanup) (($# == 2)) || usage; remove_run "$WORK_ROOT" "$2" ;;
  *) usage ;;
esac
