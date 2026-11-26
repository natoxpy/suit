# run.sh: start a container with the project mounted. Isolation flags live here once,
# and `suit doctor --deep` tests the very same flags.

# Fills the global array SUIT_HARDEN with the flags every container gets.
suit_harden_flags() {
  local uid gid; uid="$(id -u)"; gid="$(id -g)"
  SUIT_HARDEN=(
    --userns=keep-id --user "$uid:$gid"             # files written to mounts belong to you
    --cap-drop ALL --security-opt no-new-privileges
    --tmpfs "/home/node:rw,exec,nosuid,nodev,mode=1777"
    --tmpfs /tmp:rw,exec,nosuid,nodev,mode=1777
    -e HOME=/home/node
  )
}

# suit run [-r|-w] [dir] [-- command...]      (default: read-only, current directory, bash)
suit_run() {
  local mode=ro dir="" img="$SUIT_IMAGE_PREFIX-base"
  local -a cmd=(bash) tty=()

  while (( $# )); do
    case "$1" in
      -r|--ro) mode=ro ;;
      -w|--rw) mode=rw ;;
      --)      shift; (( $# )) && cmd=("$@"); break ;;
      -*)      echo "suit run: unknown flag '$1'" >&2; return 2 ;;
      *)
        if [[ -z $dir ]]; then dir="$1"
        else echo "suit run: unexpected argument '$1' (capabilities arrive in a later step)" >&2; return 2; fi ;;
    esac
    shift
  done

  dir="$(realpath -e -- "${dir:-.}" 2>/dev/null)" || {
    echo "suit run: '${dir:-.}' is not a directory (capabilities arrive in a later step)" >&2; return 1; }
  if [[ $dir == / || $dir == "$HOME" ]]; then
    echo "suit run: refusing to mount '$dir' (too broad). Use a project folder." >&2; return 1
  fi

  command -v "$SUIT_ENGINE" >/dev/null 2>&1 || { echo "suit run: engine '$SUIT_ENGINE' not found" >&2; return 1; }
  suit_engine_env
  engine image exists "$img" 2>/dev/null || { echo "suit run: image $img not built. Run: suit rebuild base" >&2; return 1; }

  [[ -t 0 && -t 1 ]] && tty=(-it)
  suit_harden_flags
  engine run "${tty[@]}" --rm "${SUIT_HARDEN[@]}" \
    -v "$dir:/workspace:$mode" -w /workspace \
    "$img" "${cmd[@]}"
}
