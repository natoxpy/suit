# runner.sh for Claude Code. Sourced by suit_run; declares how to run this agent.

RUNNER_INTERACTIVE=(claude)
RUNNER_HEADLESS=(claude -p)
RUNNER_INSTRUCTIONS=/home/node/.claude/CLAUDE.md

# Called before launch. $1 is a private per-run folder (removed afterwards).
# Must fill RUNNER_MOUNTS.
runner_prepare() {
  local d="$SUIT_AGENTS/claude"
  mkdir -p "$d/config"

  RUNNER_MOUNTS=(
    -v "$d/config:/home/node/.claude"
  )
}
