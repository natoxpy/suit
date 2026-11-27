# dispatch.sh: run queued and approved plans by themselves.
#   suit dispatch [dir...]   watch every project suit knows, or only these
# Each plan runs as its own `suit plan run`, so it gets its own cleanup and log.
# Settings (suit.env): SUIT_DISPATCH_MAX       plans at once (default 1)
#                      SUIT_DISPATCH_DAILY     plan starts per day (default 100)
#                      SUIT_DISPATCH_INTERVAL  seconds between looks (default 10)
# Stopping (Ctrl-C, or SIGTERM from `systemctl --user stop`) drains: no new plans start, the
# running ones finish, then the dispatcher exits. A second Ctrl-C exits at once and leaves the
# running plans to finish on their own.

SUIT_DISPATCH_BUSY=75   # exit code when another dispatcher holds the lock (the unit does not restart on it)

suit_dispatch_log() { echo "$(date '+%F %T') $*"; }

# suit_dispatch_signal   the trap for TERM and INT. Runs inside suit_dispatch, so it can change
# its local 'draining' (bash lets a trap see the locals of the function it interrupted).
suit_dispatch_signal() {
  draining=$(( draining + 1 ))
  if (( draining == 1 )); then
    suit_dispatch_log "stopping: no new plans start; waiting for ${#pid_of[@]} running (Ctrl-C again: exit now and leave them running)"
  else
    suit_dispatch_log "exiting now; running plans finish on their own"
    exit 0
  fi
}

# suit_dispatch_roots [dir...]   prints the project folders to watch, one per line:
# the given ones, or every project with a projects/<key>/root file.
suit_dispatch_roots() {
  local d real rf
  if (( $# )); then
    for d in "$@"; do
      real="$(realpath -e -- "$d" 2>/dev/null)" && [[ -d $real ]] ||
        { echo "suit dispatch: '$d' is not a directory" >&2; return 1; }
      suit_project_remember "$real"
      printf '%s\n' "$real"
    done
    return 0
  fi
  for rf in "$SUIT_PROJECTS"/*/root; do
    [[ -f $rf ]] || continue
    printf '%s\n' "$(< "$rf")"
  done
  return 0
}

suit_dispatch() {
  local max="${SUIT_DISPATCH_MAX:-1}" daily="${SUIT_DISPATCH_DAILY:-100}" every="${SUIT_DISPATCH_INTERVAL:-10}"
  local root key plans f id job why started lockfd sleeper capped=0 draining=0
  local -a roots=()
  local -A pid_of=() rw_of=()      # running job "<key>/<id>" -> its pid / 1 if it writes
  local -A writing=()              # project key -> 1 while one of its writable plans runs

  [[ $max =~ ^[1-9][0-9]*$ && $daily =~ ^[0-9]+$ && $every =~ ^[1-9][0-9]*$ ]] ||
    { echo "suit dispatch: SUIT_DISPATCH_MAX/DAILY/INTERVAL must be whole numbers" >&2; return 2; }
  mapfile -t roots < <(suit_dispatch_roots "$@") || return 1
  (( $# == 0 || ${#roots[@]} )) || return 1
  suit_make_dirs
  mkdir -p "$SUIT_GUARD/dispatch"

  # Only one dispatcher: a second one would start the same plans twice. Held until we exit.
  exec {lockfd}>"$SUIT_GUARD/dispatch/lock"
  flock -n "$lockfd" || { echo "suit dispatch: a dispatcher is already running" >&2; return "$SUIT_DISPATCH_BUSY"; }

  # Who is running, for `suit dispatch status`. systemd sets INVOCATION_ID for its services.
  printf 'pid=%s\nstarted=%s\nmode=%s\n' "$$" "$(date +%s)" "$([[ -n ${INVOCATION_ID:-} ]] && echo systemd || echo terminal)" \
    > "$SUIT_GUARD/dispatch/pid"
  SUIT_CLEANUP+=("$SUIT_GUARD/dispatch/pid")
  trap suit_dispatch_signal TERM INT

  suit_dispatch_log "dispatcher up: $max at a time, $daily starts per day, a look every ${every}s"
  for root in "${roots[@]}"; do               # runs that died while no dispatcher was up
    [[ -d $root ]] && suit_plan_reconcile "$SUIT_PROJECTS/$(suit_project_key "$root")/plans"
  done

  while true; do
    # 1. Forget the jobs that have ended.
    for job in "${!pid_of[@]}"; do
      kill -0 "${pid_of[$job]}" 2>/dev/null && continue
      wait "${pid_of[$job]}" 2>/dev/null || true          # collect its exit status
      if (( rw_of[$job] )); then unset "writing[${job%%/*}]"; fi
      unset "pid_of[$job]" "rw_of[$job]"
    done

    # 2. Stopping: start nothing; leave once the running plans are done.
    if (( draining )); then
      if (( ${#pid_of[@]} == 0 )); then
        suit_dispatch_log "all running plans finished; dispatcher stopped"
        return 0
      fi
      sleep 2 & sleeper=$!
      wait "$sleeper" || true
      continue
    fi

    # 3. Runs that died since the last look (older than a minute: a fresh run has no container yet).
    (( $# )) || mapfile -t roots < <(suit_dispatch_roots)
    for root in "${roots[@]}"; do
      if [[ -d $root ]]; then suit_plan_reconcile "$SUIT_PROJECTS/$(suit_project_key "$root")/plans" 60; fi
    done

    # 4. Start what may start, up to the limits. Without dirs, new projects show up by themselves.
    started="$SUIT_GUARD/dispatch/starts-$(date +%F)"      # one line per plan started today
    touch "$started"
    for root in "${roots[@]}"; do
      (( ${#pid_of[@]} < max )) || break
      [[ -d $root ]] || continue
      key="$(suit_project_key "$root")"
      plans="$SUIT_PROJECTS/$key/plans"
      for f in "$plans"/*.md; do
        suit_plan_file_ok "$f" || continue
        id="${f##*/}"; id="${id%.md}"
        job="$key/$id"
        [[ -z ${pid_of[$job]:-} ]] || continue

        why="$(suit_plan_wait_reason "$plans" "$f")"
        if [[ $why == *"reset to draft"* ]]; then suit_dispatch_log "$id: $why"; fi
        [[ -z $why ]] || continue
        suit_plan_read "$f"
        if [[ ${PLAN_mode:-ro} == rw && -n ${writing[$key]:-} ]]; then continue; fi

        (( ${#pid_of[@]} < max )) || break 2
        if (( $(wc -l < "$started") >= daily )); then
          if (( ! capped )); then suit_dispatch_log "daily limit of $daily starts reached; waiting for tomorrow"; fi
          capped=1
          break 2
        fi
        capped=0
        echo "$job" >> "$started"

        # {lockfd}>&- : the plan does not inherit the dispatcher lock, so a new dispatcher can
        # start (and see this run as alive) even if this one is stopped while plans still run.
        "$SUIT_SELF" plan -C "$root" run "$id" </dev/null {lockfd}>&- &
        pid_of[$job]=$!
        rw_of[$job]=0
        if [[ ${PLAN_mode:-ro} == rw ]]; then rw_of[$job]=1; writing[$key]=1; fi
      done
    done
    # Sleep in the background and wait for it: a signal interrupts 'wait' at once, while a
    # plain 'sleep' would hold the trap back until it ends.
    sleep "$every" & sleeper=$!
    wait "$sleeper" || true
    kill "$sleeper" 2>/dev/null || true
  done
}
