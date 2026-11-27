# shellcheck disable=SC2034  # every variable here is read by run.sh, which sources this file
# runner.sh for Claude Code. Sourced by suit_run; declares how to run this agent.

RUNNER_INTERACTIVE=(claude)
RUNNER_HEADLESS=(claude -p)
RUNNER_INSTRUCTIONS=/home/node/.claude/CLAUDE.md
# Hosts the agent needs in network mode 'model'. A starting list: if something fails,
# look for refused hosts in ~/.local/share/suit/logs/proxy.log. Log in once with -n open.
# platform.claude.com: Claude Code contacts it too (seen refused in the proxy log).
RUNNER_HOSTS=(api.anthropic.com platform.claude.com)
# Plan runs have nobody to answer permission prompts. The container is the sandbox: the
# plan's mode and network (and your approval for rw/open) are the real limits.
# --output-format stream-json --verbose: every step goes to the plan's log as a JSON line,
# which `suit plan log` shows readably.
RUNNER_PLAN_FLAGS=(--dangerously-skip-permissions --output-format stream-json --verbose)
# The login file, so a plan run can save a login it refreshed (see state.sh).
RUNNER_CREDENTIALS=(config/.credentials.json)

# runner_model_args HEADLESS MODEL EFFORT   fills RUNNER_MODEL_ARGS for -m/-e (either may be empty).
# HEADLESS is "headless" or empty. Claude takes both flags in both forms.
runner_model_args() {
  [[ -n $2 ]] && RUNNER_MODEL_ARGS+=(--model "$2")
  if [[ -n $3 ]]; then
    # Claude would only warn about an unknown level and quietly use its default.
    case "$3" in
      low | medium | high | xhigh | max) ;;
      *)
        echo "suit run: claude's effort is low, medium, high, xhigh or max, not '$3'" >&2
        return 1
        ;;
    esac
    RUNNER_MODEL_ARGS+=(--effort "$3")
  fi
  return 0
}

# Called before launch. $1 is a private per-run folder (removed afterwards).
# Adds to RUNNER_MOUNTS; state folders go through suit_state_mount (overlays in plan runs).
runner_prepare() {
  local d="$SUIT_AGENTS/claude"
  mkdir -p "$d/config"

  # suit mounts the instructions at CLAUDE.md inside this folder, so podman leaves an
  # empty CLAUDE.md placeholder in $d/config on the host. That is expected.
  suit_state_mount "$d/config" /home/node/.claude
}
