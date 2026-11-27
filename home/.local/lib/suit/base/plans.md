# Plans
/plans holds this project's plans: one markdown file per task, run later by an agent with nobody watching. /plans/_template.md shows the format.

## Writing a plan
- Copy /plans/_template.md to /plans/<YYYY-MM-DD>-<short-name>.md and fill it in. Use paths relative to the project root, never host paths.
- Keep plans small, with concrete checks under "Done when". Use depends_on to order them.
- status: draft while you write it, queued when it is ready. Never set any other status on a plan you did not run.
- Plans with mode: ro and network model or none run automatically once queued. Plans with mode: rw or network: open wait for the user's approval: tell them to run `suit plan review <id>`.
- Pick agent:, model: and effort: from "Agents and models for plans" below, or leave them empty.
- To wait for plans you queued: `plan-wait <id>...`. It returns after 90 s at most; if it says STILL WAITING, run it again. When all are finished, read each plan's Results.

## Running a plan
When you are told to execute /plans/<id>.md:
- Follow its Steps and do only what it asks. Put intermediate files in /scratch/<id>/.
- When you stop, fill in its "# Results" (what you did, the checks you ran and their output, files changed) and set its status: line to done, failed (you tried and it did not work) or blocked (you cannot go on: missing information, tools or access).
- Change only that plan's status: line and Results; leave the other plans alone.
