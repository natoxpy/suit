# runner.sh for opencode. Sourced by suit_run; declares how to run this agent.

RUNNER_INTERACTIVE=(opencode --standalone)
RUNNER_HEADLESS=(opencode run)
RUNNER_INSTRUCTIONS=/home/node/.config/opencode/AGENTS.md
# Hosts the agent needs in network mode 'model': the model server from opencode.json.example.
# Add others (a cloud provider, say) with SUIT_NET_ALLOW in suit.env.
RUNNER_HOSTS=(host.containers.internal)

# Called before launch. $1 is a private per-run folder (removed afterwards).
# Must fill RUNNER_MOUNTS. May write files into $1.
runner_prepare() {
  local run="$1" d="$SUIT_AGENTS/opencode" cfg
  mkdir -p "$d"/{share,state,cache,dot-opencode,config}

  # Your own config wins over the shipped defaults. It is used as-is.
  cfg="$SUIT_CONFIG/runners/opencode/opencode.json"
  [[ -f $cfg ]] || cfg="$RUNNER_DIR/opencode.json"
  cp -- "$cfg" "$run/opencode.json"

  # Files mounted inside $d/config (AGENTS.md, opencode.json) leave empty placeholders
  # there on the host. That is expected.
  RUNNER_MOUNTS=(
    --tmpfs "/home/node/.local:rw,exec,nosuid,nodev,mode=1777"
    --tmpfs "/home/node/.cache:rw,exec,nosuid,nodev,mode=1777"
    --tmpfs "/home/node/.config:rw,exec,nosuid,nodev,mode=1777"
    -v "$d/share:/home/node/.local/share"
    -v "$d/state:/home/node/.local/state/opencode"
    -v "$d/cache:/home/node/.cache/opencode"
    -v "$d/dot-opencode:/home/node/.opencode"
    -v "$d/config:/home/node/.config/opencode"
    -v "$run/opencode.json:/home/node/.config/opencode/opencode.json:ro"
  )
}
