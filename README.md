# suit

suit runs AI coding agents (opencode, Claude Code) in locked-down containers. You choose the
tools the container has ("capabilities": OpenSCAD, PDF tools, a headless browser, Java,
LibreOffice, ...), and the agent is told exactly what it has, which folders it can see and what
network it can reach. Agents can also write **plans**: small tasks that run later, headless, on
their own or after your approval.

- Rootless podman; the project is the only host folder a container sees, read-only by default.
- By default an agent reaches only its model, through a small proxy.
- Plain bash, installed with GNU Stow. Arch Linux is the home platform.

## Install

One-time host setup (rootless podman, subuid ranges, stow): see [host/README.md](host/README.md).

    ./install.sh          # links suit into ~ (stow); touches nothing else
    suit doctor           # host checks
    suit rebuild          # builds the base, the proxy and both agents (slow the first time)
    suit doctor --deep    # starts containers and checks the isolation

Optional: `sudo pacman -S jq` so `suit plan log` can show plan logs readably.
Settings go in `~/.config/suit/suit.env`: start from [suit.env.example](suit.env.example), which
lists every setting with its default.

Remove: `./install.sh --uninstall` (links only), or add `--purge-data` / `--purge-config`.

## Sessions

    suit ~/projects/thing                  # opencode, project read-only
    suit -w ~/projects/thing               # writable
    suit -a claude -m sonnet -e low .      # Claude Code, with a model and an effort
    suit pdf openscad -w .                 # with two capabilities (build first: suit mix pdf openscad)
    suit -x . -- python --version          # run a command instead of the agent (bare -x: a shell)

| Flag | Meaning |
|---|---|
| `-w` / `-r` | project writable / read-only (default) |
| `-R P` / `-W P` | keep sub-path P read-only in a writable project / writable in a read-only one |
| `-a NAME` | agent: `opencode` (default, `SUIT_RUNNER`) or `claude` |
| `-m M`, `-e E` | model and effort. claude: `sonnet`, `opus`...; effort `low`..`max`. opencode: `provider/model`, effort = a variant of it (headless only) |
| `-n MODE` | network: `model` (default), `open`, `none` |
| `-x` | run a command in the container instead of the agent |

Every container gets, besides the project at `/workspace`:

- `/scratch`: persistent, per project, shared by every agent on that project;
- `/plans`: the project's plans (writable);
- a throwaway home and `/tmp`;
- instructions describing all of the above (mode, mounts, network, capabilities, plan rules).

suit refuses to mount `/`, your home or a folder above it, and its own data and settings.

## Capabilities

A capability is a folder with a Dockerfile fragment and a `capability.md` (first line: the
description shown by `suit list`; the rest: notes for the agent). Shipped: `browser`, `java17`,
`libre`, `node`, `openscad`, `pdf`, `python`. Your own go in `~/.config/suit/capabilities/<name>/`
and win over shipped ones with the same name.

    suit list                   # agents, capabilities, roles, built images (and which are stale)
    suit mix pdf openscad       # build base + capabilities + the default agent (-a for another)
    suit remove pdf openscad

Images know what they were built from: `suit list` marks an image stale when the base, its agent
or one of its capabilities changed, and says which. `suit rebuild` rebuilds; `suit rebuild --fresh`
skips the build cache so packages really update.

## Roles

