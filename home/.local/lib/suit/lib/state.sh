# state.sh: agent state folders (logins, settings, sessions, caches) in sessions and plan runs.
#
# Interactive sessions mount them as they are, writable. Plan runs mount them as podman
# overlays (-v SRC:DST:O,...): the agent sees the real folder, but whatever it writes goes to a
# throwaway layer in the run folder, so a plan never changes your agent's files while you use
# that agent yourself. The one exception: a login the plan refreshed is copied back, if yours
# has not changed meanwhile (suit_state_save_logins).
#
# Runners call suit_state_mount instead of `-v` for their state folders, and list their login
# files in RUNNER_CREDENTIALS (relative to $SUIT_AGENTS/<runner>). With another engine than
# podman, this file is the one place to change.

# suit_state_begin RUN   called by suit_run before runner_prepare: where the layers go, and
# a fingerprint of each login file as it is now (to know later if you changed it meanwhile)
suit_state_begin() {
  local rel abs
  SUIT_STATE_RUN="$1/state"
  SUIT_STATE_LAYERS=()        # "SRC|UPPER" for each overlay of this run
  declare -gA SUIT_STATE_HASH # login file -> its sha256 at the start ("none" if missing)
  SUIT_STATE_HASH=()
  [[ -n ${SUIT_PLAN_ID:-} ]] || return 0
  for rel in "${RUNNER_CREDENTIALS[@]}"; do
    abs="$SUIT_AGENTS/$RUNNER_NAME/$rel"
    SUIT_STATE_HASH[$abs]="$(suit_state_hash "$abs")"
  done
}

# suit_state_hash FILE   prints the sha256 of FILE, or "none" if it does not exist
suit_state_hash() {
  if [[ -f $1 ]]; then sha256sum -- "$1" | cut -d' ' -f1; else echo none; fi
}

# suit_state_mount SRC DST   adds the mount of one state folder to RUNNER_MOUNTS: as it is in
# a session, as an overlay with its own upper (written) and work folders in a plan run
suit_state_mount() {
  local src="$1" dst="$2" layer
  if [[ -z ${SUIT_PLAN_ID:-} ]]; then
    RUNNER_MOUNTS+=(-v "$src:$dst")
    return 0
  fi
  layer="$SUIT_STATE_RUN/$((${#SUIT_STATE_LAYERS[@]} + 1))"
  mkdir -p "$layer/upper" "$layer/work"
  SUIT_STATE_LAYERS+=("$src|$layer/upper")
  RUNNER_MOUNTS+=(-v "$src:$dst:O,upperdir=$layer/upper,workdir=$layer/work")
}

# suit_state_save_logins   after a plan run: for each login file the plan rewrote, copy it back
# if yours is unchanged since the plan started; otherwise keep yours. Messages go to stderr,
# which a plan run writes to its log.
suit_state_save_logins() {
  local abs entry src upper rel new tmp
  [[ -n ${SUIT_PLAN_ID:-} ]] || return 0
  for abs in "${!SUIT_STATE_HASH[@]}"; do
    new=""
    for entry in "${SUIT_STATE_LAYERS[@]}"; do # which layer holds this file?
      src="${entry%%|*}" upper="${entry#*|}"
      if [[ $abs == "$src"/* ]]; then
        rel="${abs#"$src"/}"
        new="$upper/$rel"
      fi
    done
    [[ -n $new ]] || continue
    if [[ -c $new ]]; then # overlay marks a deleted file with a character device
      echo "suit: the plan removed its login ${abs##*/}; yours is left as it was" >&2
      continue
    fi
    [[ -f $new && ! -L $new ]] || continue # not rewritten by the plan
    if [[ "$(suit_state_hash "$abs")" != "${SUIT_STATE_HASH[$abs]}" ]]; then
      echo "suit: your login ${abs##*/} changed during the plan too; kept yours" >&2
      continue
    fi
    tmp="$abs.suit-new"
    cp -- "$new" "$tmp"
    chmod 600 "$tmp"
    mv -- "$tmp" "$abs" # a rename: the file is never half written
    echo "suit: the plan refreshed the login ${abs##*/}; saved it" >&2
  done
  return 0
}
