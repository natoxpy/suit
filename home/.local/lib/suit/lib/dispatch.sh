# dispatch.sh: run queued and approved plans by themselves.
#   suit dispatch [dir...]     watch every project suit knows, or only these (in this terminal)
#   suit dispatch status       is it running, what is it doing, what waits for you
#   suit dispatch stop [--now] drain and exit (--now: also stop the running plans)
#   suit dispatch start        start the systemd user service
#   suit dispatch pause|resume keep running, but start nothing new / start again
#   suit dispatch release <key> [--requeue]   end a hold on an agent now (hold.sh)
# Each plan runs as its own `suit plan run`, so it gets its own cleanup and log.
# Settings (suit.env): SUIT_DISPATCH_MAX       plans at once, all projects together
#                      SUIT_DISPATCH_DAILY     plan starts per day, all projects together
#                      SUIT_DISPATCH_INTERVAL  seconds between looks
# (defaults in paths.sh)
# The dispatcher rereads them from suit.env on every look: edit the file, no restart needed.
# Stopping (Ctrl-C, or SIGTERM from `systemctl --user stop`) drains: no new plans start, the
# running ones finish, then the dispatcher exits. A second Ctrl-C exits at once and leaves the
# running plans to finish on their own.

SUIT_DISPATCH_BUSY=75 # exit code when another dispatcher holds the lock (the unit does not restart on it)

suit_dispatch_log() { echo "$(date '+%F %T') $*"; }

# suit_dispatch_info STATE   writes guard/dispatch/pid: who runs and in what state (running,
# draining), for `suit dispatch status` and `stop`. Called by the dispatcher itself.
suit_dispatch_info() {
  printf 'pid=%s\nstarted=%s\nmode=%s\nstate=%s\n' "$$" "$SUIT_DISPATCH_STARTED" \
    "$([[ -n ${INVOCATION_ID:-} ]] && echo systemd || echo terminal)" "$1" >"$SUIT_GUARD/dispatch/pid"
}

# suit_dispatch_running   succeeds if a dispatcher holds the lock. flock -n FILE true takes the
# lock for a moment and succeeds if it was free, so its failure means one is running.
suit_dispatch_running() {
  [[ -f $SUIT_GUARD/dispatch/lock ]] && ! flock -n "$SUIT_GUARD/dispatch/lock" true
}

# suit_dispatch_read_info   reads guard/dispatch/pid into the associative array 'info' of the caller
suit_dispatch_read_info() {
  local k v
  info=()
  [[ -f $SUIT_GUARD/dispatch/pid ]] || return 0
  while IFS='=' read -r k v; do info[$k]="$v"; done <"$SUIT_GUARD/dispatch/pid"
}

# suit_dispatch_ago SECONDS   prints a duration the short way: 45s, 12m, 2h 13m, 3d 4h
suit_dispatch_ago() {
  local s="$1"
  if ((s < 60)); then
    echo "${s}s"
  elif ((s < 3600)); then
    echo "$((s / 60))m"
  elif ((s < 86400)); then
    echo "$((s / 3600))h $((s % 3600 / 60))m"
  else
    echo "$((s / 86400))d $((s % 86400 / 3600))h"
  fi
}

# suit_dispatch_valid MAX DAILY EVERY   succeeds if the three limits are usable whole numbers
suit_dispatch_valid() {
  [[ $1 =~ ^[1-9][0-9]*$ && $2 =~ ^[0-9]+$ && $3 =~ ^[1-9][0-9]*$ ]]
}

# suit_dispatch_limits   prints "MAX DAILY EVERY" as suit.env says now. It reads the file in a
# subshell ( ... ), so sourcing it again cannot change anything else in the dispatcher.
# A setting removed from suit.env keeps its last value until the dispatcher restarts.
suit_dispatch_limits() {
  (
    if [[ -f $SUIT_CONFIG/suit.env ]]; then source "$SUIT_CONFIG/suit.env" >/dev/null 2>&1 || true; fi
    echo "$SUIT_DISPATCH_MAX $SUIT_DISPATCH_DAILY $SUIT_DISPATCH_INTERVAL" # defaulted in paths.sh
  )
}

