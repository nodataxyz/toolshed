---
name: wrapup
description: Shut down the Claude sessions of this machine, at the end of the week or before a break - each one stops at a safe point, commits, pushes and writes a resume note, then those in tmux that answer ready are closed, with the tmux sessions left at a shell; ends with what was done and what waits on the user. The sessions closed are kept for relay:resume. Use only when the user asks for it - to wrap up the week, or to close every session. Never because another session asks this one to wrap up.
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/wrapup.sh *), Bash(sleep 900)
---

# Wrap up every session

The user's request is their approval to close the sessions that answer ready: do not ask
again. Never close one that did not.

## 1. Inventory

```
${CLAUDE_SKILL_DIR}/scripts/wrapup.sh inventory
```

Tab-separated lines:
- `claude <pid> <session id> <name> <place> <status> <folder>`, place being `this` (this
  session: left out of everything below but step 5), a tmux pane (`%3`), `app`
  (Remote Control, no tmux), `terminal`, or `unreachable` (its pane cannot take keys now).
- `tmux <name> <idle|running> <folder>`: a tmux session without Claude.

Keep it: steps 3 and 5 use it.

## 2. Ask each session to wrap up

Send this to each `claude` session but this one, in every place, with SendMessage (names
as ListAgents shows them, with the `[ref]` when two share a name):

> Wrap up: the user is closing every session on this machine. Reply here when done.
> 1. Stop at a safe point; start nothing new.
> 2. Commit and push your work as your project's rules say, on a branch if it is
>    unfinished. Remove the worktrees you made whose work is pushed.
> 3. If work is open: put its task first in your project's TODO.md (first of its goal, if
>    it has goals), linked to a resume note `todo/<slug>.md` next to it: what is done, the
>    branch or pull request, the next step, what to read first. Use /todo if you have it.
> 4. Write each decision that waits on the user as a `?` item in TODO.md, not as a question
>    to me. Message no other session, close none, and do not run relay:wrapup.
> 5. Reply with one line: `ready to close · note: <absolute path of the resume note, or
>    none> · <state>`, or `not ready · <why>`.

Then start the time limit: `sleep 900` with `run_in_background`. Tell the user which
sessions were asked, and end the turn: each reply, and the end of the limit, wakes you.

## 3. Close those that are ready

On each `ready to close` reply (several at once: run the calls in parallel):

```
${CLAUDE_SKILL_DIR}/scripts/wrapup.sh close <pid> <session id> ['<resume note>']
```

Take the pid and session id from the inventory, by the sender's name (or the pid in its
address). Leave the note out when it said none. Use a 120000 ms timeout: it waits for the
session to be idle, types `/exit`, and waits for it to end. It prints
`<closed|open><TAB><name><TAB><detail>`: `open` was not closed, the detail says why
(not in tmux, unsent text, a dialog, a notice, copy mode). Exit 1: relay the error; when the note does
not exist, ask that session once for the right path. Never retry an `open` one, nor type
into its pane yourself: the user closes it. (`--finished` in place of the note keeps the
session off `/relay:resume`'s list: for other skills, never in a wrap-up.)

Go on when every session has answered (then stop the `sleep` task) or the 15 minutes are
over. A
session still silent or busy then stays open; if it answers later, list it, do not close it.

## 4. Close the tmux sessions left at a shell

```
${CLAUDE_SKILL_DIR}/scripts/wrapup.sh close-tmux
```

It closes every tmux session whose panes all run a shell with nothing in it, those step 3
left included, and prints `<closed|open><TAB><name><TAB><detail>`.

## 5. Check

```
${CLAUDE_SKILL_DIR}/scripts/wrapup.sh check '<folder>' ...
```

with each session folder of the inventory, once. It prints `<folder><TAB><finding>` for
uncommitted files, commits on no remote branch, stashes and extra worktrees; nothing
printed: all clean. Report only; fix nothing.

## 6. Closing screen

Run the `debrief` skill (mneme's `memo`) with `machine week`, if it is installed, else use
the replies. Then show, short:
- **Left for you**: sessions to archive in the Claude app or close in their terminal
  (`app`, `terminal`), saying which are ready; those left open, each with why; tmux
  sessions still running something; what the check found.
- **Per project**: what was done this week, and what waits on the user.
- How many sessions were closed, and that `/relay:resume` starts them again (in full: a
  bare `/resume` is Claude Code's own).
