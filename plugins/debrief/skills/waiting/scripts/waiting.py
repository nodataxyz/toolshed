#!/usr/bin/env python3
"""List what waits on the user, for /waiting.

Usage: waiting.py

Sources, read-only:
  - GitHub, through `gh`, in the repositories of OWNERS only:
      - open pull requests, not drafts, with the user's review requested;
      - open pull requests, not drafts, approved and not into a development
        branch (DEVELOPMENT_BRANCHES): the agents merge their own there, so
        the rest wait for the user's merge;
      - every open pull request of CONSOLE_REPOSITORY: it runs once the user
        gives finn the go.
    A pull request is listed once, in the first of these groups it falls in.
  - The `You` items of each TODO.md managed by memo's `todo`, in the OWNERS'
    notebook stores (~/GitHub/<owner>/notebooks/<notebook>/TODO.md); ticked
    items are left out: the user has answered them.

Prints one section per source, one line per item. A GitHub failure is printed
in its section instead of stopping the rest.
Exit codes: 0 done, 64 usage.
"""

import json
import subprocess
import sys
from pathlib import Path

# Owners whose repositories and notebooks are read; every other owner (the
# user's own, dixie6502, citiveto) is never read.
OWNERS = ("nodataxyz", "polygonteam")
# The user's GitHub login.
USER_LOGIN = "alxn0"
# Repository whose open pull requests wait for the user's go to finn.
CONSOLE_REPOSITORY = "nodataxyz/relay-console"
# Branches the agents merge their own approved pull requests into.
DEVELOPMENT_BRANCHES = ("staging",)
# First line of a TODO.md managed by memo's todo, and its section for the user.
TODO_MARKER = "<!-- managed by /todo -->"
TODO_USER_SECTION = "## You"
# Most pull requests read per GitHub query.
SEARCH_LIMIT = 100
PULL_REQUEST_FIELDS = "number,title,url,isDraft,author,repository"


def run_gh(arguments: list[str]) -> list[dict]:
    """Run gh with <arguments>, returning its JSON output; raise RuntimeError on failure."""
    result = subprocess.run(
        ["gh", *arguments], check=False, capture_output=True, text=True
    )
    if result.returncode != 0:
        message = result.stderr.strip().splitlines()
        raise RuntimeError(message[-1] if message else f"gh exited {result.returncode}")
    return json.loads(result.stdout)


def search_pull_requests(qualifiers: list[str], query: str = "") -> list[dict]:
    """Open, non-draft pull requests of OWNERS matching gh search <qualifiers> and <query>."""
    owners = [argument for owner in OWNERS for argument in ("--owner", owner)]
    found = run_gh(
        ["search", "prs", *owners, "--state", "open", *qualifiers]
        + ["--json", PULL_REQUEST_FIELDS, "--limit", str(SEARCH_LIMIT)]
        + (["--", query] if query else [])
    )
    return [pull_request for pull_request in found if not pull_request["isDraft"]]


def list_console_pull_requests() -> list[dict]:
    """Every open pull request of CONSOLE_REPOSITORY, drafts included."""
    found = run_gh(
        ["pr", "list", "--repo", CONSOLE_REPOSITORY, "--state", "open"]
        + ["--json", "number,title,url,isDraft,author", "--limit", str(SEARCH_LIMIT)]
    )
    for pull_request in found:
        pull_request["repository"] = {"nameWithOwner": CONSOLE_REPOSITORY}
    return found


def format_pull_request(pull_request: dict) -> str:
    """One line: repository#number, title, author, draft mark, URL."""
    draft = " (draft)" if pull_request["isDraft"] else ""
    return (
        f"- {pull_request['repository']['nameWithOwner']}#{pull_request['number']}"
        f" {pull_request['title']} · by {pull_request['author']['login']}{draft}"
        f" · {pull_request['url']}"
    )


def collect_pull_request_sections() -> list[str]:
    """The three pull request sections, each pull request in the first that holds it."""
    not_into_development = " ".join(
        f"-base:{branch}" for branch in DEVELOPMENT_BRANCHES
    )
    groups = [
        (
            f"## Review requested from {USER_LOGIN}",
            lambda: search_pull_requests(["--review-requested", USER_LOGIN]),
        ),
        (
            "## Approved, waiting for your merge",
            lambda: search_pull_requests(
                ["--review", "approved"], not_into_development
            ),
        ),
        (
            f"## {CONSOLE_REPOSITORY}, waiting for your go to finn",
            list_console_pull_requests,
        ),
    ]
    listed_urls: set[str] = set()
    lines: list[str] = []
    for heading, read_group in groups:
        lines.append(heading)
        try:
            pull_requests = read_group()
        except (RuntimeError, OSError, json.JSONDecodeError) as error:
            lines.append(f"- not read: {error}")
            continue
        for pull_request in pull_requests:
            if pull_request["url"] not in listed_urls:
                listed_urls.add(pull_request["url"])
                lines.append(format_pull_request(pull_request))
    return lines


def read_user_items(todo_file: Path) -> list[str]:
    """The open items of <todo_file>'s You section, each folded onto one line."""
    lines = todo_file.read_text(encoding="utf-8").splitlines()
    if not lines or lines[0] != TODO_MARKER:
        return []
    items: list[str] = []
    is_in_user_section = is_in_open_item = False
    for line in lines[1:]:
        if line.startswith("#"):
            is_in_user_section = line.strip() == TODO_USER_SECTION
            is_in_open_item = False
        elif not is_in_user_section:
            continue
        elif line.startswith("- ["):
            is_in_open_item = line.startswith("- [ ] ")
            if is_in_open_item:
                items.append(line.removeprefix("- [ ] ").strip())
        elif is_in_open_item and line.startswith(" ") and line.strip():
            items[-1] += " " + line.strip()
    return items


def collect_todo_section() -> list[str]:
    """The You items of every managed TODO.md in the OWNERS' notebook stores."""
    lines = ["## You items in the notebooks"]
    for owner in OWNERS:
        store = Path.home() / "GitHub" / owner / "notebooks"
        if not store.is_dir():
            lines.append(f"- not read: no notebook store at {store}")
            continue
        for todo_file in sorted(store.glob("*/TODO.md")):
            items = read_user_items(todo_file)
            if items:
                lines.append(f"### {owner}/{todo_file.parent.name} · {todo_file}")
                lines.extend(f"- {item}" for item in items)
    return lines


def main() -> int:
    """Print every section; GitHub failures are reported inside their sections."""
    if len(sys.argv) > 1:
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 64
    print("\n".join(collect_pull_request_sections() + collect_todo_section()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
