#!/usr/bin/env bash
# Prepare a change for a second-model review, and clean up after it.
#
# Usage (from inside the repository):
#   cross-review.sh prepare [<pr-number> | <base>..<head> | <base>...<head>]
#     No target: the uncommitted changes (tracked and untracked, not ignored) against HEAD,
#     snapshotted as a commit without touching the index.
#     Writes tmp/cross-review/<name>/{change.diff,prompt.md}, scans the prompt with
#     gitleaks, and checks out the head in tmp/cross-review/<name>/tree (a detached
#     worktree), so the model reads the code under review and no git-ignored file.
#     Prints key=value lines: name, dir (the folder the model reads), prompt, lines
#     (changed lines), model (always neon) and reason.
#   cross-review.sh cleanup <name>
#     Removes tmp/cross-review/<name> and its worktree.
# Exit codes: 0 done, 1 error, 3 nothing to review, 4 gitleaks found a secret, 64 usage.
set -euo pipefail

SKILL_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly SKILL_DIR
readonly REVIEW_SCRIPT=cross-review.sh
# shellcheck source=SCRIPTDIR/../../../scripts/review-run.sh
source "$SKILL_DIR/../../scripts/review-run.sh"
readonly WORK_ROOT=tmp/cross-review
# Fixed diff format, whatever the user's git config (prefixes, colour, external tools).
readonly DIFF_OPTIONS=(--no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/)

# Prints the usage and exits 64.
usage() {
  echo "usage: cross-review.sh prepare [<pr-number> | <base>..<head> | <base>...<head>] | cleanup <name>" >&2
  exit 64
}

# Counts added and removed lines inside hunks, so file headers never count.
count_changed_lines() {
  awk '/^diff --git /{in_hunk=0} /^@@/{in_hunk=1; next} in_hunk && /^[+-]/{n++} END{print n+0}' "$1"
}

# Prints a backtick fence longer than any backtick run in the file.
fence_for() {
  local longest
  longest=$({ grep -oE '`+' "$1" || true; } | awk '{ if (length > max) max = length } END { print max + 0 }')
  printf '%*s' $((longest < 3 ? 3 : longest + 1)) '' | tr ' ' '`'
}

# Prints a commit holding the working tree (tracked and untracked, not ignored) on top
# of HEAD, built in a throwaway index so the user's staging area is untouched.
snapshot_working_tree() {
  local index tree
  index=$(mktemp)
  cp "$(git rev-parse --git-path index)" "$index" 2>/dev/null || GIT_INDEX_FILE=$index git read-tree HEAD
  GIT_INDEX_FILE=$index git add -A || { rm -f "$index"; fail "could not snapshot the working tree"; }
  tree=$(GIT_INDEX_FILE=$index git write-tree)
  rm -f "$index"
  git commit-tree --no-gpg-sign -p HEAD -m "cross-review snapshot" "$tree"
}

# Resolves the target, writes the diff and prompt, checks for secrets, checks out the head.
prepare() {
  local target=${1:-} prefix range head description
  if [[ -z $target ]]; then
    head=$(snapshot_working_tree)
    prefix=local range="HEAD..$head"
    description="Uncommitted changes against HEAD ($(git rev-parse --short HEAD))."
  elif [[ $target =~ ^[0-9]+$ ]]; then
    require gh jq
    local pr base merge_commit
    pr=$(gh pr view "$target" --json number,title,body,url,baseRefName,headRefOid,mergeCommit) || fail "no PR $target"
    base=$(jq -r .baseRefName <<<"$pr")
    head=$(jq -r .headRefOid <<<"$pr")
    merge_commit=$(jq -r '.mergeCommit.oid // empty' <<<"$pr")
    git fetch -q origin "$base" "pull/$target/head" || fail "could not fetch PR $target"
    prefix="pr-$target" range="origin/$base...$head"
    # A merged PR's head is already in its base: diff from the base as it was at the merge.
    [[ -n $merge_commit ]] && range="$merge_commit^1...$head"
    description=$(jq -r '"Pull request #\(.number): \(.title)\n\(.url)\n\n\(.body // "")"' <<<"$pr")
  elif [[ $target == *..* ]]; then
    local base_ref head_ref
    if [[ $target == *...* ]]; then base_ref=${target%%...*} head_ref=${target#*...}
    else base_ref=${target%%..*} head_ref=${target#*..}; fi
    git rev-parse --verify -q "$base_ref^{commit}" >/dev/null || fail "unknown revision: $base_ref"
    head=$(git rev-parse --verify -q "$head_ref^{commit}") || fail "unknown revision: $head_ref"
    prefix=${target//[^A-Za-z0-9._-]/-} range=$target
    description="Commit range $target."
  else
    usage
  fi

  local work name diff prompt
  start_run "$WORK_ROOT" "$prefix" work
  name=${work##*/} diff="$work/change.diff" prompt="$work/prompt.md"

  git diff "${DIFF_OPTIONS[@]}" "$range" -- "${REVIEW_PATHSPEC[@]}" >"$diff" || fail "could not diff $range"
  [[ -s $diff ]] || fail "nothing to review" 3

  local fence
  fence=$(fence_for "$diff")
  { cat "$SKILL_DIR/criteria.md"
    printf '\n## The change\n\n%s\n\n%sdiff\n' "$description" "$fence"
    cat "$diff"
    printf '%s\n' "$fence"
  } >"$prompt"

  # The whole prompt: the diff and the PR description.
  scan_prompt "$prompt"
  finish_run "$work" "$head"
  printf 'name=%s\ndir=%s\nprompt=%s\nlines=%s\nmodel=%s\nreason=%s\n' \
    "$name" "$PWD/$work/tree" "$PWD/$prompt" "$(count_changed_lines "$diff")" "$REVIEW_MODEL" \
    "the default model, whatever the change"
}

(($# >= 1)) || usage
enter_repository
case $1 in
  prepare) (($# <= 2)) || usage; prepare "${2:-}" ;;
  cleanup) (($# == 2)) || usage; remove_run "$WORK_ROOT" "$2" ;;
  *) usage ;;
esac
