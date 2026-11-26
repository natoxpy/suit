# mix.sh: build an image from the base, some capabilities and an agent.
#   suit mix [-a agent] <capability>...

# suit_mix_key CAP...   prints the names sorted, without duplicates, joined by "-"
suit_mix_key() {
  printf '%s\n' "$@" | sort -u | paste -sd-
}

suit_mix() {
  local agent="$SUIT_RUNNER" name key mixed ctx rc=0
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
    suit_cap_dir "$name" >/dev/null || { echo "suit mix: unknown capability '$name'. Try: suit list" >&2; return 1; }
  done
  [[ -f "$SUIT_LIB/runners/$agent/Dockerfile" ]] || { echo "suit mix: unknown agent '$agent'" >&2; return 1; }

  suit_engine_env
  engine image exists "$SUIT_IMAGE_PREFIX-base" 2>/dev/null || {
    echo "suit mix: base image not built. Run: suit rebuild base" >&2; return 1; }

  key="$(suit_mix_key "${caps[@]}")"
  mixed="$SUIT_IMAGE_PREFIX-mix-$key"
  ctx="$(mktemp -d "$SUIT_TMP/mix.XXXXXX")"

  {
    echo "FROM $SUIT_IMAGE_PREFIX-base"
    for name in $(printf '%s\n' "${caps[@]}" | sort -u); do
      printf '\n# capability: %s\n' "$name"
      cat "$(suit_cap_dir "$name")/Dockerfile"
    done
  } > "$ctx/Dockerfile"

  engine build -t "$mixed" -f "$ctx/Dockerfile" "$ctx" || rc=$?
  if (( rc == 0 )); then
    engine build --build-arg "BASE=$mixed" \
      -t "$SUIT_IMAGE_PREFIX-$agent-$key" \
      -f "$SUIT_LIB/runners/$agent/Dockerfile" "$SUIT_LIB/runners/$agent" || rc=$?
  fi

  rm -rf "$ctx"
  return "$rc"
}
