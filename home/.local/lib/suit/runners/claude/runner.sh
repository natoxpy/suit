# runner.sh for Claude Code. Sourced by suit_run; declares how to run this agent.

RUNNER_INTERACTIVE=(claude)
RUNNER_HEADLESS=(claude -p)
RUNNER_INSTRUCTIONS=/home/node/.claude/CLAUDE.md
# Hosts the agent needs in network mode 'model'. A starting list: if something fails,
# look for refused hosts in ~/.local/share/suit/logs/proxy.log. Log in once with -n open.
RUNNER_HOSTS=(api.anthropic.com)

# Called before launch. $1 is a private per-run folder (removed afterwards).
# Must fill RUNNER_MOUNTS.
runner_prepare() {
  local d="$SUIT_AGENTS/claude"
  mkdir -p "$d/config"

  # suit mounts the instructions at CLAUDE.md inside this folder, so podman leaves an
  # empty CLAUDE.md placeholder in $d/config on the host. That is expected.
  RUNNER_MOUNTS=(
    -v "$d/config:/home/node/.claude"
  )
}