# suit_dispatch_writers   prints SUIT_PLAN_WRITERS as suit.env says now (1 if it is not usable)
suit_dispatch_writers() {
  (
    if [[ -f $SUIT_CONFIG/suit.env ]]; then source "$SUIT_CONFIG/suit.env" >/dev/null 2>&1 || true; fi
    suit_plan_writers
  )
}

# suit dispatch ...
suit_dispatch() {
  case "${1:-}" in
    status)
      shift
      suit_dispatch_status "$@"
      ;;
    stop)
      shift
      suit_dispatch_stop "$@"
      ;;
    start)
      shift
      suit_dispatch_start "$@"
      ;;
    pause)
      shift
      suit_dispatch_pause "$@"
      ;;
    resume)
      shift
      suit_dispatch_resume "$@"
      ;;
    release)
      shift
      suit_hold_release "$@"
      ;;
    *) suit_dispatch_loop "$@" ;; # a folder named like a command: give it as ./status
  esac
}

# suit_dispatch_signal   the trap for TERM and INT. Runs inside suit_dispatch, so it can change
# its local 'draining' (bash lets a trap see the locals of the function it interrupted).
suit_dispatch_signal() {
  draining=$((draining + 1))
  if ((draining == 1)); then
    suit_dispatch_info draining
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
  if (($#)); then
    for d in "$@"; do
      real="$(realpath -e -- "$d" 2>/dev/null)" && [[ -d $real ]] ||
        {
          echo "suit dispatch: '$d' is not a directory" >&2
          return 1
        }
      suit_project_remember "$real"
      printf '%s\n' "$real"
    done
    return 0
  fi
  for rf in "$SUIT_PROJECTS"/*/root; do
    [[ -f $rf ]] || continue
    printf '%s\n' "$(<"$rf")"
  done
  return 0
}

# suit_dispatch_loop [dir...]   the dispatcher itself
suit_dispatch_loop() {
  local max="$SUIT_DISPATCH_MAX" daily="$SUIT_DISPATCH_DAILY" every="$SUIT_DISPATCH_INTERVAL"
  local root key plans f id job why started lockfd sleeper capped=0 draining=0 paused=0 nmax ndaily nevery badlim="" writers=1 nwriters
  local -a roots=() startable=()
  local -A pid_of=() rw_of=() # running job "<key>/<id>" -> its pid / 1 if it writes
  local -A writing=()         # project key -> how many of its writable plans run

  suit_dispatch_valid "$max" "$daily" "$every" ||
    {
      echo "suit dispatch: SUIT_DISPATCH_MAX/DAILY/INTERVAL must be whole numbers" >&2
      return 2
    }
  mapfile -t roots < <(suit_dispatch_roots "$@") || return 1
  (($# == 0 || ${#roots[@]})) || return 1
  suit_make_dirs
  mkdir -p "$SUIT_GUARD/dispatch"

  # Only one dispatcher: a second one would start the same plans twice. Held until we exit.
  exec {lockfd}>"$SUIT_GUARD/dispatch/lock"
  flock -n "$lockfd" || {
    echo "suit dispatch: a dispatcher is already running" >&2
    return "$SUIT_DISPATCH_BUSY"
  }

  # Who is running, for `suit dispatch status`. systemd sets INVOCATION_ID for its services.
  SUIT_DISPATCH_STARTED="$(date +%s)"
  suit_dispatch_info running
  SUIT_CLEANUP+=("$SUIT_GUARD/dispatch/pid")
  trap suit_dispatch_signal TERM INT

  suit_dispatch_log "dispatcher up: $max at a time, $daily starts per day, a look every ${every}s"
  for root in "${roots[@]}"; do # runs that died while no dispatcher was up
    [[ -d $root ]] && suit_plan_reconcile "$SUIT_PROJECTS/$(suit_project_key "$root")/plans"
  done

  while true; do
    # 1. Forget the jobs that have ended.
    for job in "${!pid_of[@]}"; do
      kill -0 "${pid_of[$job]}" 2>/dev/null && continue
      wait "${pid_of[$job]}" 2>/dev/null || true # collect its exit status
      if ((rw_of[$job])); then writing[${job%%/*}]=$((${writing[${job%%/*}]:-1} - 1)); fi
      unset "pid_of[$job]" "rw_of[$job]"
    done

    # 2. Stopping: start nothing; leave once the running plans are done.
    if ((draining)); then
      if ((${#pid_of[@]} == 0)); then
        suit_dispatch_log "all running plans finished; dispatcher stopped"
        return 0
      fi
      sleep 2 &
      sleeper=$!
      wait "$sleeper" || true
      continue
    fi

    # 3. Limits from suit.env as it is now, and pause/resume.
    read -r nmax ndaily nevery < <(suit_dispatch_limits)
    if [[ "$nmax $ndaily $nevery" != "$max $daily $every" ]]; then
      if suit_dispatch_valid "$nmax" "$ndaily" "$nevery"; then
        suit_dispatch_log "limits now: $nmax at a time, $ndaily starts per day, a look every ${nevery}s (were $max, $daily, ${every}s)"
        max="$nmax"
        daily="$ndaily"
        every="$nevery"
        capped=0
      elif [[ $badlim != "$nmax $ndaily $nevery" ]]; then # say it once, not every pass
        suit_dispatch_log "suit.env: SUIT_DISPATCH_MAX/DAILY/INTERVAL must be whole numbers; keeping $max, $daily, ${every}s"
        badlim="$nmax $ndaily $nevery"
      fi
    fi
    nwriters="$(suit_dispatch_writers)"
    if [[ $nwriters != "$writers" ]]; then
      if ((nwriters > 1)); then
        suit_dispatch_log "writable plans per project now: $nwriters (SUIT_PLAN_WRITERS; UNSAFE: they can overwrite each other)"
      else
        suit_dispatch_log "writable plans per project now: 1"
      fi
      writers="$nwriters"
    fi
    if [[ -e $SUIT_GUARD/dispatch/paused ]]; then
      if ((! paused)); then
        suit_dispatch_log "paused: nothing new starts (suit dispatch resume)"
        suit_dispatch_info paused
      fi
      paused=1
    elif ((paused)); then
      suit_dispatch_log "resumed"
      suit_dispatch_info running
      paused=0
    fi

    # 4. Runs that died since the last look (older than a minute: a fresh run has no container yet).
    (($#)) || mapfile -t roots < <(suit_dispatch_roots)
    for root in "${roots[@]}"; do
      if [[ -d $root ]]; then suit_plan_reconcile "$SUIT_PROJECTS/$(suit_project_key "$root")/plans" 60; fi
    done

    # 5. Start what may start, up to the limits (nothing while paused).
    started="$SUIT_GUARD/dispatch/starts-$(date +%F)" # one line per plan started today
    touch "$started"
    startable=("${roots[@]}")
    if ((paused)); then startable=(); fi
    for root in "${startable[@]}"; do
      ((${#pid_of[@]} < max)) || break
      [[ -d $root ]] || continue
      key="$(suit_project_key "$root")"
      plans="$SUIT_PROJECTS/$key/plans"
      for f in "$plans"/*.md; do
        suit_plan_file_ok "$f" || continue
        id="${f##*/}"
        id="${id%.md}"
        job="$key/$id"
        [[ -z ${pid_of[$job]:-} ]] || continue

        suit_plan_auto_try "$plans" "$f" # auto-approve, if this project has it on
        why="$(suit_plan_wait_reason "$plans" "$f")"
        if [[ $why == *"reset to draft"* ]]; then suit_dispatch_log "$id: $why"; fi
        [[ -z $why ]] || continue
        suit_plan_read "$f"
        if [[ ${PLAN_mode:-ro} == rw ]] && ((${writing[$key]:-0} >= writers)); then continue; fi

        ((${#pid_of[@]} < max)) || break 2
        if (($(wc -l <"$started") >= daily)); then
          if ((! capped)); then suit_dispatch_log "daily limit of $daily starts reached; waiting for tomorrow"; fi
          capped=1
          break 2
        fi
        capped=0
        echo "$job" >>"$started"

        # {lockfd}>&- : the plan does not inherit the dispatcher lock, so a new dispatcher can
        # start (and see this run as alive) even if this one is stopped while plans still run.
        "$SUIT_SELF" plan -C "$root" run "$id" </dev/null {lockfd}>&- &
        pid_of[$job]=$!
        rw_of[$job]=0
        if [[ ${PLAN_mode:-ro} == rw ]]; then
          rw_of[$job]=1
          writing[$key]=$((${writing[$key]:-0} + 1))
        fi
      done
    done
    # Sleep in the background and wait for it: a signal interrupts 'wait' at once, while a
    # plain 'sleep' would hold the trap back until it ends.
    sleep "$every" &
    sleeper=$!
    wait "$sleeper" || true
    kill "$sleeper" 2>/dev/null || true
  done
}

# suit_dispatch_status   one screen: the dispatcher, its limits, and every project's plans
# that are running or waiting. Changes nothing (unlike a dispatcher pass, it resets no plan).
suit_dispatch_status() {
  local root key plans f id name st line t now used=0 queued=0 failed=0 blocked=0
  local hkey hst huntil hreason hplans
  local max daily every writers
  local -A info=()
  local -a running=() approval=() building=() autos=()
  read -r max daily every < <(suit_dispatch_limits) # what a running dispatcher uses too
  writers="$(suit_dispatch_writers)"
  (($# == 0)) || {
    echo "usage: suit dispatch status" >&2
    return 2
  }
  now="$(date +%s)"

  if suit_dispatch_running; then
    suit_dispatch_read_info
    echo "dispatcher: ${info[state]:-running} (pid ${info[pid]:-?}, ${info[mode]:-?}, up $(suit_dispatch_ago $((now - ${info[started]:-$now}))))"
  else
    echo "dispatcher: not running (start it: suit dispatch start, or suit dispatch in a terminal)"
  fi
  if command -v systemctl >/dev/null 2>&1 && systemctl --user cat suit-dispatch >/dev/null 2>&1; then
    echo "service:    $(systemctl --user is-enabled suit-dispatch 2>/dev/null || true), $(systemctl --user is-active suit-dispatch 2>/dev/null || true)"
  fi
  if [[ -f $SUIT_GUARD/dispatch/starts-$(date +%F) ]]; then
    used="$(wc -l <"$SUIT_GUARD/dispatch/starts-$(date +%F)")"
  fi
  echo "limits:     $max at a time, $daily starts per day ($used used today), a look every ${every}s"
  if ((writers > 1)); then
    echo "writers:    $writers writable plans at once per project (SUIT_PLAN_WRITERS; UNSAFE: they can overwrite each other)"
  else
    echo "writers:    1 writable plan at a time per project (SUIT_PLAN_WRITERS)"
  fi
  if [[ -e $SUIT_GUARD/dispatch/paused ]]; then
    echo "paused:     for $(suit_dispatch_ago $((now - $(stat -c %Y "$SUIT_GUARD/dispatch/paused")))): nothing new starts (suit dispatch resume)"
  fi
  # Holds: agents whose plans wait (usage limit, failures in a row). See hold.sh.
  while IFS='|' read -r hkey hst huntil hreason hplans; do
    if [[ $hst == held ]]; then
      echo "held:       $hkey until $(suit_hold_time "$huntil") ($hreason): suit dispatch release $hkey"
    else
      echo "held:       $hkey: hold over; its next plan shows whether it works again ($hreason)"
    fi
    if [[ -n $hplans ]]; then
      echo "            failed because of it: $(for f in $hplans; do printf '%s ' "$(basename "$f" .md)"; done)(--requeue sets them back)"
    fi
  done < <(suit_hold_list)
  # Usage windows each agent reported in its last plan run (claude's 5-hour and 7-day).
  line="usage:     "
  while IFS= read -r t; do
    echo "$line $t"
    line="           "
  done < <(suit_hold_usage_lines)
  t="$(suit_hold_spend_summary)"
  if [[ -n $t ]]; then echo "spend:      today (as the agents report it): $t"; fi

  while read -r root; do
    [[ -d $root ]] || continue
    key="$(suit_project_key "$root")"
    plans="$SUIT_PROJECTS/$key/plans"
    name="${root##*/}"
    t="$(suit_plan_auto_state "$plans")"
    if [[ $t != off ]]; then autos+=("$name (${t#on })"); fi
    for f in "$plans"/*.md; do
      suit_plan_file_ok "$f" || continue
      suit_plan_read "$f"
      id="${f##*/}"
      id="${id%.md}"
      # shellcheck disable=SC2154  # PLAN_* are set by suit_plan_read (plan.sh)
      case "$PLAN_status" in
        in-progress)
          # Started when its log last said "starting"; the plan file changes while it runs.
          line="$(grep ': starting' "$SUIT_PROJECTS/$key/logs/$id.log" 2>/dev/null | tail -n 1 || true)"
          t="$(date -d "${line:0:19}" +%s 2>/dev/null || echo "$now")"
          st="$(suit_dispatch_ago $((now - t)))"
          suit_plan_alive "$id" || st="$st, NO CONTAINER (will be set to failed)"
          suit_plan_effective || true # its role (as:) may pick the agent
          running+=("$(printf '%-16s %-34s %-9s %s' "$name" "$id" "$PLAN_EFF_agent" "$st")")
          ;;
        queued | approved)
          # Building its image first (suit_plan_build): it is not in-progress yet.
          t="$(suit_plan_building "$SUIT_PROJECTS/$key/logs" "$id")"
          if [[ -n $t ]]; then
            # The build may end right now and take its marker along: then count from now.
            line="$(stat -c %Y "$SUIT_PROJECTS/$key/logs/$id.building" 2>/dev/null || echo "$now")"
            building+=("$(printf '%-16s %-34s %s (%s)' "$name" "$id" "$t" "$(suit_dispatch_ago $((now - line)))")")
          elif [[ $PLAN_status == approved ]]; then
            if suit_plan_approved "$plans" "$f"; then
              queued=$((queued + 1))
            else
              approval+=("$(printf '%-16s %-34s changed after approval: suit plan -C %s review %s' "$name" "$id" "$root" "$id")")
            fi
          elif suit_plan_needs_approval; then
            approval+=("$(printf '%-16s %-34s suit plan -C %s review %s' "$name" "$id" "$root" "$id")")
          else
            queued=$((queued + 1))
          fi
          ;;
        failed) failed=$((failed + 1)) ;;
        blocked) blocked=$((blocked + 1)) ;;
      esac
    done
  done < <(suit_dispatch_roots)

  for line in "${autos[@]}"; do
    echo "auto-approve: $line: its writable plans are approved for you (suit plan -C <dir> auto-approve off)"
  done
  echo "running:    ${#running[@]}"
  for line in "${running[@]}"; do echo "  $line"; done
  if ((${#building[@]})); then
    echo "building:   ${#building[@]} plan(s) building their image first"
    for line in "${building[@]}"; do echo "  $line"; done
  fi
  echo "waiting:    $queued plan(s) queued or approved (they start when their turn and dependencies come)"
  echo "approval:   ${#approval[@]} plan(s) need you"
  for line in "${approval[@]}"; do echo "  $line"; done
  if ((failed + blocked)); then
    echo "attention:  $failed failed, $blocked blocked (see: suit plan -C <project> ls failed)"
  fi
  return 0
}

# suit_dispatch_stop [--now]   asks the dispatcher to drain and exit. --now also stops the
# plans that are running (they become failed: stopped by user).
suit_dispatch_stop() {
  local now=0 root key plans f id n=0
  local -A info=()
  case "${1:-}" in
    "") ;;
    --now) now=1 ;;
    *)
      echo "usage: suit dispatch stop [--now]" >&2
      return 2
      ;;
  esac
  if ! suit_dispatch_running; then
    echo "the dispatcher is not running"
    return 0
  fi
  suit_dispatch_read_info

  # Under systemd, stop the service (so it is not restarted); otherwise signal the process.
  # --no-block: return now instead of waiting up to the unit's stop timeout.
  if [[ ${info[mode]:-} == systemd ]] && command -v systemctl >/dev/null 2>&1; then
    systemctl --user stop --no-block suit-dispatch
  else
    kill -TERM "${info[pid]}"
  fi

  if ((now)); then
    while read -r root; do
      [[ -d $root ]] || continue
      key="$(suit_project_key "$root")"
      plans="$SUIT_PROJECTS/$key/plans"
      for f in "$plans"/*.md; do
        suit_plan_file_ok "$f" || continue
        suit_plan_read "$f"
        [[ $PLAN_status == in-progress ]] || continue
        id="${f##*/}"
        id="${id%.md}"
        if suit_plan_alive "$id"; then
          suit_plan_stop_id "$plans" "$id" && {
            echo "stopped plan $id"
            n=$((n + 1))
          }
        fi
      done
    done < <(suit_dispatch_roots)
    echo "dispatcher stopping; $n running plan(s) stopped"
  else
    echo "dispatcher stopping: it starts nothing new and exits when the running plans finish (see: suit dispatch status)"
  fi
}

