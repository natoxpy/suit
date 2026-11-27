# util.sh: small helpers.

# Temp folders to delete when suit exits. Add one with: SUIT_CLEANUP+=("$dir")
SUIT_CLEANUP=()

# suit_cleanup   deletes everything in SUIT_CLEANUP. bin/suit runs it on EXIT (see its trap).
suit_cleanup() {
  (( ${#SUIT_CLEANUP[@]} )) || return 0
  rm -rf -- "${SUIT_CLEANUP[@]}"
}

# suit_project_key DIR   ->  <folder-name>-<6 hex of the path hash>  (same scheme as the old plans folders)
suit_project_key() {
  local p
  p="$(realpath -e -- "$1")"
  printf '%s-%s' "$(basename "$p")" "$(printf '%s' "$p" | sha1sum | cut -c1-6)"
}
