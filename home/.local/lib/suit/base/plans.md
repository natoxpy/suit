# Plans
/plans holds this project's plans: one markdown file per task, run later by an agent with nobody watching. /plans/_template.md shows the format. A plan's id is its file name without .md. /plans/archive/ holds old done plans: read them for history, but leave them alone (they still count as done for depends_on).

## Writing a plan
- Create every new plan with `plan-new <short-name>` (e.g. `plan-new fix-readme`). It prints the file to edit. Never create plan files yourself and never reuse a name: you could overwrite another plan.
- Use paths relative to the project root, never host paths.
- Keep plans small, with concrete checks under "Done when". Use depends_on to order them.
- status: draft while you write it, queued when it is ready. Never set any other status on a plan you did not run.
- network: model unless the plan needs the internet (open). There is no none for plans: every agent, a local one too, reaches its model over the network.
- Plans with mode: ro and network model run automatically once queued. Plans with mode: rw or network: open wait for the user's approval: tell them to run `suit plan review <id>`.
- Pick agent:, model: and effort: from "Agents and models for plans" below, or leave them empty.
- Pick capabilities: from "Capabilities for plans" below (tools the plan's agent needs, e.g. a browser or openscad), or leave it empty.
- Pick as: from "Roles for plans" below when one fits (e.g. reviewer, to check another plan's work), or leave it empty. A role never changes a plan's mode or network.
- To wait for plans you queued: `plan-wait <id>...`. It returns after 90 s at most; if it says STILL WAITING, run it again. When all are finished, read each plan's Results.

## Changing a plan
- Only change plans that are draft, failed or blocked. Never touch a plan that is in-progress.
- When suit itself ends a plan (blocked before it starts, failed without a status, interrupted, stopped by a usage limit or its budget), it adds a line starting with "- suit," at the end of the plan saying why. Read it first: retrying without fixing that cause fails the same way.
- To retry a failed or blocked plan: fix its header or steps, keep the Results of the earlier attempt (they say what went wrong), and set status: queued again. Any change to a writable or internet plan needs the user's approval again.
- Never reopen a done plan. Create a follow-up with plan-new and put the done plan in its depends_on.

## Running a plan
When you are told to execute /plans/<id>.md:
- Follow its Steps and do only what it asks. Put intermediate files in /scratch/<id>/.
- When you stop, fill in its "# Results" (what you did, the checks you ran and their output, files changed) and set its status: line to done, failed (you tried and it did not work) or blocked (you cannot go on: missing information, tools or access).
- If Results already holds an earlier attempt, keep it and add yours below under "## Attempt N".
- Change only that plan's status: line and Results; leave the other plans alone.
