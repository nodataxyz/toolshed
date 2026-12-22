---
name: spawn
description: Open a detached tmux session in a folder and start Claude with Remote Control there, so it can be driven from claude.ai/code or the phone. The session is named after the folder unless --name is given; in the Claude app it shows as `<user>@<host>-<name>`, in the form of Remote Control's own names. Takes a path or a single word resolved like `j` (z frecency, user approves the match; else find under ~). Use when the user asks to spawn, open or start a remote Claude session or tmux session in a folder.
argument-hint: <word-or-path> [--trust] [--name <name>] [--resume <session-id>] [--prompt <text>]
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/spawn.sh *)
---

# Spawn a Remote Control session

Argument: one folder word (`graph`) or a path (`~/path/to/repo`, `./sub`), plus
optional flags, passed to `start` only:
- `--trust`: answer Claude's "trust this folder?" prompt with "Yes".
- `--name <name>`: session name instead of the folder's;
  also means another session in an already open folder is deliberate.
- `--resume <session-id>`: continue that conversation instead of a new one (revive
  passes it).
- `--prompt <text>`: first message to the new session, on one line (relay:resume passes it).

Only the user sets these flags, or picks them in a question below. Never add one
yourself, not even to retry.
No folder → ask the user for one. One folder per call.

## 1. Resolve the folder

```
${CLAUDE_SKILL_DIR}/scripts/spawn.sh lookup '<argument>'
```

Each output line is `<source><TAB><dir>`:

- `path` → the user typed it; go to step 2 without asking.
- `z` → z's best guess, which can be wrong (z matches substrings anywhere in
  the path). Ask the user to approve it with AskUserQuestion: "Yes, use it" /
  "No, search with find". On "No", run
  `${CLAUDE_SKILL_DIR}/scripts/spawn.sh find '<argument>'` and handle its output
  as below.
- `find` (z missing, no z match, or z rejected) →
  - one line: ask the user to approve it;
  - several: ask the user to pick (AskUserQuestion holds 4 options; above
    that, list them numbered in text and ask).

Non-zero exit: report the message and stop. Never guess a folder the user has
not approved.

## 2. Start the session

```
${CLAUDE_SKILL_DIR}/scripts/spawn.sh start '<dir>' [--trust] [--name '<name>'] [--resume '<session-id>'] [--prompt '<text>']
```

It names the session (folder name, or `--name`), starts an interactive shell there
(so mise and direnv load), types `claude --remote-control <user>@<host>-<name>` (with
`--resume <id>` and the prompt if given), waits for Claude's screen and prints the pane. A tmux
server it starts runs in a systemd scope of its own (when the user's systemd
answers), so it outlives a restart of the Remote Control service it was started from; a server
already running keeps its unit, and spawn warns when that is the caller's.

Warnings (exit code → what to relay; existing sessions are never touched):
- 3, trust prompt (folder never opened by Claude; a new worktree is one): the new
  session was stopped. Claude would get read, edit and execute access there; review
  the folder, then rerun step 2 with the same flags and `--trust`.
  With `--trust`, spawn answers "Yes" (retrying until the prompt takes it), or
  stops the session if the prompt does not go away.
- 4, a session is already open in the folder: a tmux pane, or a Claude
  session (the Claude app's included). Nothing started. Relay the list (the panes
  show whether `claude` runs there). One session per project: if the folder is in a
  git repository, ask the user with AskUserQuestion: "Use the open session" /
  "Second session in a new worktree". On the second, ask for a short worktree name
  (propose one from the task, if known) and see the last section. Otherwise, use
  the open session.
- 5, the name is taken: nothing started. Rerun with `--name <other-name>`.

Report from the output, in a few lines:
- started → give the session URL shown and the attach command.
- Remote Control not active in time → show the relevant pane lines and the
  attach command.

## Second session in a new worktree

```
${CLAUDE_SKILL_DIR}/scripts/spawn.sh worktree '<dir>' '<worktree-name>'
```

It adds a git worktree where Claude puts its own: `.claude/worktrees/<worktree-name>`
of the repository, on branch `worktree-<worktree-name>` (new from the folder's HEAD,
unless it exists; a worktree an earlier call left is used as is), and prints its folder; exit 4 if a session
is open in it. Then run step 2 on that folder with
`--name '<folder name>-<worktree-name>'` and the user's other flags. A new worktree
usually shows the trust prompt (exit 3): rerun step 2 the same way, with `--trust`
once the user says so.
