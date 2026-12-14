# toolshed

A shared Claude Code plugin marketplace of small utilities. Enable only the plugins you want.

| Plugin | Skill | Trigger | Does |
|---|---|---|---|
| `relay` | `handoff` | `/handoff <target>` | Draft a self-contained brief of the session, approve it, copy it to `<target>:inbox/`, or with `--local` stage it in `~/send/` for the receiver to pull |
| | `inbox` | `/inbox [--pull <host>]` | Plan and do a received brief with approval, then delete it or queue what is left; `--pull` first moves the briefs staged on `<host>` into `~/inbox/` |
| | `whereami` | `/whereami` | Print `user@host:cwd` of the session |
| | `spawn` | `/spawn <folder>` | Start Claude with Remote Control in a detached tmux session in a folder (path, or a word resolved via `z` then `find`, approved by you), named `<user>@<host>-<folder>` in the Claude app. Refuses a folder where a session is open (tmux or the Claude app); offers a second one in a new git worktree |
| | `revive` | `/revive [days]` | List the Remote Control sessions that stopped (crash, killed tmux session, exit) and restart the ones you pick, resuming each conversation |
| | `scratch` | `/scratch <name> [purpose]` | Create `~/scratch/<name>` with its `README.md` and start Claude with Remote Control there in a detached tmux session, trusting the new folder (an existing one never) |
| | `opencode` | `/opencode [<model-hint>] <request>` | Send a read-only prompt to another model through opencode (model matched from `opencode models`, or the default model) and check its reply. Calls within the auto-approval policy (Gemini, under a cost limit) run without asking; any other needs your approval, which covers the session up to a cost ceiling, then asks again. Default model and policy: the top of `scripts/opencode.sh` |
| `modes` | `chat` | `/chat` | Read-only discussion mode: read files, search the web, no code changes |
| | `wait` | `/wait` | Present a plan and wait for confirmation before implementing |
| | `go` | `/go` | Finisher: simplify, test end-to-end, code-review, then deliver as the repository takes changes (push to its default branch, or a pull request into it or its development branch), worked out from its instructions, branches and rules; `/go local` stops before committing |
| | `reformulate` | `/reformulate [text\|path]` | Restate an instruction as its reader would understand it, list its ambiguities, propose a clearer wording; acts on nothing |
| | `questions` | `/questions [text\|path]`, or "ask me" with open questions | Turn open questions into a sequence of choices with options (recommended first), asked interactively; report the decisions |
| `coding` | `python` | auto on `*.py` | Python conventions and tooling (uv, ruff, ty, polars) |
| | `golang` | auto on `*.go` | Go conventions and tooling (mise, gofmt, go vet, staticcheck) |
| `memo` | `todo` | `/todo`, and when work leaves something open | Track the project's open items in a managed `TODO.md` (`You`, `Now`, `Next`, `Later`), checked after every edit by a hook |
| | `note` | `/note <title>` | Fleeting notes (research, design, work in progress), written only on request, until turned into docs |
| `debrief` | `debrief` | `/debrief [session\|repo\|machine] [period]` | Report what was done today (or another period) in the session, the repository or across the machine: features, fixes, PRs and issues, unfinished work, from git, GitHub events and transcripts |
| | `waiting` | `/waiting`, or "what's waiting on me" | List what waits on you in `nodataxyz` and `polygonteam`: pull requests with your review requested or approved for your merge, open `relay-console` pull requests (finn's go), and the `You` items of both notebooks' TODO files; read-only |
| `review` | `cross-review` | `/cross-review [<pr> \| <base>..<head>] [<model-hint>]` | A pull request or diff reviewed by another model family (relay's `opencode`), every finding verified; posted to the PR only on your approval |
| | `design-review` | `/design-review <base>..<head> [<design-ref>...] [<model-hint>]` | A feature's design across its pull requests: your assessment, then another model family's counter, every claim verified |

## Install

Add to `~/.claude/settings.json`, keeping only the plugins you want:

```json
{
  "extraKnownMarketplaces": {
    "toolshed": { "source": { "source": "github", "repo": "nodataxyz/toolshed" }, "autoUpdate": true }
  },
  "enabledPlugins": {
    "relay@toolshed": true,
    "modes@toolshed": true,
    "coding@toolshed": true,
    "memo@toolshed": true,
    "debrief@toolshed": true
  }
}
```

Or from the CLI:

```bash
claude plugin marketplace add nodataxyz/toolshed
claude plugin install relay@toolshed   # repeat per plugin
```

`opencode` needs [opencode](https://opencode.ai), `jq` and `sqlite3`; provider keys come from opencode
(`opencode auth login`). It reads model prices from the models catalog opencode keeps, and runs opencode only with `--standalone`, never its background service. `debrief` reads GitHub through `gh` when it is logged in; `waiting` also reads the `nodataxyz` and `polygonteam` notebook stores, wherever folio keeps them. `memo` needs [folio](https://github.com/dixie6502/folio) on `PATH`, and `note` needs `wkref` for
its links. Every `TODO.md` and note lives in the current folder's folio notebook, outside the
clones: the owner's `notebooks/` store (the owner's notes repository, cloned where folio
looks for it), or a local `notes/` folder elsewhere. folio's `folio-sync` service
syncs the stores; `memo` never commits. Do not enable it next to another plugin that ships a `todo`
skill: both would manage open items. Design: [`plugins/memo/ARCHITECTURE.md`](plugins/memo/ARCHITECTURE.md).

Skills answer to their bare name (`/go`) unless another skill uses it; then use `/<plugin>:<skill>`,
e.g. `/modes:go`.

## Layout

```
.claude-plugin/marketplace.json   lists every plugin
plugins/<plugin>/
  .claude-plugin/plugin.json      plugin manifest
  skills/<skill>/SKILL.md         one folder per skill
```

To add a plugin: create `plugins/<plugin>/` with that layout, then add it to `marketplace.json`.
To add a skill to an existing plugin: add `plugins/<plugin>/skills/<skill>/` and list it in the
plugin's `description`.

## Develop

Register the local clone instead of GitHub; it is loaded in place, so edits apply
after `/reload-plugins`:

```bash
claude plugin marketplace add path/to/toolshed   # your clone
claude plugin install relay@toolshed
```

Check the layout with `claude plugin validate .` (marketplace) or
`claude plugin validate plugins/<plugin>`.
