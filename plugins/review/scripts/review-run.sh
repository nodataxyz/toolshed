# The scaffolding cross-review.sh and design-review.sh share, sourced by both: one review
# run is a work folder tmp/<review>/<name> in the repository, holding the prompt and a
# detached worktree of the code under review; nothing leaves the machine before gitleaks
# has scanned the prompt.
# shellcheck shell=bash disable=SC2034  # the constants are the callers'

# Lock files and minified bundles: many tokens, nothing to review.
readonly REVIEW_PATHSPEC=(. ':(exclude)*.lock' ':(exclude)*package-lock.json'
  ':(exclude)*pnpm-lock.yaml' ':(exclude)*go.sum' ':(exclude)*.min.*')
# The model for every review (Gemini 4 Neon), decided 2026-11-23 (cross-review's
# SKILL.md, "Pick the model").
readonly REVIEW_MODEL=neon
readonly GITLEAKS_LEAK_EXIT=10

# Prints an error and exits, with code 1 unless given.
fail() { echo "${0##*/}: $1" >&2; exit "${2:-1}"; }

# Fails unless every named command is installed.
require() {
  local tool
  for tool in "$@"; do command -v "$tool" >/dev/null || fail "$tool is not installed"; done
}

# Prints the commit <ref> names; fails if it names none.
resolve_commit() {
  git rev-parse --verify -q "$1^{commit}" || fail "unknown revision: $1"
}

# Moves to the top of the repository the caller runs in.
enter_repository() {
  local repository
  require git
  repository=$(git rev-parse --show-toplevel 2>/dev/null) || fail "not inside a git repository"
  cd "$repository" || fail "cannot enter $repository"
}

# Removes run <name> of <work-root>: its work folder, worktree included.
remove_run() {
  local work_root=$1 name=$2 work="$1/$2"
  [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || fail "invalid name: $name"
  if [[ -e $work/tree ]]; then git worktree remove --force "$work/tree" || true; fi
  rm -rf -- "$work"
  git worktree prune
}

# Creates the run's work folder RUN_WORK, <work-root>/<prefix>-XXXXXX (unique, so two
# runs never clash), removed on exit until finish_run. Called directly, not in $(...), so
# RUN_WORK and the trap are the script's.
start_run() {
  local work_root=$1 prefix=$2
  git check-ignore -q "$work_root/" || fail "$work_root/ is not git-ignored: add tmp/ to .gitignore"
  mkdir -p "$work_root"
  RUN_WORK=$(mktemp -d "$work_root/$prefix-XXXXXX")
  # shellcheck disable=SC2064  # expand now: the paths are local to this function
  trap "remove_run '$work_root' '${RUN_WORK##*/}'" EXIT
}

# Scans prompt <file> with gitleaks before anything can leave the machine; --redact keeps
# any secret out of the output. Exits 4 on a possible secret.
scan_prompt() {
  local status=0
  require gitleaks
  gitleaks stdin --no-banner --redact --log-level warn --exit-code "$GITLEAKS_LEAK_EXIT" <"$1" >&2 || status=$?
  ((status != GITLEAKS_LEAK_EXIT)) || fail "gitleaks found a possible secret in the prompt: stop and tell the user" 4
  ((status == 0)) || fail "gitleaks failed (exit $status)"
}

# Checks out <head> in <work>/tree, a detached worktree, so the model reads the code under
# review and no git-ignored file; the run is kept from then on.
finish_run() {
  local work=$1 head=$2
  git worktree add -q --detach "$work/tree" "$head"
  trap - EXIT
}