A role is a prepared agent: `suit --as planner ~/box` adds the role's text to the agent's
instructions. suit ships `planner` (writes plans for other agents, follows them and checks their
work) and `reviewer` (checks finished work against its plan's "Done when", fixes nothing). Add
your own, or override these, in `~/.config/suit/roles/<name>.md`:

    ---
    agent: claude        # all optional: defaults when you start it with --as
    model: opus          # model/effort count only when this agent runs
    effort: high
    mode: ro
    network: model
    capabilities: browser
    ---
    One line describing the role (shown by suit list).
    Everything else: what the agent should know and do in this role.

Your flags win over the header, and capabilities add up. A plan can use a role too (`as:
reviewer`): its agent gets the role's text, agent, model and capabilities, unless the plan sets
its own. A role never sets a plan's mode or network: agents pick roles, so a plan's access stays
what its own header (and your approval) says. Agents see every role in their instructions.

## Agents

- **opencode**: your config goes in `~/.config/suit/runners/opencode/opencode.json` (start from
  `home/.local/lib/suit/runners/opencode/opencode.json.example`); logins from `/connect` persist.
- **claude** (Claude Code): log in once interactively, `suit -a claude -n open .`; the login
  persists.

Each agent keeps its state in `~/.local/share/suit/agents/<agent>/`. Plan runs see that state but
cannot change it (overlay mounts); only a login they refreshed is saved back.

## Network

| Mode | What the agent can reach |
|---|---|
| `model` (default) | only its model's hosts plus `SUIT_NET_ALLOW`, through a per-run proxy; nothing can go around it |
| `open` | the internet |
| `none` | nothing |

Plans can use `model` or `open`, not `none`: the agent itself needs its model.

More hosts for `model`, in `~/.config/suit/suit.env` (space-separated, quoted):

    SUIT_NET_ALLOW="docs.python.org github.com *.github.com"   # every agent
    SUIT_NET_ALLOW_claude="docs.anthropic.com"                 # claude only (any agent's name works)

`*.github.com` matches subdomains only (`api.github.com`), so list `github.com` itself too if
needed. Each run starts its own proxy, so changes apply from the next session or plan. When the
proxy refused something, suit says so at the end of the session (or in the plan's log):
`suit: the proxy refused: pypi.org (add them to SUIT_NET_ALLOW ...)`, and keeps a history in
`~/.local/share/suit/logs/proxy.log`.

## Plans

A plan is a markdown file with a small header, one task each, run later by an agent with nobody
watching. Agents write them inside a session (`plan-new <name>` creates one from the template)
and can wait for them (`plan-wait <id>`). A plan runs:

- **on its own**, once queued, if it is read-only and has no internet (`mode: ro`, `network: model`);
- **after your approval** if it writes (`mode: rw`) or wants the internet (`network: open`).
  An approval covers exactly the text you approved: any later edit resets the plan to draft.

```
---
id: 2026-01-31-fix-readme
status: queued          # draft | queued | approved | in-progress | done | failed | blocked
project: .
mode: ro                # ro | rw
network: model          # model | open (no none: the agent needs its model)
agent:                  # opencode | claude (empty: the default)
model:                  # allowed models: SUIT_MODELS_<agent> in suit.env
effort:
capabilities:
depends_on: []
---
# Goal / # Context / # Steps / # Done when / # Results
```

    suit plan                       # this project's plans: what needs you first
    suit plan review <id>           # read it, approve it
    suit plan approve <id>|all
    suit plan auto-approve on --for 8h   # approve writable plans for you for 8 hours (see below)
    suit plan run <id>              # run one now (the dispatcher does this for you)
    suit plan log <id> [--full]     # what the agent did: commands, files, errors, answer, cost
    suit plan log <id> -f -n 20     # follow a running plan: the last 20 lines, then new ones (Ctrl-C)
    suit plan stop <id>
    suit plan archive [days]        # move old done plans (and their logs) to plans/archive/

`-C <dir>` picks another project: `suit plan -C ~/projects/thing review fix`.

**Auto-approve** (one project, opt-in): `suit plan auto-approve on [--for 30m|8h|2d]` lets the
dispatcher approve that project's queued `mode: rw` plans with `network: model` without asking
you; `off` ends it, no argument shows it. Plans with `network: open` always wait for you. Each one
gets an "auto-approved" line in its log, and an approval still covers only that text: a later
edit resets the plan to draft. The switch lives in `~/.local/share/suit/guard/auto-approve/`,
which no container sees, so no agent can turn it on. It is risky: any agent in the project can
queue a plan, including one misled by a file it read, and you see the work only after it ran.
Prefer `--for`, and check the results (git diff) afterwards. `suit plan` and
`suit dispatch status` show it while it is on; `suit doctor` warns. Agents started while it is on are told
(until when, and that `network: open` still waits for you), so a planner stops asking you to
review those plans.
Tell planners which models to use in `~/.config/suit/runners/<agent>/models.md`.

## Dispatcher

`suit dispatch` runs queued and approved plans of every project you used suit in, one at a time
by default, in dependency order. It never starts by itself.

    suit dispatch                   # in this terminal
    suit dispatch start             # as a systemd user service (enable it: systemctl --user enable suit-dispatch)
    suit dispatch status            # running plans, plans waiting for you, limits
    suit dispatch pause | resume    # keep running but start nothing new
    suit dispatch stop [--now]      # let running plans finish (--now: stop them too)
    suit dispatch release claude [--requeue]   # end a hold now (--requeue: retry the plans it failed)

Limits in `suit.env`, reread while it runs: `SUIT_DISPATCH_MAX` (plans at once, 1),
`SUIT_DISPATCH_DAILY` (starts per day, 250), `SUIT_DISPATCH_INTERVAL` (seconds, 10). Only one
writable plan runs per project at a time; `SUIT_PLAN_WRITERS=4` lets 4 run side by side. That is
unsafe: they can overwrite each other's files and collide in git, so use it only when your plans
write separate files. `suit doctor` warns while it is above 1.

**Holds.** An agent that cannot work is held: its plans wait, other agents keep running.
- claude refused by a usage limit: held until the limit resets. The cut-off plan goes back in
  line if it is read-only (failed after a third time); a writable one becomes failed, since it
  may have left half-done changes: check them, then `suit dispatch release claude --requeue`.
- Plans ending without a status `SUIT_FAIL_HOLD_AFTER` times in a row (3; out of credits, model
  server down): that agent is held `SUIT_FAIL_HOLD_MINUTES` (30). For models written
  `provider/model` only that provider is held, so a local model keeps running while a paid one
  is out of credits. When the hold ends, the next plan is the test: if it fails too, the hold
  comes back twice as long, up to 8 hours.
- A usage window at `SUIT_LIMIT_PAUSE_AT` (0.9 = 90%; `SUIT_LIMIT_PAUSE_AT_claude` for claude
  only) after a plan: held until that window resets, so the rest is left for your own sessions.
  The plan itself ends normally. `1` = hold only when refused. suit sees the figures only when a
  plan runs, so your own use shows up at the next plan.

- Today's spending at `SUIT_DAILY_BUDGET_<agent>` or `SUIT_DAILY_BUDGET_<agent>_<provider>`
  (dollars): held until midnight. Costs are what the agents report (claude's is notional on a
  subscription; opencode's is its own estimate, 0 for local models). Every run's cost goes to
  `~/.local/share/suit/logs/spend.log`. A running plan finishes, so a budget can be passed by one plan.

`suit dispatch status` lists holds, the plans they failed, each agent's usage windows as of its
last plan, and today's spending; a plan run by hand while its agent is held waits too.

Agents are told every capability (not only the ones their session has), so a plan can ask for
the tools its agent needs in `capabilities:`. If that combination was never mixed for the
plan's agent, `suit plan run` builds it first (`SUIT_PLAN_BUILD=1`, the default; output in
`logs/<id>.build.log`) or, with `SUIT_PLAN_BUILD=0`, blocks the plan with the `suit mix` to run.
A missing base or agent image blocks the plan (`suit rebuild`).

A plan can cap its own cost with `budget: 0.50` in its header (claude only: `--max-budget-usd`;
blocked for opencode, which has no such flag). A plan stopped by it becomes failed.

## Files

| Where | What |
|---|---|
| `~/.config/suit/` | `suit.env`, your capabilities, agent configs and `models.md`, notes overriding the shipped agent notes |
| `~/.local/share/suit/projects/<name>-<hash>/` | per project: `plans/`, `scratch/`, `logs/` |
| `~/.local/share/suit/agents/` | agent logins and state |
| `~/.local/share/suit/guard/` | approvals, locks, dispatcher state; never mounted into a container |
| `~/.local/share/suit/containers/` | suit's own image store |

## Development

    tests/run                 # the whole suite (~1 minute); tests/run plans run ... for some areas

The tests are plain bash with a fake podman: they need no containers and never touch your real
suit data. Lint with `shellcheck` (settings in `.shellcheckrc`) and format with `shfmt`
(`.editorconfig`). Notes for AI assistants working on suit are in `CLAUDE.md`.
