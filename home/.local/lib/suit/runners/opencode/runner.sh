# runner.sh for opencode. Sourced by suit_run; declares how to run this agent.

RUNNER_INTERACTIVE=(opencode --standalone)
RUNNER_HEADLESS=(opencode run)
RUNNER_INSTRUCTIONS=/home/node/.config/opencode/AGENTS.md

runner_prepare() {
  local run="$1" d="$SUIT_AGENTS/opencode" tpl name base
  local -a names=()
  mkdir -p "$d"/{share,state,cache,dot-opencode,config}

  local cfg="$SUIT_CONFIG/runners/opencode/opencode.json"
  if [[ -f $cfg ]]; then
    cp "$cfg" "$run/opencode.json"          # your own config, used verbatim
  else
    tpl="$RUNNER_DIR/opencode.json.template"
    mapfile -t names < <(grep -o '@[A-Za-z_][A-Za-z0-9_]*@' "$tpl" | tr -d '@' | sort -u)
    for name in "${names[@]}"; do
      base="${name%_JSON}"
      if [[ ! -v $base ]]; then
        echo "suit: $tpl uses @$name@ but $base is not set (put it in suit.env)" >&2
        return 1
      fi
      local "$name"
      if [[ $name == *_JSON ]]; then
        printf -v "$name" '%s' "$(suit_json_escape "${!base}")"
      else
        printf -v "$name" '%s' "${!base}"
      fi
    done
    suit_render "$tpl" "$run/opencode.json" "${names[@]}"
  fi

  RUNNER_MOUNTS=(
    --tmpfs "/home/node/.local:rw,exec,nosuid,nodev,mode=1777"
    -v "$d/share:/home/node/.local/share"
    -v "$d/state:/home/node/.local/state/opencode"
    -v "$d/cache:/home/node/.cache/opencode"
    -v "$d/dot-opencode:/home/node/.opencode"
    -v "$d/config:/home/node/.config/opencode"
    -v "$run/opencode.json:/home/node/.config/opencode/opencode.json:ro"
  )
}
