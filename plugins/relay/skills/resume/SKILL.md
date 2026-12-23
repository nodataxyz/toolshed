---
name: resume
description: Start again the Claude sessions the last relay:wrapup closed, those the user picks - each a fresh session in tmux, with Remote Control, told to read its resume note and continue. Use when the user asks for relay:resume, or to restart or pick up the work closed by a wrap-up. Not for a session that crashed or was exited, nor to reopen an old conversation - relay:revive does that.
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/resume.sh *), Read(~/*/*/notebooks/**), Read(~/**/notes/**)
---

# Resume the sessions a wrap-up closed

In text, always name this skill `/relay:resume`: a bare `/resume` is Claude Code's own,
which reopens a past conversation.

## 1. List

```
${CLAUDE_SKILL_DIR}/scripts/resume.sh list
```

Each line: `<name><TAB><folder><TAB><resume note><TAB><closed at><TAB><state>`, the last
closed first; the note is `-` when the session had nothing open. Nothing printed: say that
no session closed by a wrap-up waits, and stop. State:
- `ready`: can be started.
- `note-gone`: so can it, but its note was deleted, often because the work was finished
  since; it would start without instructions.
- `running`: a Claude session already runs in its folder. Not offered: say so.
- `missing`: its folder is gone. Not offered: say so.

## 2. Ask which to start

Read each note and show the sessions, numbered: name, folder, and the next step its note
gives, in one line. Ask which to start with AskUserQuestion (multiSelect; 4 options at
most, else the numbered list in text).
When several share a
folder, say that only one can be started now: one session per folder; the others stay on
the list. Never start one the user did not pick, nor all of
them on your own.

## 3. Start each one picked

```
${CLAUDE_SKILL_DIR}/scripts/resume.sh start '<name>' '<folder>' '<resume note, or ->'
```

It starts it through spawn, tells it to read its note, and takes it off the list. Report
the session URL and the attach command from its output. On a non-zero exit, relay the
message: the session stays on the list. Exit 3: Claude was slow to show and its session is
left open; if it comes up, drop it from the list, or it would be offered again.

The sessions not picked stay on it too, offered next time. When the user says one is no
longer wanted: `${CLAUDE_SKILL_DIR}/scripts/resume.sh drop '<name>' '<folder>' '<resume note, or ->'`.
