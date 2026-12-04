#!/usr/bin/env bash
# Prepare a feature's design for a second-model counter-assessment, and clean up after it.
#
# Usage (from inside the repository):
#   design-review.sh prepare <base>..<head> <assessment.md> [<design-ref>...]
#     <base>..<head>: the feature's commits (or a release's: origin/master..origin/staging).
#     <assessment.md>: your own assessment, written first.
#     <design-ref>: the design document sections the feature follows, as the model should
#     find them (e.g. "db/docs/DESIGN.md #38").
#     Writes tmp/design-review/<name>/prompt.md (criteria.md, the scope, your assessment),
#     scans it with gitleaks, and checks out the head in tmp/design-review/<name>/tree (a
#     detached worktree), so the model reads the feature's code and no git-ignored file.
#     Prints key=value lines: name, dir (the folder the model reads), prompt, files
#     (files the range touches), model (always neon).
#   design-review.sh cleanup <name>
#     Removes tmp/design-review/<name> and its worktree.
# Exit codes: 0 done, 1 error, 3 nothing to review, 4 gitleaks found a secret, 64 usage.
set -euo pipefail

SKILL_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly SKILL_DIR
readonly WORK_ROOT=tmp/design-review
# Lock files and minified bundles: no design in them.
readonly PATHSPEC=(. ':(exclude)*.lock' ':(exclude)*package-lock.json'
  ':(exclude)*pnpm-lock.yaml' ':(exclude)*go.sum' ':(exclude)*.min.*')
# The model for every review (Gemini 4 Neon), as cross-review (decided 2026-11-23).
readonly MODEL=neon
readonly GITLEAKS_LEAK_EXIT=10

# Prints an error and exits, with code 1 unless given.
fail() { echo "design-review.sh: $1" >&2; exit "${2:-1}"; }
# Prints the usage and exits 64.
usage() {
  echo "usage: design-review.sh prepare <base>..<head> <assessment.md> [<design-ref>...] | cleanup <name>" >&2
  exit 64
}
# Fails unless every named command is installed.
require() {
  local tool
  for tool in "$@"; do command -v "$tool" >/dev/null || fail "$tool is not installed"; done
}

# Removes a run's work folder, worktree included.
cleanup() {
  local name=$1 work="$WORK_ROOT/$1"
  [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || fail "invalid name: $name"
  if [[ -e $work/tree ]]; then git worktree remove --force "$work/tree" || true; fi
  rm -rf -- "$work"
  git worktree prune
}

# Writes the prompt, checks it for secrets, checks out the head.
prepare() {
  local range=$1 assessment=$2
  shift 2
  [[ $range == *..* && $range != *...* ]] || fail "expected a range <base>..<head>: $range"
  local base_ref=${range%%..*} head_ref=${range#*..} head
  git rev-parse --verify -q "$base_ref^{commit}" >/dev/null || fail "unknown revision: $base_ref"
  head=$(git rev-parse --verify -q "$head_ref^{commit}") || fail "unknown revision: $head_ref"
  [[ -s $assessment ]] || fail "no assessment in $assessment: write yours first"

  git check-ignore -q "$WORK_ROOT/" || fail "$WORK_ROOT/ is not git-ignored: add tmp/ to .gitignore"
  mkdir -p "$WORK_ROOT"
  # A unique folder per run, so two reviews never clash.
  local work name prompt files
  work=$(mktemp -d "$WORK_ROOT/design-XXXXXX")
  name=${work##*/} prompt="$work/prompt.md"
  # shellcheck disable=SC2064  # expand now: $name is local to this function
  trap "cleanup '$name'" EXIT

  files=$(git diff --name-only "$range" -- "${PATHSPEC[@]}")
  [[ -n $files ]] || fail "nothing to review in $range" 3

  # The scope: what to read, not the diff (the model reads the code at the head).
  { cat "$SKILL_DIR/criteria.md"
    printf '\n## The scope\n\nCommits %s, %s files changed:\n\n' "$range" "$(wc -l <<<"$files")"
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

  # The whole prompt is scanned before anything can leave the machine; --redact keeps
  # any secret out of the output.
  require gitleaks
  local status=0
  gitleaks stdin --no-banner --redact --log-level warn --exit-code "$GITLEAKS_LEAK_EXIT" <"$prompt" >&2 || status=$?
  ((status != GITLEAKS_LEAK_EXIT)) || fail "gitleaks found a possible secret in the prompt: stop and tell the user" 4
  ((status == 0)) || fail "gitleaks failed (exit $status)"

  git worktree add -q --detach "$work/tree" "$head"

  trap - EXIT
  printf 'name=%s\ndir=%s\nprompt=%s\nfiles=%s\nmodel=%s\n' \
    "$name" "$PWD/$work/tree" "$PWD/$prompt" "$(wc -l <<<"$files")" "$MODEL"
}

(($# >= 1)) || usage
require git
repository=$(git rev-parse --show-toplevel 2>/dev/null) || fail "not inside a git repository"
cd "$repository"
case $1 in
  prepare) (($# >= 3)) || usage; shift; prepare "$@" ;;
  cleanup) (($# == 2)) || usage; cleanup "$2" ;;
  *) usage ;;
esac
