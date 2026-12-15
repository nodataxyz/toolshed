#!/usr/bin/env bash
# Print what the repository says about how it takes a change, for /go's delivery step.
#
#   workflow.sh        From inside the repository. Prints key=value lines:
#     current_branch       the branch checked out ("" when detached)
#     default_branch       the remote's default branch, the production one when a
#                          development branch exists
#     development_branch   the first name of the GO_DEVELOPMENT_BRANCH_NAMES setting
#                          found on the remote, or "": a name, not proof of a
#                          development branch
#     permission           your permission on GitHub (ADMIN, MAINTAIN, WRITE, TRIAGE,
#                          READ), or unknown (another host, or gh missing)
#     default_requires_pr  true or false, a hint: an active ruleset or branch protection
#                          asks for a pull request into the default branch; unknown when
#                          the branch is protected in a way only admins can read, or
#                          off GitHub
#     open_pull_request    the URL of this repository's open pull request from the
#                          current branch (not the default or development branch), or ""
# Exit 1 on an error (outside a git repository, origin unreadable), EXIT_NO_REMOTE without
# a remote named origin.
set -euo pipefail

# Branch names a development branch usually has, first match wins (a setting).
# shellcheck source=SCRIPTDIR/../../../scripts/config.sh
source "$(dirname "$(realpath "$0")")/../../../scripts/config.sh"
load_settings GO_DEVELOPMENT_BRANCH_NAMES
read -ra DEVELOPMENT_BRANCH_NAMES <<<"${SETTINGS[GO_DEVELOPMENT_BRANCH_NAMES]}"
readonly DEVELOPMENT_BRANCH_NAMES
readonly EXIT_NO_REMOTE=3

die() { echo "workflow.sh: $*" >&2; exit 1; }

git rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository"
if ! git remote get-url origin >/dev/null 2>&1; then
  echo "workflow.sh: no remote named origin" >&2
  exit "$EXIT_NO_REMOTE"
fi
current_branch=$(git branch --show-current)
remote_heads=$(git ls-remote --symref origin HEAD "${DEVELOPMENT_BRANCH_NAMES[@]/#/refs/heads/}") ||
  die "could not read origin's branches (above)"
default_branch=$(awk '$1 == "ref:" && $3 == "HEAD" { sub("refs/heads/", "", $2); print $2 }' <<<"$remote_heads")
development_branch=''
for name in "${DEVELOPMENT_BRANCH_NAMES[@]}"; do
  if awk -v ref="refs/heads/$name" '$1 != "ref:" && $2 == ref { found = 1 } END { exit !found }' <<<"$remote_heads"; then
    development_branch=$name
    break
  fi
done

permission=unknown default_requires_pr=unknown open_pull_request=''
# gh finds the GitHub repository behind the remotes, SSH host aliases included.
if command -v gh >/dev/null &&
  facts=$(gh repo view --json nameWithOwner,viewerPermission,defaultBranchRef \
    --jq '[.nameWithOwner, .viewerPermission, .defaultBranchRef.name] | @tsv' 2>/dev/null); then
  IFS=$'\t' read -r repository permission github_default_branch <<<"$facts"
  # A remote that does not advertise its HEAD.
  default_branch=${default_branch:-$github_default_branch}
  # Rulesets are readable with read access; classic branch protection's rules need admin
  # access, and otherwise show only as "protected".
  if [[ $(gh api "repos/$repository/rules/branches/$default_branch" --jq '[.[].type] | index("pull_request") != null' 2>/dev/null) == true ]]; then
    default_requires_pr=true
  elif protection=$(gh api "repos/$repository/branches/$default_branch/protection" --jq '.required_pull_request_reviews != null' 2>/dev/null); then
    default_requires_pr=$protection
  elif [[ $(gh api "repos/$repository/branches/$default_branch" --jq .protected 2>/dev/null) == false ]]; then
    default_requires_pr=false
  fi
  if [[ -n $current_branch && $current_branch != "$default_branch" && $current_branch != "$development_branch" ]]; then
    open_pull_request=$(gh pr list -R "$repository" --head "$current_branch" --state open \
      --json url,isCrossRepository --jq '[.[] | select(.isCrossRepository | not)][0].url // ""' 2>/dev/null) || true
  fi
fi
[[ -n $default_branch ]] || die "could not find origin's default branch"

printf '%s=%s\n' current_branch "$current_branch" default_branch "$default_branch" \
  development_branch "$development_branch" permission "$permission" \
  default_requires_pr "$default_requires_pr" open_pull_request "$open_pull_request"
