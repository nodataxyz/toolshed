---
description: Finisher for /go — after work is done, simplify the diff, test it end-to-end, code-review it, then deliver it the way the repository takes changes - a push to its default branch, a pull request into it, or a pull request into its development branch. Manual trigger only.
disable-model-invocation: true
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/workflow.sh)
---

## When to use

The user ends a prompt with `/go` or invokes `/go`, e.g. "build feature X /go". It means: finish
the job — clean it up, prove it works, review it, deliver it — not just write the code and stop.

`/go local` (or "/go, don't push"): stop after the review, commit nothing.

## Steps

Run all four, in order. Don't ask for permission between steps, except where step 4 says so.
If a step fails, fix the root cause and continue.

1. **Simplify** — invoke the `simplify` skill on the diff. Call the skill; don't do it inline.
2. **Test** — prove the change works (see below).
3. **Code review** — invoke the `code-review` skill on the diff. Fix confirmed findings, then
   re-run the tests touched by the fixes.
4. **Deliver** — commit and push the way the repository takes changes (see below).

## Step 2 — Test

Run the project's tests, linters and type checks. Then exercise the feature from the user's
perspective: type checks and unit tests alone are not proof.

- **Backend / API / CLI** — run the server or command with real arguments, hit endpoints with
  `curl`. Check response body, exit code and logs.
- **Frontend / web UI** — start the dev server and click through the golden path with browser
  tools if available.
- **Data pipeline / script** — run it on real (or realistic) input and inspect the output.
- **Desktop app** — use computer use if available.

Test the golden path AND at least one edge case (empty input, error state, auth failure).
Check that adjacent features still work. Read stderr and logs, not just stdout.

If you can't test something (no browser, no creds, no test data), say so explicitly. Never
claim it works.

## Step 4 — Deliver

### How the repository takes a change

Read what the repository says:

```
${CLAUDE_SKILL_DIR}/scripts/workflow.sh
```

It prints `key=value` lines, each explained at the top of the script: `current_branch`,
`default_branch`, `development_branch`, `permission`, `default_requires_pr`,
`open_pull_request`. Exit 3, no remote named `origin`: commit, push nothing, report. Exit 1
(origin unreadable: network, credentials): stop and report; push nothing.

Instructions come first: the project's `CLAUDE.md` and what it points to (`CONTRIBUTING.md`,
a workflow doc), then the user's own `CLAUDE.md` files. Follow what they say about branches,
pull requests, reviewers and who merges. When they ask for what the repository refuses
(push to `main` while `default_requires_pr=true`), deliver through a pull request and tell
the user that instruction is stale, with a proposed fix.

Where they say nothing, the first row that matches decides:

| Facts | Delivery |
|---|---|
| `open_pull_request` set | Commit on the current branch and push: the pull request follows. |
| `permission` READ or TRIAGE | No push: commit on a local branch, report, propose the change. |
| `development_branch` set | Its name only suggests a development branch: ask the user whether changes go through it. Yes: pull request into it, from a new branch off it; the default branch is then production. No: forget it, and take the rows below. |
| `default_requires_pr=true` | Pull request into the default branch, from a new branch. |
| anything else | Ask the user before the first push: push to the default branch, or a pull request into it. Then propose adding the answer to the project's `CLAUDE.md`. |

### Deliver

- **Branch** — a new one when the delivery says so: short, kebab-case, named after the
  change. `git switch -c <name>` takes the uncommitted work and any local commits along;
  then `git fetch` and `git rebase origin/<base>`, so the pull request holds only this
  change (a conflict, or commits that are not yours: stop and ask).
- **Commit** — following the git rules in effect (atomic commits, message format, explicit
  paths, `git status` and the staged diff checked first).
- **Before the push** — the checks those rules require (tests, linters, `pre-commit`,
  `gitleaks`).
- **Push**, then for a pull request `gh pr create --base <base>`: why, what changed, how it
  was tested, and that `simplify` and `code-review` ran (findings fixed; skipped, with why).
  Request the reviews the instructions require.
- **CI** — if the repository runs checks, watch them (`gh pr checks --watch`) and fix failures.

Never push to a production branch or merge into it, nor open a pull request into it when
changes go through a development branch (that is a release); never force-push. Merge your own pull
request only where the instructions allow it.

## Output

Print a compact summary, nothing else:

```
Simplified: <what changed, or "nothing to simplify">
Tested: <what you ran and what you saw; what could NOT be tested>
Reviewed: <findings fixed, findings left with reason, or "no findings">
Delivered: <commits pushed to <branch>, or the pull request URL; or "not delivered: why">
```
