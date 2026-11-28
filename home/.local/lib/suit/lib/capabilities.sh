# capabilities.sh: find and describe capabilities.

# suit_cap_dir NAME   prints the folder of a capability (it needs Dockerfile and capability.md).
# Your config wins over the shipped set.
suit_cap_dir() {
  local d
  for d in "${SUIT_CAP_DIRS[@]}"; do
    [[ -f "$d/$1/Dockerfile" && -f "$d/$1/capability.md" ]] && {
      printf '%s\n' "$d/$1"
      return 0
    }
  done
  return 1
}

# suit_cap_names   prints every capability name once, sorted.
suit_cap_names() {
  local d f
  local -a names=()
  for d in "${SUIT_CAP_DIRS[@]}"; do
    for f in "$d"/*/Dockerfile; do
      [[ -f $f && -f "$(dirname "$f")/capability.md" ]] || continue
      names+=("$(basename "$(dirname "$f")")")
    done
  done
  ((${#names[@]})) || return 0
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
  (($# == 0)) || {
    echo "suit list: takes no arguments" >&2
    return 2
  }
  suit_list_agents
  echo
  local name dir src desc
  local -a names=()
  mapfile -t names < <(suit_cap_names)
  if ((${#names[@]} == 0)); then
    echo "No capabilities found."
    suit_list_roles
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
  suit_list_roles
  suit_list_images
}

# suit_list_images   prints the images suit has built (not the base, the proxy or the shared mix layers)
suit_list_images() {
  command -v "$SUIT_ENGINE" >/dev/null 2>&1 || return 0
  suit_engine_env
  local repo size rest agent key label stale why shown=0 shared="" anystale=0
  while read -r repo size; do
    rest="${repo#"$SUIT_IMAGE_PREFIX"-}"
    [[ $rest != "$repo" && $rest != mix-* ]] || continue
    if [[ $rest == base || $rest == proxy ]]; then # not listed, but say if they are stale
      why="$(suit_image_stale_reason "$repo")"
      if [[ -n $why ]]; then shared+="${shared:+, }$rest ($why)"; fi
      continue
    fi
    agent="${rest%%-*}"
    if [[ $rest == *-* ]]; then
      key="${rest#*-}"
      label="$agent + ${key//-/ }"
    else
      label="$agent (no capabilities)"
    fi
    ((shown)) || {
      echo
      echo "Built images (agent + capabilities)"
      shown=1
    }

    stale=""
    why="$(suit_image_stale_reason "$repo")"
    if [[ -n $why ]]; then
      stale="  (stale: $why)"
      anystale=1
    fi
    printf '  %-34s %s%s\n' "$label" "$size" "$stale"
  done < <(engine images --format '{{.Repository}} {{.Size}}' 2>/dev/null | sort)
  if [[ -n $shared ]]; then
    echo
    echo "Stale shared images: $shared"
  fi
  if ((anystale)) || [[ -n $shared ]]; then
    echo "Rebuild stale images with: suit rebuild"
  fi
  return 0
}

# suit_list_agents   prints the agents (runners), whether their image is built, and the default
suit_list_agents() {
  local r desc mark built
  suit_engine_env
  echo "Agents"
  for r in $(suit_runners); do
    desc="$(head -n 1 "$SUIT_LIB/runners/$r/description" 2>/dev/null || true)"
    mark=""
    [[ $r == "$SUIT_RUNNER" ]] && mark=" (default)"
    if engine image exists "$SUIT_IMAGE_PREFIX-$r" 2>/dev/null; then built="built"; else built="not built"; fi
    printf '  %s%-10s%s %-10s %s%s\n' "$C_C" "$r" "$C_R" "$built" "$desc" "$mark"
  done
}
