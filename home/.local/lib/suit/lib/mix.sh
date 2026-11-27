# mix.sh: build an image from the base, some capabilities and an agent.
#   suit mix [-a agent] <capability>...

# suit_mix_key CAP...   prints the names sorted, without duplicates, joined by "-"
suit_mix_key() {
  printf '%s\n' "$@" | sort -u | paste -sd-
}

suit_mix() {
  local agent="$SUIT_RUNNER" name key mixed ctx base_id rc=0
  local -a caps=()

  while (( $# )); do
    case "$1" in
      -a|--agent)
        (( $# >= 2 )) || { echo "suit mix: $1 needs a name" >&2; return 2; }
        agent="$2"; shift ;;
      -*) echo "suit mix: unknown option '$1'" >&2; return 2 ;;
      *)  caps+=("$1") ;;
    esac
    shift
  done
  (( ${#caps[@]} )) || { echo "usage: suit mix [-a agent] <capability>..." >&2; return 2; }

  for name in "${caps[@]}"; do
    [[ $name =~ ^[a-z0-9_]+$ ]] || { echo "suit mix: bad capability name '$name' (use a-z, 0-9, _)" >&2; return 2; }
    suit_cap_dir "$name" >/dev/null || { echo "suit mix: unknown capability '$name' (it needs a Dockerfile and a capability.md). Try: suit list" >&2; return 1; }
  done
  [[ -f "$SUIT_LIB/runners/$agent/Dockerfile" ]] || { echo "suit mix: unknown agent '$agent'" >&2; return 1; }

  suit_engine_env
  engine image exists "$SUIT_IMAGE_PREFIX-base" 2>/dev/null || {
    echo "suit mix: base image not built. Run: suit rebuild base" >&2; return 1; }

  key="$(suit_mix_key "${caps[@]}")"
  mixed="$SUIT_IMAGE_PREFIX-mix-$key"
  base_id="$(suit_base_id)"
  ctx="$(mktemp -d "$SUIT_TMP/mix.XXXXXX")"
  SUIT_CLEANUP+=("$ctx")

  {
    echo "FROM $SUIT_IMAGE_PREFIX-base"
    for name in $(printf '%s\n' "${caps[@]}" | sort -u); do
      printf '\n# capability: %s\n' "$name"
      cat "$(suit_cap_dir "$name")/Dockerfile"
    done
  } > "$ctx/Dockerfile"

  engine build --label "suit.base=$base_id" -t "$mixed" -f "$ctx/Dockerfile" "$ctx" || rc=$?
  if (( rc == 0 )); then
    engine build --label "suit.base=$base_id" --build-arg "BASE=$mixed" \
      -t "$SUIT_IMAGE_PREFIX-$agent-$key" \
      -f "$SUIT_LIB/runners/$agent/Dockerfile" "$SUIT_LIB/runners/$agent" || rc=$?
  fi
  return "$rc"
}

# suit remove [-a agent] <capability>...   delete a mix you built
suit_remove() {
  local agent="$SUIT_RUNNER" key img mixed
  local -a caps=()

  while (( $# )); do
    case "$1" in
      -a|--agent)
        (( $# >= 2 )) || { echo "suit remove: $1 needs a name" >&2; return 2; }
        agent="$2"; shift ;;
      -*) echo "suit remove: unknown option '$1'" >&2; return 2 ;;
      *)  caps+=("$1") ;;
    esac
    shift
  done
  (( ${#caps[@]} )) || { echo "usage: suit remove [-a agent] <capability>..." >&2; return 2; }
  [[ -f "$SUIT_LIB/runners/$agent/Dockerfile" ]] || { echo "suit remove: unknown agent '$agent'" >&2; return 1; }

  suit_engine_env
  key="$(suit_mix_key "${caps[@]}")"
  img="$SUIT_IMAGE_PREFIX-$agent-$key"
  mixed="$SUIT_IMAGE_PREFIX-mix-$key"

  engine image exists "$img" 2>/dev/null || { echo "suit remove: no image $img. See: suit list" >&2; return 1; }
  engine rmi "$img" >/dev/null || return 1
  echo "removed $img"
  # The shared layer goes too, unless another agent's image is still built on it.
  if engine rmi "$mixed" >/dev/null 2>&1; then echo "removed $mixed"; fi
}

# suit_base_id   prints the current ID of the base image
suit_base_id() {
  engine image inspect --format '{{.Id}}' "$SUIT_IMAGE_PREFIX-base" 2>/dev/null
}

# suit_image_stale IMAGE   succeeds if IMAGE was built on a different base than the current one.
# Images built before this feature have no label, so they count as stale once.
suit_image_stale() {
  local have want
  want="$(suit_base_id)" || return 1
  have="$(engine image inspect --format '{{index .Labels "suit.base"}}' "$1" 2>/dev/null)" || return 1
  [[ $have != "$want" ]]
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

# suit_rebuild_mixes   rebuild every mix whose base has changed
suit_rebuild_mixes() {
  local repo rest agent key
  local -a caps=()
  while read -r repo <&3; do
    suit_image_stale "$repo" || continue
    rest="${repo#"$SUIT_IMAGE_PREFIX"-}"
    agent="${rest%%-*}"
    key="${rest#*-}"
    IFS=- read -r -a caps <<< "$key"
    echo "rebuilding: $agent + ${caps[*]}"
    suit_mix -a "$agent" "${caps[@]}"
  done 3< <(suit_mix_images)
}
