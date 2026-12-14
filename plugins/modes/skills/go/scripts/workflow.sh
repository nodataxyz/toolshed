#!/usr/bin/env bash
# Print what the repository says about how it takes a change, for /go's delivery step.
#
#   workflow.sh        From inside the repository. Prints key=value lines:
#     current_branch       the branch checked out ("" when detached)
#     default_branch       the remote's default branch, the production one when a
#                          development branch exists
#     development_branch   the first of staging, develop, dev on the remote, or ""
#     repository           owner/name on GitHub, or "" (another host, or gh missing)
#     permission           your permission there (ADMIN, MAINTAIN, WRITE, TRIAGE, READ),
#                          or unknown
#     default_requires_pr  true or false: a ruleset or branch protection makes changes to
#                          the default branch go through a pull request; unknown when
#                          the branch is protected in a way only admins can read, or
#                          off GitHub
#     open_pull_request    the URL of the open pull request from the current branch, or ""
# Exit 1 outside a git repository or without a remote named origin.
set -euo pipefail

# Branch names a development branch usually has, first match wins.
readonly DEVELOPMENT_BRANCH_NAMES=(staging develop dev)

die() { echo "workflow.sh: $*" >&2; exit 1; }

git rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository"
remote_url=$(git remote get-url origin 2>/dev/null) || die "no remote named origin"
current_branch=$(git branch --show-current)
remote_heads=$(git ls-remote --symref origin HEAD 'refs/heads/*') ||
  die "could not read origin's branches"
default_branch=$(awk '$1 == "ref:" && $3 == "HEAD" { sub("refs/heads/", "", $2); print $2 }' <<<"$remote_heads")
development_branch=''
for name in "${DEVELOPMENT_BRANCH_NAMES[@]}"; do
  if grep -qE $'\trefs/heads/'"$name"'$' <<<"$remote_heads"; then development_branch=$name; break; fi
done

repository='' permission=unknown default_requires_pr=unknown open_pull_request=''
if [[ $remote_url =~ github\.com[:/]([^/]+/[^/]+)$ ]] && command -v gh >/dev/null; then
  repository=${BASH_REMATCH[1]%.git}
  permission=$(gh repo view "$repository" --json viewerPermission --jq .viewerPermission 2>/dev/null) ||
    permission=unknown
  # Rulesets are readable with read access; classic branch protection's rules need admin
  # access, and otherwise show only as "protected".
  if [[ $(gh api "repos/$repository/rules/branches/$default_branch" --jq '[.[].type] | index("pull_request") != null' 2>/dev/null) == true ]]; then
    default_requires_pr=true
  elif protection=$(gh api "repos/$repository/branches/$default_branch/protection" --jq '.required_pull_request_reviews != null' 2>/dev/null); then
    default_requires_pr=$protection
  elif [[ $(gh api "repos/$repository/branches/$default_branch" --jq .protected 2>/dev/null) == false ]]; then
    default_requires_pr=false
  fi
  if [[ -n $current_branch ]]; then
    open_pull_request=$(gh pr list -R "$repository" --head "$current_branch" --state open --json url --jq '.[0].url // ""' 2>/dev/null) || true
  fi
fi

printf '%s=%s\n' current_branch "$current_branch" default_branch "$default_branch" \
  development_branch "$development_branch" repository "$repository" permission "$permission" \
  default_requires_pr "$default_requires_pr" open_pull_request "$open_pull_request"