# suit_dispatch_start   starts the systemd user service (for a dispatcher in this terminal,
# run plain `suit dispatch`)
suit_dispatch_start() {
  (($# == 0)) || {
    echo "usage: suit dispatch start" >&2
    return 2
  }
  if suit_dispatch_running; then
    echo "the dispatcher is already running (see: suit dispatch status)"
    return 0
  fi
  command -v systemctl >/dev/null 2>&1 ||
    {
      echo "suit dispatch: no systemd here; run 'suit dispatch' in a terminal instead" >&2
      return 1
    }
  systemctl --user cat suit-dispatch >/dev/null 2>&1 ||
    {
      echo "suit dispatch: the service is not installed; run ./install.sh in the suit repo" >&2
      return 1
    }
  systemctl --user start suit-dispatch
  echo "dispatcher started (output: journalctl --user -u suit-dispatch -f)"
  if ! systemctl --user is-enabled suit-dispatch >/dev/null 2>&1; then
    echo "to start it at every login too: systemctl --user enable suit-dispatch"
  fi
}

# suit_dispatch_pause / suit_dispatch_resume   a flag file the dispatcher looks at on every pass.
# Paused, it keeps running (and tidying up) but starts no plan; running plans carry on.
# The flag stays if the dispatcher restarts, so it also starts paused.
suit_dispatch_pause() {
  (($# == 0)) || {
    echo "usage: suit dispatch pause" >&2
    return 2
  }
  mkdir -p "$SUIT_GUARD/dispatch"
  : >"$SUIT_GUARD/dispatch/paused"
  echo "paused: running plans continue, nothing new starts until: suit dispatch resume"
  if ! suit_dispatch_running; then echo "(the dispatcher is not running; it will start paused)"; fi
}

suit_dispatch_resume() {
  (($# == 0)) || {
    echo "usage: suit dispatch resume" >&2
    return 2
  }
  if [[ ! -e $SUIT_GUARD/dispatch/paused ]]; then
    echo "the dispatcher is not paused"
    return 0
  fi
  rm -f -- "$SUIT_GUARD/dispatch/paused"
  echo "resumed: plans start again at the dispatcher's next look"
}
