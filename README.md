# toolshed

A shared Claude Code plugin marketplace of small utilities. Enable only the plugins you want.

| Plugin | Skill | Trigger | Does |
|---|---|---|---|
| `relay` | `whereami` | `/whereami` | Print `user@host:cwd` of the session |
| | `spawn` | `/spawn <folder>` | Start Claude with Remote Control in a detached tmux session in a folder (path, or a word resolved via `z` then `find`, approved by you), named `<user>@<host>-<folder>` in the Claude app. Refuses a folder where a session is open (tmux or the Claude app); offers a second one in a new git worktree |
| | `revive` | `/revive [days]` | List the Remote Control sessions that stopped (crash, killed tmux session, exit) and restart the ones you pick, resuming each conversation |
| | `restart` | `/relay:restart` | Restart the Claude app's Remote Control services (the `REMOTE_CONTROL_SERVICES` setting), which ends the sessions under them: list those, ask you, restart, then resume each conversation in tmux, the one that asked included; those cut off mid-turn are told to continue |
| | `scratch` | `/scratch <name> [purpose]` | Create `~/scratch/<name>` (the `SCRATCH_ROOT` setting) with its `README.md` and start Claude with Remote Control there in a detached tmux session |
| | `reload` | `/reload <plugin>@<marketplace> [--under <folder>]` | Update a plugin, then type `/reload-plugins` into each running Claude session in tmux (a busy one queues it); skip those with unsent text or a dialog open, list those outside tmux (Remote Control sessions of the Claude app) for you to reload there |
| | `wrapup` | `/wrapup` | Shut down the machine's Claude sessions at the end of the week: ask each to commit, push and write a resume note, close those in tmux that answer ready within 15 minutes, close the tmux sessions left at a shell, then report the work left, what was done and what waits on you. The others, and those outside tmux, are listed for you |
| | `resume` | `/relay:resume` | Start again the sessions `wrapup` closed, those you pick, each a fresh session in tmux told to read its resume note; the others are offered next time. In full: a bare `/resume` is Claude Code's own |
| | `opencode` | `/opencode [<model-hint>] <request>` | Send a read-only prompt to another model through opencode (model matched from `opencode models`, or the default model) and check its reply. Calls within the auto-approval policy (one provider, Gemini by default, under a cost limit) run without asking; any other needs your approval, which covers the session up to a cost ceiling, then asks again. Default model and policy: [settings](#settings) |
| `modes` | `chat` | `/chat` | Read-only discussion mode: read files, search the web, no code changes |
| | `wait` | `/wait` | Present a plan and wait for confirmation before implementing |
| | `go` | `/go` | Finisher: simplify, test end-to-end, code-review, then deliver as the repository takes changes (push to its default branch, or a pull request into it or its development branch), worked out from its instructions, branches and rules; `/go local` stops before committing |
| | `reformulate` | `/reformulate [text\|path]` | Restate an instruction as its reader would understand it, list its ambiguities, propose a clearer wording; acts on nothing |
| | `questions` | `/questions [text\|path]`, or "ask me" with open questions | Turn open questions into a sequence of choices with options (recommended first), asked interactively; report the decisions |
| `coding` | `python` | auto on `*.py` | Python conventions and tooling (uv, ruff, ty, polars) |
| | `golang` | auto on `*.go` | Go conventions and tooling (mise, gofmt, go vet, staticcheck) |
| `review` | `cross-review` | `/cross-review [<pr> \| <base>..<head>] [<model-hint>]` | A pull request or diff reviewed by another model family (relay's `opencode`), every finding verified; posted to the PR only on your approval |
| | `design-review` | `/design-review <base>..<head> [<design-ref>...] [<model-hint>]` | A feature's design across its pull requests: your assessment, then another model family's counter, every claim verified |

Open items, notes and debriefs moved to [`nodataxyz/mneme`](https://github.com/nodataxyz/mneme), as one plugin:
add the marketplace (`claude plugin marketplace add nodataxyz/mneme`), then replace `memo@toolshed`
and `debrief@toolshed` with `memo@mneme`. `/waiting` became `/triage`.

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
    "review@toolshed": true
  }
}
```

Or from the CLI:

```bash
claude plugin marketplace add nodataxyz/toolshed
claude plugin install relay@toolshed   # repeat per plugin
```

`reload`, `restart`, `wrapup` and `resume` need `jq` and `tmux`; `restart` also needs the services to be units of your own systemd (`systemctl --user`). `wrapup` keeps the sessions it closed in
`~/.local/state/toolshed/closed-sessions.json`, which `resume` reads, and takes its closing report from mneme's `debrief` when
installed.

`opencode` needs [opencode](https://opencode.ai), `jq` and `curl`; provider keys come from opencode
(`opencode auth login`). It downloads model prices from the catalog opencode uses (`models.opencode.ai`), and runs opencode only with `--standalone`, never its background service.

Skills answer to their bare name (`/go`) unless another skill uses it; then use `/<plugin>:<skill>`,
e.g. `/modes:go`.

## Settings

The scripts read one file, `~/.config/toolshed/config`, so you change a setting without
a pull request. No file, or no line for a key: its default.

```
# A comment. One KEY=value per line, the value as written: no quotes, no $variables.
OPENCODE_AUTO_MAX_USD=3
SPAWN_FIND_PRUNED_NAMES=.* node_modules go R target venv
```

The file is parsed, never run. A malformed line, an unknown or repeated key, or a file
(or folder) that another user can write stops every script that reads it; a value of the wrong kind
stops the scripts that use its key. The message names the line. Its path comes from the user database (`getent passwd`), not
from `$HOME` or `$XDG_CONFIG_HOME`.

A **preference** can also be set for one command through the environment, as
`TOOLSHED_<key>` (`TOOLSHED_REVIVE_DEFAULT_DAYS=7`), which wins over the file. A **limit**
comes from the file only: `TOOLSHED_<key>` is ignored, with a warning, so no command
can raise it. dixie's `settings.json` makes Claude Code ask you before any write to
`~/.config/toolshed/**`; that guards Claude Code's file tools, it is no sandbox: the
file stays yours to edit.

| Key | Kind | Default | Scope | Used by |
|---|---|---|---|---|
| `OPENCODE_DEFAULT_MODEL` | model | `google/gemini-4-neon` | preference | `opencode` without a hint, `cross-review`, `design-review` |
| `OPENCODE_CHUNK_TIMEOUT_MINUTES` | count | `120` | preference | `opencode`: longest wait between two streamed chunks |
| `OPENCODE_AUTO_PROVIDER` | provider | `google` | limit | `opencode`: the only provider whose models run without approval |
| `OPENCODE_AUTO_MAX_USD` | usd | `2` | limit | `opencode`: a session's total without approval |
| `OPENCODE_APPROVAL_MAX_USD` | usd | `5` | limit | `opencode`: what each approval adds to a session's limit |
| `SPAWN_FIND_MAX_DEPTH` | count | `5` | preference | `spawn`: how deep `find` looks under `~` |
| `SPAWN_FIND_PRUNED_NAMES` | globs | `.* node_modules go R target` | preference | `spawn`: folder names `find` skips |
| `REVIVE_DEFAULT_DAYS` | count | `3` | preference | `revive`: days to look back without an argument |
| `REMOTE_CONTROL_SERVICES` | globs | `claude-remote-control@*` | preference | `restart`: the systemd user services that run `claude remote-control` |
| `SCRATCH_ROOT` | path | `~/scratch` | preference | `scratch`: where topics are created; run `claude` there once and trust it, or each topic stops at the trust prompt |
| `GO_DEVELOPMENT_BRANCH_NAMES` | branches | `staging develop dev` | preference | `go`: names a development branch may have, first found wins |

Kinds: **count** a whole number, 1 to 9999; **usd** whole USD, 0 to 9999, no leading zero; **model** a
`provider/model` id as `opencode models` lists it; **provider** the part before the
`/`; **path** an absolute path; **globs** and **branches** names separated by spaces
(patterns with `*` and `?`, for `find -name` or systemd units; branch names).

The reader is `plugins/relay/scripts/config.sh`; `modes` carries an identical copy, as a
plugin is installed alone (`plugins/relay/tests/settings.sh` checks they match).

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

Run `pre-commit install` once per clone: `gitleaks` and `shellcheck` then check each commit.

Check the layout with `claude plugin validate .` (marketplace) or
`claude plugin validate plugins/<plugin>`.
