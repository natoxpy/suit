# capabilities.sh: find and describe capabilities.

# suit_cap_dir NAME   prints the folder of a capability. Your config wins over the shipped set.
suit_cap_dir() {
  local d
  for d in "${SUIT_CAP_DIRS[@]}"; do
    [[ -f "$d/$1/Dockerfile" ]] && { printf '%s\n' "$d/$1"; return 0; }
  done
  return 1
}

# suit_cap_names   prints every capability name once, sorted.
suit_cap_names() {
  local d f
  local -a names=()
  for d in "${SUIT_CAP_DIRS[@]}"; do
    for f in "$d"/*/Dockerfile; do
      [[ -f $f ]] || continue
      names+=("$(basename "$(dirname "$f")")")
    done
  done
  (( ${#names[@]} )) || return 0
  printf '%s\n' "${names[@]}" | sort -u
}

# suit_cap_desc NAME   prints the first line of capability.md.
suit_cap_desc() {
  local dir
  dir="$(suit_cap_dir "$1")" || return 1
  head -n 1 "$dir/capability.md" 2>/dev/null || true
}

# suit list
suit_list() {
  local name dir src desc
  local -a names=()
  mapfile -t names < <(suit_cap_names)
  if (( ${#names[@]} == 0 )); then
    echo "No capabilities found."
    suit_list_images
    return 0
  fi
  echo "Capabilities"
  for name in "${names[@]}"; do
    dir="$(suit_cap_dir "$name")"
    [[ $dir == "$SUIT_CONFIG"/* ]] && src=yours || src=shipped
    desc="$(suit_cap_desc "$name")"
    printf '  %s%-12s%s %-8s %s\n' "$C_C" "$name" "$C_R" "$src" "$desc"
  done
  suit_list_images
}

# suit_list_images   prints the images suit has built (not the base or the shared mix layers)
suit_list_images() {
  command -v "$SUIT_ENGINE" >/dev/null 2>&1 || return 0
  suit_engine_env
  local repo size rest agent key label stale shown=0
  while read -r repo size; do
    rest="${repo#"$SUIT_IMAGE_PREFIX"-}"
    [[ $rest != "$repo" && $rest != base && $rest != mix-* ]] || continue
    agent="${rest%%-*}"
    if [[ $rest == *-* ]]; then
      key="${rest#*-}"
      label="$agent + ${key//-/ }"
    else
      label="$agent"
    fi
    (( shown )) || { echo; echo "Images"; shown=1; }

    stale=""
    suit_image_stale "$repo" && stale="  (stale: run suit rebuild)"
    printf '  %-34s %s%s\n' "$label" "$size" "$stale"
  done < <(engine images --format '{{.Repository}} {{.Size}}' 2>/dev/null | sort)
  return 0
}
