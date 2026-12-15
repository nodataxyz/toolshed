---
name: scratch
description: Create a scratch topic folder, ~/scratch/<name> (or under the SCRATCH_ROOT setting), with its README.md (purpose, issue), and start Claude with Remote Control in it in a detached tmux session (as spawn does), trusting the new folder without a prompt. Takes a name and an optional one-line purpose. Use when the user asks for a scratch folder or a scratch session, or types "/scratch <name>".
argument-hint: <name> [purpose]
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/scratch.sh *)
---

# New scratch session

Argument: a name (`ferry-test`), then an optional purpose (the rest of the line). No
name: ask the user for one. The name must match `^[a-z0-9][a-z0-9_-]{0,63}$` (it is also
the session's name): check it before building the command, and if it does not match,
ask for another, as it would break the command's quoting.

Run, the purpose verbatim on stdin (an empty line if none):

```
${CLAUDE_SKILL_DIR}/scripts/scratch.sh '<name>' <<'PURPOSE'
<purpose>
PURPOSE
```

The script creates the folder, then starts the session through spawn's script with
`--trust`. It passes that flag itself, and only for the folder it has just created, so
never add a flag, retry with one, or call spawn on this folder yourself.

- Exit 0: report from the output, as spawn does: the session URL and the attach command.
- Exit 64, 5 (the session name is taken) or 6 (the folder exists): nothing was done.
  Relay the message; for 6, `/spawn` opens the folder and asks before trusting.
- Any other code: relay the error. The folder may exist already and no session runs, so
  do not rerun `/scratch` with that name; `/spawn <folder> --trust` on the folder it named
  (`~/scratch/<name>` unless the `SCRATCH_ROOT` setting moves it) finishes it
  once the user agrees (the folder holds only its README).
