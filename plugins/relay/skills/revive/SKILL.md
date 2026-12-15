---
name: revive
description: Find Claude Remote Control sessions on this machine that stopped (a crash, a killed tmux session, an exit) in the last days, and restart the ones the user picks, resuming each conversation in a tmux session (through spawn). Use when the user says a session crashed or died, asks which sessions stopped, or wants them back.
argument-hint: [days]
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/revive.sh *)
---

# Revive stopped sessions

Argument: how many days back to look (default: the `REVIVE_DEFAULT_DAYS` setting).

## 1. List

```
${CLAUDE_SKILL_DIR}/scripts/revive.sh list [days]
```

Each line: `<name><TAB><folder><TAB><session id><TAB><last activity><TAB><state>`, newest
first: a Remote Control session whose folder runs no Claude. Its folder is the one
Claude resumes it in (where it started, not where it last worked). State: `gone` (no tmux
session in the folder; the name is the folder's, which may differ from the one it had),
`shell` (its tmux session is idle at a shell: restart replaces it), `busy` (its tmux
session runs something: restart refuses), `missing` (its folder moved: its
`~/.claude/projects` entry was renamed and the folder shown, where it was, is gone;
restart refuses it). A deleted folder's sessions are not listed. Nothing printed: say no
session stopped in that window.

A session the user ended on purpose looks the same, so never restart one unasked: show
the list (name, folder, last activity, state) and ask which to restart, with
AskUserQuestion (multiSelect; 4 options at most, else a numbered list in text).

## 2. Restart each one chosen

```
${CLAUDE_SKILL_DIR}/scripts/revive.sh restart '<name>' '<folder>' '<session id>'
```

It checks again that nothing runs the conversation, closes an idle tmux session of that
name in that folder, and starts it through spawn, resuming the conversation. Report from
spawn's output: the session URL and the attach command; if Remote Control did not show
as active, show the pane lines and the attach command, and do not say it was resumed.

- Exit 4: something runs the conversation or the tmux session; nothing done, relay it.
- Exit 3 (spawn): the folder was never trusted; relay it, and `/spawn <folder> --trust`
  is the user's call.
- Exit 5 (spawn): the name is taken; relay it.
- Exit 1: relay the error.

A `missing` session can be restarted only in the folder it moved to, if the user names
it: pass that folder. Claude finds the conversation there when its transcripts moved with
the folder (its `~/.claude/projects` entry renamed); if Remote Control does not show as
active, report as above.
