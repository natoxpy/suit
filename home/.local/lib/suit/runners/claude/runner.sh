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

# runner_usage < LOG   reads a plan run's log and prints, for hold.sh:
#   window <name> <utilization> <reset epoch>   each usage window it reports (0.63 = 63% used)
#   rejected <limit type> <reset epoch>         each usage limit that refused the agent
#   cost <usd>                                  the run's cost (its result line's total_cost_usd;
#                                               on a subscription, what it would have cost)
# Claude logs a rate_limit_event line like this one (one line, shortened here):
#   {"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1795771200,
#    "rateLimitType":"five_hour","unifiedWindows":{"five_hour":{"utilization":0.63,
#    "resetsAt":1795771200,"status":"allowed"},"seven_day":{...}}}}
# Refused means its status is "rejected", or a window is used up (utilization 1 or more).
# Plain bash, no jq: jq is optional on the host.
runner_usage() {
  local line uw='"unifiedWindows":{' cc='}}' top wins name body util reset
  while IFS= read -r line; do
    if [[ $line == '{"type":"result"'* && $line =~ \"total_cost_usd\":([0-9][0-9.eE+-]*) ]]; then
      echo "cost ${BASH_REMATCH[1]}"
      continue
    fi
    [[ $line == *'"type":"rate_limit_event"'* ]] || continue
    # Split off the windows: they hold "status" and "resetsAt" keys of their own.
    top="$line" wins=""
    if [[ $line == *"$uw"* ]]; then
      wins="${line#*"$uw"}" # what follows "unifiedWindows":{
      top="${line%%"$uw"*}${wins#*"$cc"}"
      wins="${wins%%"$cc"*}}" # up to the end of the last window (windows hold no objects)
    fi
    if [[ $top =~ \"status\":\"rejected\" ]]; then
      name="" reset=""
      [[ $top =~ \"rateLimitType\":\"([a-z_]+)\" ]] && name="${BASH_REMATCH[1]}"
      [[ $top =~ \"resetsAt\":([0-9]+) ]] && reset="${BASH_REMATCH[1]}"
      echo "rejected ${name:-unknown} $reset"
    fi
    # Each window: "name":{...}. Printed as "window <name> <utilization> <reset epoch>" (hold.sh
    # holds claude before the wall, at SUIT_LIMIT_PAUSE_AT); a used-up one counts as refused too.
    while [[ $wins =~ \"([a-z_]+)\":\{([^{}]*)\} ]]; do
      wins="${wins#*"${BASH_REMATCH[0]}"}"
      name="${BASH_REMATCH[1]}" body="${BASH_REMATCH[2]}"
      [[ $body =~ \"utilization\":([0-9]+(\.[0-9]+)?) ]] || continue
      util="${BASH_REMATCH[1]}" reset=""
      [[ $body =~ \"resetsAt\":([0-9]+) ]] && reset="${BASH_REMATCH[1]}"
      echo "window $name $util $reset"
      if ((${util%%.*} >= 1)); then echo "rejected $name $reset"; fi
    done
  done
  return 0
}

# runner_budget_args USD   fills RUNNER_BUDGET_ARGS: a plan's budget: (claude stops the run
# when it has cost that much)
runner_budget_args() {
  RUNNER_BUDGET_ARGS+=(--max-budget-usd "$1")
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
