# shellcheck disable=SC2034  # every variable here is read by run.sh, which sources this file
# runner.sh for opencode. Sourced by suit_run; declares how to run this agent.

RUNNER_INTERACTIVE=(opencode --standalone)
RUNNER_HEADLESS=(opencode run)
RUNNER_INSTRUCTIONS=/home/node/.config/opencode/AGENTS.md
# Hosts the agent needs in network mode 'model': the model server from opencode.json.example.
# Add others (a cloud provider, say) with SUIT_NET_ALLOW in suit.env.
RUNNER_HOSTS=(host.containers.internal)
# Plan runs have nobody to answer permission prompts (see the claude runner for why this is ok).
# --format json: every step goes to the plan's log as a JSON line (see `suit plan log`).
RUNNER_PLAN_FLAGS=(--auto --format json)
# The login file (from /connect), so a plan run can save a login it refreshed (see state.sh).
RUNNER_CREDENTIALS=(share/opencode/auth.json)

# runner_model_args HEADLESS MODEL EFFORT   fills RUNNER_MODEL_ARGS for -m/-e (either may be empty).
# HEADLESS is "headless" or empty. Only 'opencode run' has --model; the effort is the model's
# variant: provider/model#variant (variant names come from your opencode.json).
runner_model_args() {
  local headless="$1" model="$2" effort="$3"
  if [[ -z $headless ]]; then
    echo "suit run: note: interactive opencode has no model flag; -m/-e are ignored. Pick a model with /models." >&2
    return 0
  fi
  [[ -n $model ]] || {
    echo "suit run: opencode needs -m provider/model to use -e (it becomes model#effort)" >&2
    return 1
  }
  [[ $model == */* ]] || {
    echo "suit run: opencode models are written provider/model, e.g. local/$model. List them: suit -x -a opencode -- opencode models" >&2
    return 1
  }
  RUNNER_MODEL_ARGS+=(--model "$model${effort:+#$effort}")
}

# runner_usage < LOG   reads a plan run's log and prints "cost <usd>" for each step (see
# hold.sh): opencode's step_finish events carry the step's cost. It is opencode's estimate from
# its own price table (0 for local models), not your provider's bill; opencode cannot tell how
# much credit is left. opencode has no usage windows and no budget flag.
runner_usage() {
  local line
  while IFS= read -r line; do
    [[ $line == '{"type":"step_finish"'* && $line =~ \"cost\":([0-9][0-9.eE+-]*) ]] || continue
    echo "cost ${BASH_REMATCH[1]}"
  done
  return 0
}

# Called before launch. $1 is a private per-run folder (removed afterwards).
# Adds to RUNNER_MOUNTS (state folders through suit_state_mount). May write files into $1.
runner_prepare() {
  local run="$1" d="$SUIT_AGENTS/opencode" cfg
  mkdir -p "$d"/{share,state,cache,dot-opencode,config}

  # Your own config wins over the shipped defaults. It is used as-is.
  cfg="$SUIT_CONFIG/runners/opencode/opencode.json"
  [[ -f $cfg ]] || cfg="$RUNNER_DIR/opencode.json"
  cp -- "$cfg" "$run/opencode.json"

  # Files mounted inside $d/config (AGENTS.md, opencode.json) leave empty placeholders
  # there on the host. That is expected.
  RUNNER_MOUNTS+=(
    --tmpfs "/home/node/.local:rw,exec,nosuid,nodev,mode=1777"
    --tmpfs "/home/node/.cache:rw,exec,nosuid,nodev,mode=1777"
    --tmpfs "/home/node/.config:rw,exec,nosuid,nodev,mode=1777"
  )
  suit_state_mount "$d/share" /home/node/.local/share
  suit_state_mount "$d/state" /home/node/.local/state/opencode
  suit_state_mount "$d/cache" /home/node/.cache/opencode
  suit_state_mount "$d/dot-opencode" /home/node/.opencode
  suit_state_mount "$d/config" /home/node/.config/opencode
  RUNNER_MOUNTS+=(-v "$run/opencode.json:/home/node/.config/opencode/opencode.json:ro")
}
