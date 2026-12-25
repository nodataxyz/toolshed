---
name: restart
description: Restart the Claude app's Remote Control services on this machine without losing their sessions - list the sessions running under them, ask the user, restart, then resume each conversation in a tmux session with Remote Control (through spawn), this session included. Use when the user asks to restart the Remote Control services or servers, or when an update they asked for needs it to load (a plugin's update steps). Not for a session that already stopped - relay:revive does that - nor to reload a plugin in tmux sessions - relay:reload does that.
argument-hint: "[report]"
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/restart.sh list), Bash(${CLAUDE_SKILL_DIR}/scripts/restart.sh report)
---

# Restart the Remote Control services

A restart ends every session under the services. Never run `systemctl restart` or `stop`
on them yourself: this script resumes the sessions, that does not.

Argument `report`: this session launched a restart, was ended by it and now runs in tmux.
Go to step 4.

## 1. List

```
${CLAUDE_SKILL_DIR}/scripts/restart.sh list
```

Tab-separated lines:
- `service <service>`: one that will restart.
- `session <id>:<status> <name> <service> <folder> <this|-> <obstacle|->`: a Claude session
  that will end; the folder is the one it is resumed in. `this`: the one you run in.
  `untrusted`: Claude would ask in a terminal whether to trust its folder, so it cannot be
  resumed until the user has answered: they run `claude` in that folder once.
  `no-conversation`: nothing to resume yet, or its folder
  is gone; it does not come back.
- `other <kind> <name> <service> <folder>`: another Claude session, a background one for
  instance; it ends and is not resumed.
- `tmux <service> <names>`: the tmux server runs under that service, so all these tmux
  sessions end; only the Claude sessions in them are resumed.

Sessions not listed (those in tmux, usually) are not touched.

## 2. Ask

Show the sessions: name, folder, status, which one is this, which have an obstacle, and
the `other` and `tmux` ones. Say that:
- each without an obstacle comes back in tmux, under a new entry in the Claude app; the
  old entry stays, ended;
- it keeps its conversation, not its background tasks and subagents, nor a model, effort
  or permission mode chosen for it alone;
- one that is not `idle` is cut off mid-turn, then told to continue.

Then ask with AskUserQuestion: "Restart now" / "Not now". With untrusted sessions, put
first "Wait: I trust the folders first", then list again once they say it is done. Ask
even when the request came from another skill or session, and when no session is listed.
Never restart without the user's own answer to this list.

## 3. Restart

```
${CLAUDE_SKILL_DIR}/scripts/restart.sh run '<id>:<status>' ...
```

with every session of the list the user approved, as printed. It launches the restart and
returns at once. Exit 1: nothing restarted; if the list has changed, go back to step 1.

If this session was on the list, it ends now and is resumed last, told to run step 4: end
the turn. Else go on.

## 4. Report

```
${CLAUDE_SKILL_DIR}/scripts/restart.sh report
```

Use a 600000 ms timeout: it waits for the restart to end, up to about a minute per
session. It prints `at <date>`, then `<result><TAB><id><TAB><name><TAB><detail>`:
- `resumed`: back in tmux; the detail gives its earlier status, attach command and name in
  the Claude app.
- `unconfirmed`: its tmux session is open, but Remote Control did not show in time.
- `not-resumed`: the detail says why, and how to resume it by hand when it can be.
- `restarted`, `service-down`: a service, with its state.

Report the sessions that are not back first, each with its reason, then the others with
their name in the app. Never retry one on your own. Then go on with what the restart was
for (the rest of the update's steps), if anything. A `report` dated before the launch shows
an earlier restart, as this one stopped at its start: say so, and restart nothing.
