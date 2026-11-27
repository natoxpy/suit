# mix.sh: build an image from the base, some capabilities and an agent.
#   suit mix [-a agent] <capability>...

# suit_mix_key CAP...   prints the names sorted, without duplicates, joined by "-"
suit_mix_key() {
  printf '%s\n' "$@" | sort -u | paste -sd-
}

# suit_mix_dockerfile CAP...   prints the Dockerfile of a mix: the base plus each capability's
# fragment, sorted. The same text gives the same hash, which is how a changed fragment is noticed.
suit_mix_dockerfile() {
  local name dir
  echo "FROM $SUIT_IMAGE_PREFIX-base"
  for name in $(printf '%s\n' "$@" | sort -u); do
    dir="$(suit_cap_dir "$name")" || return 1
    printf '\n# capability: %s\n' "$name"
    cat "$dir/Dockerfile"
  done
}

suit_mix() {
  local agent="$SUIT_RUNNER" name key mixed ctx base_id rc=0
  local -a caps=()

  while (($#)); do
    case "$1" in
      -a | --agent)
        (($# >= 2)) || {
          echo "suit mix: $1 needs a name" >&2
          return 2
        }
        agent="$2"
        shift
        ;;
      -*)
        echo "suit mix: unknown option '$1'" >&2
        return 2
        ;;
      *) caps+=("$1") ;;
    esac
    shift
  done
  ((${#caps[@]})) || {
    echo "usage: suit mix [-a agent] <capability>..." >&2
    return 2
  }

  for name in "${caps[@]}"; do
    [[ $name =~ ^[a-z0-9_]+$ ]] || {
      echo "suit mix: bad capability name '$name' (use a-z, 0-9, _)" >&2
      return 2
    }
    suit_cap_dir "$name" >/dev/null || {
      echo "suit mix: unknown capability '$name' (it needs a Dockerfile and a capability.md). Try: suit list" >&2
      return 1
    }
  done
  [[ -f "$SUIT_LIB/runners/$agent/Dockerfile" ]] || {
    echo "suit mix: unknown agent '$agent'" >&2
    return 1
  }

  suit_engine_env
  engine image exists "$SUIT_IMAGE_PREFIX-base" 2>/dev/null || {
    echo "suit mix: base image not built. Run: suit rebuild base" >&2
    return 1
  }

  key="$(suit_mix_key "${caps[@]}")"
  mixed="$SUIT_IMAGE_PREFIX-mix-$key"
  base_id="$(suit_base_id)"
  ctx="$(mktemp -d "$SUIT_TMP/mix.XXXXXX")"
  SUIT_CLEANUP+=("$ctx")

  suit_mix_dockerfile "${caps[@]}" >"$ctx/Dockerfile"

  suit_build mix "$mixed" "$ctx" --label "suit.base=$base_id" || rc=$?
  if ((rc == 0)); then
    suit_build runner "$SUIT_IMAGE_PREFIX-$agent-$key" "$SUIT_LIB/runners/$agent" \
      --label "suit.base=$base_id" --build-arg "BASE=$mixed" || rc=$?
  fi
  return "$rc"
}

# suit remove [-a agent] <capability>...   delete a mix you built
suit_remove() {
  local agent="$SUIT_RUNNER" key img mixed
  local -a caps=()

  while (($#)); do
    case "$1" in
      -a | --agent)
        (($# >= 2)) || {
          echo "suit remove: $1 needs a name" >&2
          return 2
        }
        agent="$2"
        shift
        ;;
      -*)
        echo "suit remove: unknown option '$1'" >&2
        return 2
        ;;
      *) caps+=("$1") ;;
    esac
    shift
  done
  ((${#caps[@]})) || {
    echo "usage: suit remove [-a agent] <capability>..." >&2
    return 2
  }
  [[ -f "$SUIT_LIB/runners/$agent/Dockerfile" ]] || {
    echo "suit remove: unknown agent '$agent'" >&2
    return 1
  }

  suit_engine_env
  key="$(suit_mix_key "${caps[@]}")"
  img="$SUIT_IMAGE_PREFIX-$agent-$key"
  mixed="$SUIT_IMAGE_PREFIX-mix-$key"

  engine image exists "$img" 2>/dev/null || {
    echo "suit remove: no image $img. See: suit list" >&2
    return 1
  }
  engine rmi "$img" >/dev/null || return 1
  echo "removed $img"
  # The shared layer goes too, unless another agent's image is still built on it.
  if engine rmi "$mixed" >/dev/null 2>&1; then echo "removed $mixed"; fi
}

# suit_base_id   prints the current ID of the base image
suit_base_id() {
  engine image inspect --format '{{.Id}}' "$SUIT_IMAGE_PREFIX-base" 2>/dev/null
}

# suit_image_stale_reason IMAGE   prints why IMAGE should be rebuilt, or nothing if it is current:
#   base changed            built on an older base image
#   <agent> changed         the runner's Dockerfile (or a file it COPYs) changed
#   capabilities changed    a capability's Dockerfile changed (or one is gone)
#   build files changed     for the base and the proxy themselves (Dockerfile or a COPY'd file)
# Images built before these labels existed count as stale once.
suit_image_stale_reason() {
  local img="$1" rest agent key want hbase hrun hmix hown cur
  local -a caps=()
  rest="${img#"$SUIT_IMAGE_PREFIX"-}"
  # One inspect for all labels. '|' separates them: read would merge empty fields split on spaces.
  IFS='|' read -r hbase hrun hmix hown < <(engine image inspect --format \
    '{{index .Labels "suit.base"}}|{{index .Labels "suit.inputs.runner"}}|{{index .Labels "suit.inputs.mix"}}|{{index .Labels "suit.inputs.'"${rest%%-*}"'"}}' \
    "$img" 2>/dev/null) || return 0

  case "$rest" in
    base | proxy)
      [[ $hown == "$(suit_inputs_hash "$SUIT_LIB/$rest")" ]] || echo "build files changed"
      [[ $rest == base ]] && return 0
      ;;
  esac
  want="$(suit_base_id)" || return 0
  if [[ $hbase != "$want" ]]; then
    echo "base changed"
    return 0
  fi
  [[ $rest == proxy ]] && return 0

  agent="${rest%%-*}"
  if [[ -f $SUIT_LIB/runners/$agent/Dockerfile && $hrun != "$(suit_inputs_hash "$SUIT_LIB/runners/$agent")" ]]; then
    echo "$agent changed"
    return 0
  fi
  if [[ $rest == *-* ]]; then
    key="${rest#*-}"
    IFS=- read -r -a caps <<<"$key"
    cur="$(suit_mix_dockerfile "${caps[@]}" 2>/dev/null | sha256sum | cut -d' ' -f1)"
    if ! suit_mix_dockerfile "${caps[@]}" >/dev/null 2>&1 || [[ $hmix != "$cur" ]]; then
      echo "capabilities changed"
    fi
  fi
  return 0
}

# suit_image_stale IMAGE   succeeds if IMAGE should be rebuilt (see suit_image_stale_reason)
suit_image_stale() {
  [[ -n "$(suit_image_stale_reason "$1")" ]]
}

# suit_mix_images   prints the names of the mix images you built (suit-<agent>-<caps>)
suit_mix_images() {
  local repo rest
  while read -r repo; do
    rest="${repo#"$SUIT_IMAGE_PREFIX"-}"
    [[ $rest != "$repo" && $rest != base && $rest != mix-* && $rest == *-* ]] || continue
    printf '%s\n' "$repo"
  done < <(engine images --format '{{.Repository}}' 2>/dev/null)
  return 0
}

# suit_rebuild_mixes   rebuild every stale mix (with --fresh: every mix)
suit_rebuild_mixes() {
  local repo rest agent key
  local -a caps=()
  while read -r repo <&3; do
    if ((! ${SUIT_FRESH:-0})); then suit_image_stale "$repo" || continue; fi
    rest="${repo#"$SUIT_IMAGE_PREFIX"-}"
    agent="${rest%%-*}"
    key="${rest#*-}"
    IFS=- read -r -a caps <<<"$key"
    echo "rebuilding: $agent + ${caps[*]}"
    suit_mix -a "$agent" "${caps[@]}"
  done 3< <(suit_mix_images)
}
