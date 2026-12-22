---
name: reload
description: Update a plugin from its marketplace, then reload the plugins of the Claude sessions running on this machine - typing /reload-plugins into each one in tmux (a busy one queues it until its turn ends), skipping any whose input holds unsent text or shows a dialog, and listing those outside tmux (Remote Control sessions of the Claude app) for the user to reload there. Takes <plugin>@<marketplace>. Use when the user asks to update a plugin and reload the running sessions, or to push a plugin change to them.
argument-hint: <plugin>@<marketplace> [--under <folder>]
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/reload.sh *)
---

# Update a plugin and reload running sessions

Arguments: `<plugin>@<marketplace>` (`relay@toolshed`), and optionally `--under <folder>`
to reload only the sessions started in that folder or below it.

## 1. Update

```
${CLAUDE_SKILL_DIR}/scripts/reload.sh update <plugin>@<marketplace>
```

It refreshes the marketplace, updates the plugin, and prints
`<old version><TAB><new version>`. Report both; the same version twice means it was
already the latest: say so and go on, as sessions started before an earlier update
still run their old copy. Exit 1: relay the error and stop.

## 2. Reload the sessions

```
${CLAUDE_SKILL_DIR}/scripts/reload.sh sessions [--under <folder>]
```

Run it with a 600000 ms timeout: it handles the sessions one after another, up to about
20 s each.

It types `/reload-plugins` into the pane of each running Claude session in tmux, this
one included, and prints one line per session:
`<result><TAB><name><TAB><pane><TAB><folder><TAB><detail>`.

- `reloaded`: done, confirmed by its transcript.
- `queued`: it was busy; the command runs when its turn ends (this session's own does,
  so its reload comes after this report).
- `skipped`: not sent, or sent without confirmation; the detail says why: unsent text
  in its input (the user's draft is left alone, and not shown), a dialog or prompt open
  (an Enter would answer it), a notice above its input (it takes the keys; 0 dismisses
  it), a pane in tmux copy mode or that no longer runs it, the
  command typed but not read back (it stays in the input), no reload in its transcript
  in time.
- `manual`: not in tmux; the user types `/reload-plugins` in it: in the Claude app for
  a Remote Control session.

Report a table: session name, folder, result, detail. Then list what the user must do:
each `manual` session by name, and each `skipped` one with its reason, to type
`/reload-plugins` there once it is free. Never retry a skipped session on your own: a
user may be typing in it.
