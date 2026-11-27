# util.sh: small helpers.

# Things to remove when suit exits. Add with: SUIT_CLEANUP+=("$dir")
SUIT_CLEANUP=()            # temp folders
SUIT_CLEANUP_CONTAINERS=() # helper containers (the network proxy)

# suit_cleanup   removes everything listed above. bin/suit runs it on EXIT (see its trap).
# Containers go first: they may still use files in the temp folders.
suit_cleanup() {
  if ((${#SUIT_CLEANUP_CONTAINERS[@]})); then
    engine rm -f -t 0 "${SUIT_CLEANUP_CONTAINERS[@]}" >/dev/null 2>&1 || true
  fi
  if ((${#SUIT_CLEANUP[@]})); then
    # Overlay work folders (plan runs) can be owned by podman's internal user ids, which only
    # 'podman unshare' may delete.
    rm -rf -- "${SUIT_CLEANUP[@]}" 2>/dev/null ||
      engine unshare rm -rf -- "${SUIT_CLEANUP[@]}" 2>/dev/null || true
  fi
}

# suit_project_key DIR   ->  <folder-name>-<6 hex of the path hash>  (same scheme as the old plans folders)
suit_project_key() {
  local p
  p="$(realpath -e -- "$1")"
  printf '%s-%s' "$(basename "$p")" "$(printf '%s' "$p" | sha1sum | cut -c1-6)"
}
