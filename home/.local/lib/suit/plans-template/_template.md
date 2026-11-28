---
id: 2026-01-31-short-name
status: draft          # draft | queued | approved | in-progress | done | failed | blocked
project: .             # relative to the project root; usually just "."
mode: ro               # ro or rw: the access the executor needs (use ro unless it must edit)
network: model         # model (only the agent's model: almost always this) or open (internet). Never none: the agent needs its model
agent:                 # opencode or claude (empty: the default agent)
model:                 # empty: the agent's default (claude: sonnet, opus...; opencode: provider/model)
effort:                # empty: the default (claude: low..max; opencode: a variant of the model)
capabilities:          # space-separated, from "Capabilities for plans" in your instructions (empty: none)
depends_on: []         # ids of plans that must be done first, e.g. [other-plan-id]
budget:                # optional: stop the run once it has cost this many dollars, e.g. 0.50 (claude only)
as:                    # optional: a role from "Roles for plans" (e.g. reviewer); never changes mode or network
---
# Goal
One or two sentences.

# Context
What the executor needs to know that isn't obvious from the files.

# Steps
Use paths relative to the project root (src/Main.java), never absolute host paths.
- [ ] 1. ...
- [ ] 2. ...

# Done when
Concrete checks (commands to run, expected output, files that must exist).

# Results
(executor fills this in)
