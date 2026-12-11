#!/usr/bin/env python3
"""List what waits on the user, for /waiting.

Usage: waiting.py

Sources, read-only:
  - GitHub, through `gh`, in the repositories of OWNERS only:
      - open pull requests, not drafts, with the user's review requested;
      - open pull requests, not drafts, approved and not into `staging`: the
        agents merge their own there, so the rest wait for the user's merge;
      - every open pull request of CONSOLE_REPOSITORY: it runs once the user
        gives finn the go.
    A pull request is listed once, in the first of these groups it falls in.
  - The `You` items of each TODO.md managed by memo's `todo`, in the OWNERS'
    notebook stores (~/*/<owner>/notebooks/<notebook>/TODO.md, a store being
    marked by folio's .folio), questions first; ticked items are left out: the
    user has answered them.

Prints one section per group, one line per item. A GitHub failure is printed
in its section instead of stopping the rest.
Exit codes: 0 done, 64 usage.
"""

import json
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

# Owners whose repositories and notebooks are read; no other is.
OWNERS = ("nodataxyz", "polygonteam")
# The user's GitHub login (gh runs as the agent's own login, so not @me).
USER_LOGIN = "alxn0"
# Repository whose open pull requests wait for the user's go to finn.
CONSOLE_REPOSITORY = "nodataxyz/relay-console"
# An owner's notebook stores, as folio finds them: ~/<host>/<owner>/notebooks beside
# the clones, ~/notes/<owner>/notebooks in its layout by role; folio marks each one.
STORE_PATTERN = "*/{owner}/notebooks"
STORE_MARKER = ".folio"
# Most pull requests read per GitHub query.
SEARCH_LIMIT = 100
# memo's todo.sh owns the TODO.md format; this reads, as its check does: the
# marker on the first line, "## " sections, "- [ ] " open items under "You",
# and their detail lines indented by two spaces.
TODO_MARKER = "<!-- managed by /todo -->"
TODO_USER_SECTION = "## You"
TODO_OPEN_ITEM = "- [ ] "
TODO_DETAIL_INDENT = "  "


def search_pull_requests(*qualifiers: str) -> list[dict]:
    """Open pull requests matching gh search <qualifiers>; raise RuntimeError on failure."""
    result = subprocess.run(
        ["gh", "search", "prs", "--state", "open", "--limit", str(SEARCH_LIMIT)]
        + ["--json", "number,title,url,isDraft,author,repository"]
        + list(qualifiers),  # last: they may end with "--" and a query
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        message = result.stderr.strip().splitlines()
        raise RuntimeError(message[-1] if message else f"gh exited {result.returncode}")
    return json.loads(result.stdout)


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
    owners = [argument for owner in OWNERS for argument in ("--owner", owner)]
    groups = [
        (
            f"## Review requested from {USER_LOGIN}",
            [*owners, "--draft=false", "--review-requested", USER_LOGIN],
        ),
        (
            "## Approved, waiting for your merge",
            [*owners, "--draft=false", "--review", "approved", "--", "-base:staging"],
        ),
        (
            f"## {CONSOLE_REPOSITORY}, waiting for your go to finn",
            ["--repo", CONSOLE_REPOSITORY],
        ),
    ]
    listed_urls: set[str] = set()
    lines: list[str] = []
    with ThreadPoolExecutor(max_workers=len(groups)) as pool:
        searches = [
            (heading, pool.submit(search_pull_requests, *qualifiers))
            for heading, qualifiers in groups
        ]
        for heading, search in searches:
            lines.append(heading)
            try:
                pull_requests = search.result()
            except (RuntimeError, OSError, json.JSONDecodeError) as error:
                lines.append(f"- not read: {error}")
                continue
            for pull_request in pull_requests:
                if pull_request["url"] not in listed_urls:
                    listed_urls.add(pull_request["url"])
                    lines.append(format_pull_request(pull_request))
    return lines


def read_user_items(todo_file: Path) -> list[str]:
    """The open items of <todo_file>'s You section, each on one line, questions first."""
    lines = todo_file.read_text(encoding="utf-8").splitlines()
    if not lines or lines[0] != TODO_MARKER:
        return []
    items: list[str] = []
    is_in_user_section = is_in_open_item = False
    for line in lines[1:]:
        if line.startswith("## "):
            is_in_user_section = line.rstrip() == TODO_USER_SECTION
            is_in_open_item = False
        elif not is_in_user_section:
            continue
        elif line.startswith("- ["):
            is_in_open_item = line.startswith(TODO_OPEN_ITEM)
            if is_in_open_item:
                items.append(line.removeprefix(TODO_OPEN_ITEM).strip())
        elif is_in_open_item and line.startswith(TODO_DETAIL_INDENT) and line.strip():
            items[-1] += " " + line.strip()
    return sorted(items, key=lambda item: not item.startswith("?"))


def collect_todo_section() -> list[str]:
    """The You items of every managed TODO.md in the OWNERS' notebook stores."""
    lines = ["## You items in the notebooks"]
    for owner in OWNERS:
        pattern = STORE_PATTERN.format(owner=owner)
        markers = sorted(Path.home().glob(f"{pattern}/{STORE_MARKER}"))
        if not markers:
            lines.append(f"- not read: no notebook store at ~/{pattern}")
            continue
        stores = [marker.parent for marker in markers]
        todo_files = [
            path for store in stores for path in sorted(store.glob("*/TODO.md"))
        ]
        for todo_file in todo_files:
            try:
                items = read_user_items(todo_file)
            except (OSError, UnicodeDecodeError) as error:
                lines.append(f"- not read: {todo_file}: {error}")
                continue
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
