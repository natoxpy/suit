# run.sh: start an agent in a container with the project mounted.
# Isolation flags live here once, and `suit doctor --deep` tests the very same flags.

# Fills the global array SUIT_HARDEN with the flags every container gets.
suit_harden_flags() {
  local uid gid
  uid="$(id -u)"
  gid="$(id -g)"
  SUIT_HARDEN=(
    --userns=keep-id --user "$uid:$gid" # files written to mounts belong to you
    --cap-drop ALL --security-opt no-new-privileges
    --tmpfs "/home/node:rw,exec,nosuid,nodev,mode=1777" # podman rejects uid=/gid= here
    --tmpfs "/tmp:rw,exec,nosuid,nodev,mode=1777"
    -e HOME=/home/node
  )
  # Under systemd podman also logs every container's output to the journal: a plan's events
  # would be stored twice (its log has them). suit reads output as it comes, never `podman logs`.
  if [[ $SUIT_PODMAN_QUIET == 1 && ${SUIT_ENGINE##*/} == podman ]]; then SUIT_HARDEN+=(--log-driver none); fi
  return 0
}

suit_runners() {
  local d
  for d in "$SUIT_LIB"/runners/*/; do
    [[ -f "$d/runner.sh" ]] && basename "$d"
  done
  return 0
}

# Sets RUNNER_NAME and RUNNER_DIR, then sources the runner's declarations.
suit_load_runner() {
  local name="$1" f="$SUIT_LIB/runners/$1/runner.sh"
  if [[ ! -f $f ]]; then
    echo "suit: unknown agent '$name'. Available: $(suit_runners | paste -sd' ')" >&2
    return 1
  fi
  RUNNER_NAME="$name"
  # shellcheck disable=SC2034  # RUNNER_DIR: read by instructions.sh and runner.sh; RUNNER_HOSTS: net.sh
  RUNNER_DIR="$SUIT_LIB/runners/$name"
  # shellcheck disable=SC2034
  RUNNER_HOSTS=()            # optional in runner.sh: hosts the agent needs in network mode 'model'
  unset -f runner_model_args # optional in runner.sh: turns -m/-e into agent flags
  unset -f runner_usage      # optional in runner.sh: reads a plan log for usage limits and cost (hold.sh)
  unset -f runner_budget_args # optional in runner.sh: turns a plan's budget: into agent flags
  RUNNER_PLAN_FLAGS=()
  RUNNER_CREDENTIALS=() # optional in runner.sh: login files, relative to $SUIT_AGENTS/<runner>       # optional in runner.sh: extra flags for plan runs (no prompts)
  # shellcheck disable=SC1090
  source "$f"
}

# suit_mount_refused DIR   prints why DIR must not be mounted, or nothing if it is fine.
# DIR must already be resolved with realpath.
suit_mount_refused() {
  local dir="$1" home p
  home="$(realpath -m -- "$HOME")"
  if [[ $dir == / ]]; then
    echo "it is the root folder"
  elif [[ $dir == "$home" || $home == "$dir"/* ]]; then
    echo "it is your home folder or contains it"
  else
    for p in "$SUIT_CONFIG" "$SUIT_DATA"; do
      p="$(realpath -m -- "$p")"
      if [[ $dir == "$p" || $dir == "$p"/* || $p == "$dir"/* ]]; then
        echo "it holds suit's own settings or data ($p)"
        return 0
      fi
    done
  fi
}

# suit run [-a agent] [-m model] [-e effort] [-r|-w] [-x] [-n mode] [-R path] [-W path] [dir] [agent args...] [-- agent args...]
# -x runs the arguments as a command in the container instead of starting the agent.
# Defaults: opencode, read-only, current directory (or SUIT_DEFAULT_DIR).
suit_run() {
  # agent, mode and net stay empty until the end of the options: a role (--as) fills in only
  # what you did not give.
  local mode="" exec=0 dir="" real why agent="" net="" model="" effort="" spec m p abs rel run img hint rc=0 role=""
  local -a subs=() subnotes=() submounts=() args=() tty=() extra=() cmd=() caps=() netflags=() nethosts=() rolecaps=()
  local -a SUIT_MOUNT_NOTES=() RUNNER_MOUNTS=()
  local plans pdata # this project's plans folder and its parent (projects/<key>)

  while (($#)); do
    case "$1" in
      -r | --ro) mode=ro ;;
      -w | --rw) mode=rw ;;
      -x | --exec) exec=1 ;;
      --as)
        (($# >= 2)) || {
          echo "suit run: --as needs a role. Roles: $(suit_role_names | paste -sd' ')" >&2
          return 2
        }
        role="$2"
        shift
        ;;
      -a | --agent)
        (($# >= 2)) || {
          echo "suit run: $1 needs a name" >&2
          return 2
        }
        agent="$2"
        shift
        ;;
      -m | --model | -e | --effort)
        (($# >= 2)) || {
          echo "suit run: $1 needs a value" >&2
          return 2
        }
        case "$1" in -m | --model) model="$2" ;; *) effort="$2" ;; esac
        shift
        ;;
      -n | --net)
        (($# >= 2)) || {
          echo "suit run: $1 needs a mode (model, open, none)" >&2
          return 2
        }
        net="$2"
        shift
        ;;
      -R | --ro-dir | -W | --rw-dir)
        (($# >= 2)) || {
          echo "suit run: $1 needs a path" >&2
          return 2
        }
        case "$1" in -R | --ro-dir) subs+=("ro:$2") ;; *) subs+=("rw:$2") ;; esac
        shift
        ;;
      --)
        shift
        args+=("$@")
        break
        ;;
      *)
        if [[ -z $dir && $1 =~ ^[a-z0-9_]+$ ]] && suit_cap_dir "$1" >/dev/null; then
          caps+=("$1") # a capability name, given before the directory
        elif [[ -z $dir && $1 != -* ]]; then
          dir="$1"
        else
          args+=("$1")
        fi
        ;;
    esac
    shift
  done

  # A role: its text goes into the instructions (suit_instructions reads $role), and its header
  # fills in what you did not give. Your flags win; its capabilities are added to yours.
  if [[ -n $role ]]; then
    why="$(suit_role_check "$role")"
    [[ -z $why ]] || {
      echo "suit run: role '$role': ${why//$'\n'/; }" >&2
      return 2
    }
    suit_role_defaults "$role" "$agent"
    agent="$ROLE_EFF_agent"
    model="${model:-$ROLE_EFF_model}"
    effort="${effort:-$ROLE_EFF_effort}"
    mode="${mode:-$ROLE_mode}"
    net="${net:-$ROLE_network}"
    read -r -a rolecaps <<<"$ROLE_capabilities"
    caps+=("${rolecaps[@]}")
    if [[ -n $ROLE_EFF_note ]]; then echo "suit run: $ROLE_EFF_note" >&2; fi
  fi
  agent="${agent:-$SUIT_RUNNER}" mode="${mode:-ro}" net="${net:-$SUIT_NET}"

  if [[ -n ${SUIT_HEADLESS:-} ]] && ((! exec && ${#args[@]} == 0)); then
    echo "suit run: headless mode needs a task, e.g.: SUIT_HEADLESS=1 suit . \"summarize README.md\"" >&2
    return 2
  fi

  case "$net" in
    model | open) ;;
    none) netflags=(--network=none) ;;
    *)
      echo "suit run: unknown network mode '$net' (use model, open or none)" >&2
      return 2
      ;;
  esac

  dir="${dir:-${SUIT_DEFAULT_DIR:-.}}"
  real="$(realpath -e -- "$dir" 2>/dev/null)" || {
    echo "suit run: '$dir' does not exist" >&2
    return 1
  }
  [[ -d $real ]] || {
    echo "suit run: '$dir' is not a directory" >&2
    return 1
  }
  dir="$real"
  why="$(suit_mount_refused "$dir")"
  [[ -z $why ]] || {
    echo "suit run: refusing to mount '$dir': $why. Use a project folder." >&2
    return 1
  }

  for spec in "${subs[@]}"; do
    m="${spec%%:*}"
    p="${spec#*:}"
    [[ $p == /* ]] || p="$dir/$p"
    abs="$(realpath -e -- "$p" 2>/dev/null)" || {
      echo "suit run: no such path: $p" >&2
      return 1
    }
    [[ "$abs" == "$dir"/* ]] || {
      echo "suit run: $abs is not inside $dir" >&2
      return 1
    }
    rel="${abs#"$dir"/}"
    submounts+=(-v "$abs:/workspace/$rel:$m")
    subnotes+=("$rel|$([[ $m == ro ]] && echo READ-ONLY || echo WRITABLE)")
  done

  command -v "$SUIT_ENGINE" >/dev/null 2>&1 || {
    echo "suit run: engine '$SUIT_ENGINE' not found" >&2
    return 1
  }
  suit_load_runner "$agent" || return 1
  suit_engine_env
  img="$SUIT_IMAGE_PREFIX-$RUNNER_NAME"
  hint="suit rebuild $RUNNER_NAME"
  if ((${#caps[@]})); then
    img="$img-$(suit_mix_key "${caps[@]}")"
    hint="suit mix -a $RUNNER_NAME ${caps[*]}"
  fi
  engine image exists "$img" 2>/dev/null || {
    echo "suit run: image $img not built. Run: $hint" >&2
    return 1
  }
  why="$(suit_image_stale_reason "$img")"
  if [[ -n $why ]]; then echo "suit run: note: image $img is stale ($why). Rebuild: $hint" >&2; fi
  if [[ $net == model ]]; then
    engine image exists "$SUIT_IMAGE_PREFIX-proxy" 2>/dev/null || {
      echo "suit run: image $SUIT_IMAGE_PREFIX-proxy not built (needed for network mode 'model'). Run: suit rebuild proxy" >&2
      return 1
    }
  fi

  suit_make_dirs
  # A plan run passes its plans folder: its project: may be a sub-folder with a different key.
  if [[ -z ${SUIT_PLANS_DIR:-} ]]; then suit_project_remember "$dir"; fi
  plans="${SUIT_PLANS_DIR:-$(suit_plans_dir "$dir")}"
  pdata="$(dirname "$plans")"
  mkdir -p "$plans" "$pdata/scratch"
  suit_tmp_sweep # run folders left behind by a suit that was killed
  run="$(mktemp -d "$SUIT_TMP/run.XXXXXX")"
  SUIT_CLEANUP+=("$run")
  # Hold a lock on the run folder while this run lives, so a sweep never takes a live one.
  local runlock
  exec {runlock}>"$run/.lock"
  flock -n "$runlock" || true

  # The folder's name on the host (never its path: that would show your home's layout). It may
  # be the project itself or a folder of projects: the agent decides what that means.
  # A plan's project: subfolder is shown as its path inside the project ("c/a"), so no folder
  # between the two goes missing.
  local wsname="named \"${real##*/}\""
  if [[ -n ${SUIT_PLAN_ROOT:-} && $real == "$SUIT_PLAN_ROOT"/* ]]; then
    wsname="\"${real#"$SUIT_PLAN_ROOT"/}\" inside the plan's project folder \"${SUIT_PLAN_ROOT##*/}\""
  fi
  SUIT_MOUNT_NOTES+=(
    "/workspace: the project ($([[ $mode == ro ]] && echo read-only || echo writable)). On the host this folder is $wsname."
    "/scratch: persistent scratch space for this project. It survives restarts and is shared with other agents on the project."
    "/tmp: private to this session, wiped on exit"
    "/plans: this project's plans (writable). See \"Plans\" below."
  )
  local shots=()
  if [[ -n "${SUIT_SCREENSHOTS:-}" && -d "$SUIT_SCREENSHOTS" ]]; then
    shots=(-v "$SUIT_SCREENSHOTS:/screenshots:ro")
    SUIT_MOUNT_NOTES+=("/screenshots: the user's screenshots (read-only). Refer to them by path; latest.png, if there, is the newest.")
  fi

  if [[ $net == model ]]; then
    suit_net_hosts >"$run/allowed-hosts"
    # shellcheck disable=SC2034  # read by suit_instructions (called below)
    mapfile -t nethosts <"$run/allowed-hosts"
  fi

  suit_instructions "$mode" "${subnotes[@]}" >"$run/INSTRUCTIONS"
  RUNNER_MOUNTS=()
  suit_state_begin "$run" # plan runs get their agent state as overlays (state.sh)
  runner_prepare "$run"

  if [[ -n "${SUIT_HEADLESS:-}" ]]; then
    cmd=("${RUNNER_HEADLESS[@]}")
  else
    cmd=("${RUNNER_INTERACTIVE[@]}")
    [[ -t 0 && -t 1 ]] && tty=(-it)
  fi
  if ((exec)); then # -x: run the given command instead of the agent (default: bash)
    if ((${#args[@]})); then cmd=("${args[@]}"); else cmd=(bash); fi
    args=()
  else
    [[ $net == none ]] && echo "suit run: note: with no network the agent cannot reach its model." >&2
    if [[ -n $model || -n $effort ]]; then
      declare -F runner_model_args >/dev/null || {
        echo "suit run: agent '$RUNNER_NAME' does not support -m/-e" >&2
        return 1
      }
      RUNNER_MODEL_ARGS=()
      runner_model_args "${SUIT_HEADLESS:+headless}" "$model" "$effort" || return 1
      cmd+=("${RUNNER_MODEL_ARGS[@]}")
    fi
    # A plan run (suit plan run) has nobody to answer permission prompts.
    if [[ -n ${SUIT_PLAN_ID:-} ]]; then cmd+=("${RUNNER_PLAN_FLAGS[@]}"); fi
    # A plan's budget: (suit plan run checked that the runner takes one).
    if [[ -n ${SUIT_PLAN_BUDGET:-} ]]; then
      RUNNER_BUDGET_ARGS=()
      runner_budget_args "$SUIT_PLAN_BUDGET" || return 1
      cmd+=("${RUNNER_BUDGET_ARGS[@]}")
    fi
  fi
  [[ -n "${SUIT_NAME:-}" ]] && extra+=(--name "$SUIT_NAME")

  suit_harden_flags
  if [[ $net == model ]]; then
    suit_net_proxy "$run"
    netflags=("${SUIT_NET_FLAGS[@]}")
  fi
  engine run "${tty[@]}" --rm "${extra[@]}" "${SUIT_HARDEN[@]}" "${netflags[@]}" \
    -e TERM=xterm-256color -e COLORTERM=truecolor -e LANG=C.UTF-8 \
    -v "$dir:/workspace:$mode" "${submounts[@]}" \
    -v "$pdata/scratch:/scratch" \
    -v "$plans:/plans" -v "$SUIT_LIB/plans-template/_template.md:/plans/_template.md:ro" \
    -v "$SUIT_LIB/tools/plan-wait:/usr/local/bin/plan-wait:ro" \
    -v "$SUIT_LIB/tools/plan-new:/usr/local/bin/plan-new:ro" \
    "${shots[@]}" \
    "${RUNNER_MOUNTS[@]}" \
    -v "$run/INSTRUCTIONS:$RUNNER_INSTRUCTIONS:ro" \
    -w /workspace \
    "$img" "${cmd[@]}" "${args[@]}" || rc=$?
  suit_state_save_logins
  if [[ $net == model ]]; then suit_net_report "$run" "${SUIT_PLAN_ID:-session} ($RUNNER_NAME, ${dir##*/})"; fi
  return "$rc"
}
