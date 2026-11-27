# hold.sh: holds, so the dispatcher stops starting plans for an agent that cannot work right now
# (out of usage, out of credits, model server down). A hold is a file in guard/dispatch/hold/:
#   key=claude                     who is held: an agent, or agent/provider (see suit_hold_key)
#   kind=limit|near-limit|failures refused by a usage limit, a usage window at SUIT_LIMIT_PAUSE_AT,
#                                  or plans failing in a row
#   until=1795771200               epoch; once past, plans start again
#   minutes=30                     how long a failures hold lasted (doubles if the next plan fails too)
#   reason=usage limit (five_hour)
#   plans=/path/a.md /path/b.md    plans that failed because of it (suit dispatch release --requeue)
# An expired hold file stays until the next plan of that key ends: if that plan fails without
# a status too, the hold comes back at once, twice as long ("probing"); if it ends any other
# way, the file is removed.
# Failures in a row are counted in guard/dispatch/hold/streak/<key>, one plan file per line.
# The usage windows an agent reported in its last plan run (claude: 5-hour and 7-day) are kept
# in guard/dispatch/usage/<key> for `suit dispatch status`: "plan ID", "at EPOCH", then one
# "window NAME PERCENT RESET" line each.
# Settings (suit.env): SUIT_FAIL_HOLD_AFTER    failures in a row before a hold (0 = never)
#                      SUIT_FAIL_HOLD_MINUTES  the first hold's length
#                      SUIT_LIMIT_PAUSE_AT     hold when a usage window is this full (0.9 = 90%);
#                                              SUIT_LIMIT_PAUSE_AT_<agent> for one agent
# (defaults in paths.sh)

SUIT_HOLD_MAX_MINUTES=480 # a failures hold doubles up to 8 hours

suit_hold_dir() { printf '%s/dispatch/hold\n' "$SUIT_GUARD"; }

# suit_hold_key AGENT MODEL   prints who a plan's failure holds: the agent, plus the provider
# when the model is written provider/model (opencode: local qwen keeps running while a paid
# provider is out of credits). Characters other than letters, digits and _.- become _.
suit_hold_key() {
  local agent="$1" model="$2" prov=""
  [[ $model == */* ]] && prov="${model%%/*}"
  prov="${prov//[^a-zA-Z0-9_.-]/_}"
  printf '%s%s\n' "$agent" "${prov:+/$prov}"
}

# suit_hold_file KEY   prints the hold file of KEY (the / of agent/provider becomes +)
suit_hold_file() { printf '%s/%s\n' "$(suit_hold_dir)" "${1//\//+}"; }

# suit_hold_read FILE   reads a hold file into the associative array 'hold' of the caller
suit_hold_read() {
  local k v
  hold=()
  [[ -f $1 ]] || return 1
  while IFS='=' read -r k v; do
    [[ -n $k ]] && hold[$k]="$v"
  done <"$1"
  return 0
}

# suit_hold_write KEY KIND UNTIL MINUTES REASON PLANS   writes KEY's hold file (a temp file
# moved into place, so a reader never sees half of it)
suit_hold_write() {
  local f
  f="$(suit_hold_file "$1")"
  printf 'key=%s\nkind=%s\nuntil=%s\nminutes=%s\nreason=%s\nplans=%s\n' "$@" >"$f.tmp"
  mv -f -- "$f.tmp" "$f"
}

# suit_hold_time EPOCH   prints a time the short way: 14:05 today, else "Nov 28 14:05"
suit_hold_time() {
  if [[ "$(date -d "@$1" +%F)" == "$(date +%F)" ]]; then
    date -d "@$1" +%H:%M
  else
    date -d "@$1" '+%b %d %H:%M'
  fi
}

# suit_hold_reason AGENT MODEL   prints why a plan for AGENT/MODEL must wait (nothing if it
# need not): a hold on the agent, or on the agent/provider, that has not expired.
suit_hold_reason() {
  local k now
  local -A hold=()
  now="$(date +%s)"
  for k in "$1" "$(suit_hold_key "$1" "$2")"; do
    suit_hold_read "$(suit_hold_file "$k")" || continue
    [[ ${hold[until]:-0} =~ ^[0-9]+$ ]] && ((hold[until] > now)) || continue
    echo "waits: $k is held until $(suit_hold_time "${hold[until]}") (${hold[reason]:-?}); to retry now: suit dispatch release $k"
    return 0
  done
  return 0
}

# suit_hold_settings   prints "AFTER MINUTES": SUIT_FAIL_HOLD_* if they are whole numbers,
# else the defaults (with a warning on stderr)
suit_hold_settings() {
  local after="$SUIT_FAIL_HOLD_AFTER" minutes="$SUIT_FAIL_HOLD_MINUTES"
  if [[ ! $after =~ ^[0-9]+$ || ! $minutes =~ ^[1-9][0-9]*$ ]]; then
    echo "suit: SUIT_FAIL_HOLD_AFTER and SUIT_FAIL_HOLD_MINUTES must be whole numbers; using 3 and 30" >&2
    after=3 minutes=30
  fi
  echo "$after $minutes"
}

# suit_hold_percent NUMBER   prints 0.63 as 63, 1 or 1.0 as 100 (bash has no decimals);
# fails for anything else
suit_hold_percent() {
  local frac
  [[ $1 =~ ^([0-9]+)(\.([0-9]*))?$ ]] || return 1
  frac="${BASH_REMATCH[3]}00"                              # "63" -> "6300", "" -> "00"
  echo $((10#${BASH_REMATCH[1]} * 100 + 10#${frac:0:2})) # 10#: "08" is decimal, not octal
}

# suit_hold_pause_at AGENT   prints the percent at which AGENT is held before the wall:
# SUIT_LIMIT_PAUSE_AT_<agent>, else SUIT_LIMIT_PAUSE_AT. A value that is not above 0 and at
# most 1 gives 90, with a warning on stderr.
suit_hold_pause_at() {
  local var="SUIT_LIMIT_PAUSE_AT_$1" name=SUIT_LIMIT_PAUSE_AT v pct
  v="${!var:-$SUIT_LIMIT_PAUSE_AT}" # ${!var}: the variable named in var; :- falls back
  [[ -z ${!var:-} ]] || name="$var"
  if pct="$(suit_hold_percent "$v")" && ((pct > 0 && pct <= 100)); then
    echo "$pct"
  else
    echo "suit: $name must be a number above 0 and at most 1 (0.9 = 90%), not '$v'; using 0.9" >&2
    echo 90
  fi
}

# suit_hold_usage KEY AGENT PLAN CHECK WINDOWS   records the usage windows a run reported
# (WINDOWS: "window NAME UTILIZATION RESET" lines from runner_usage) for `suit dispatch status`
# and, if CHECK is 1, holds KEY until the latest reset of the windows at or above AGENT's
# SUIT_LIMIT_PAUSE_AT. A longer hold already there is kept. Prints what it did.
suit_hold_usage() {
  local key="$1" agent="$2" plan="$3" check="$4" windows="$5"
  local dir f now at w name util reset pct until=0 why="" lockfd
  local -A last=() hold=()
  dir="$(suit_hold_dir)"
  mkdir -p "$dir" "$SUIT_GUARD/dispatch/usage"
  now="$(date +%s)"
  # The last report of each window counts: it is the most recent.
  while read -r w name util reset; do
    [[ $w == window && -n $name ]] || continue
    pct="$(suit_hold_percent "$util")" || continue
    [[ $reset =~ ^[0-9]+$ ]] || reset=0
    last[$name]="$pct $reset"
  done <<<"$windows"
  ((${#last[@]})) || return 0
  {
    echo "plan $plan"
    echo "at $now"
    for name in "${!last[@]}"; do echo "window $name ${last[$name]}"; done | sort
  } >"$SUIT_GUARD/dispatch/usage/${key//\//+}"

  ((check)) || return 0
  at="$(suit_hold_pause_at "$agent")"
  ((at < 100)) || return 0 # 1 = hold only when refused (a used-up window is a refusal)
  for name in "${!last[@]}"; do
    read -r pct reset <<<"${last[$name]}"
    ((pct >= at && reset > now)) || continue
    why="${why:+$why, }$name at $pct%"
    ((reset > until)) && until="$reset"
  done
  [[ -n $why ]] || return 0

  exec {lockfd}>"$dir/.lock"
  flock "$lockfd"
  f="$(suit_hold_file "$key")"
  suit_hold_read "$f" || true
  if [[ ${hold[until]:-} =~ ^[0-9]+$ ]] && ((hold[until] >= until)); then return 0; fi
  suit_hold_write "$key" near-limit "$until" "${hold[minutes]:-0}" "$why, pause at $at%" "${hold[plans]:-}"
  echo "$key is held until $(suit_hold_time "$until"): $why (SUIT_LIMIT_PAUSE_AT: $at%)"
}

# suit_hold_after_run KEY OUTCOME PLANFILE [LIMIT_TYPE RESET]   updates holds after a plan run.
# OUTCOME: limit (the agent was refused by a usage limit; PLANFILE is given only if the plan
# became failed), nostatus (it ended without setting a status), ok (anything else).
# Prints what it did, for the plan's log. One run at a time (flock): plans can end together.
suit_hold_after_run() {
  local key="$1" outcome="$2" plan="${3:-}" ltype="${4:-}" reset="${5:-}"
  local dir f streakf now after minutes lockfd n until plans
  local -A hold=()
  dir="$(suit_hold_dir)"
  mkdir -p "$dir/streak"
  f="$(suit_hold_file "$key")"
  streakf="$dir/streak/${key//\//+}"
  exec {lockfd}>"$dir/.lock"
  flock "$lockfd"
  now="$(date +%s)"
  read -r after minutes < <(suit_hold_settings)
  suit_hold_read "$f" || true

  case "$outcome" in
    limit)
      rm -f -- "$streakf"
      until="$reset"
      if [[ ! $until =~ ^[0-9]+$ ]] || ((until <= now)); then until=$((now + minutes * 60)); fi
      plans="${hold[plans]:-}"
      [[ -n $plan && " $plans " != *" $plan "* ]] && plans="${plans:+$plans }$plan"
      suit_hold_write "$key" limit "$until" "$minutes" "usage limit${ltype:+ ($ltype)}" "$plans"
      echo "$key is held until $(suit_hold_time "$until"): usage limit${ltype:+ ($ltype)}"
      ;;
    nostatus)
      if [[ ${hold[until]:-} =~ ^[0-9]+$ ]] && ((hold[until] > now)); then
        # Held already (by a plan that ended while this one ran): add this plan to its list.
        plans="${hold[plans]:-}"
        [[ " $plans " == *" $plan "* ]] || plans="${plans:+$plans }$plan"
        suit_hold_write "$key" "${hold[kind]}" "${hold[until]}" "${hold[minutes]}" "${hold[reason]}" "$plans"
      elif [[ ${hold[kind]:-} == failures && ${hold[minutes]:-} =~ ^[0-9]+$ ]]; then
        # The first plan after a failures hold failed too: hold again at once, twice as long.
        n=$((hold[minutes] * 2))
        ((n <= SUIT_HOLD_MAX_MINUTES)) || n=$SUIT_HOLD_MAX_MINUTES
        plans="${hold[plans]:-}"
        [[ " $plans " == *" $plan "* ]] || plans="${plans:+$plans }$plan"
        suit_hold_write "$key" failures $((now + n * 60)) "$n" "still failing after a hold" "$plans"
        echo "$key failed again after its hold; held until $(suit_hold_time $((now + n * 60))) (suit dispatch release $key to retry now)"
      else
        ((after > 0)) || return 0
        echo "$plan" >>"$streakf"
        n="$(wc -l <"$streakf")"
        ((n >= after)) || return 0
        plans="$(paste -sd' ' "$streakf")"
        rm -f -- "$streakf"
        suit_hold_write "$key" failures $((now + minutes * 60)) "$minutes" "$n plans failed in a row" "$plans"
        echo "$key: $n plans in a row ended without a status; held until $(suit_hold_time $((now + minutes * 60))) (suit dispatch release $key to retry now)"
      fi
      ;;
    ok)
      rm -f -- "$streakf"
      # The agent works again: an expired hold has done its job.
      if [[ -f $f ]] && ! { [[ ${hold[until]:-} =~ ^[0-9]+$ ]] && ((hold[until] > now)); }; then
        rm -f -- "$f"
      fi
      ;;
  esac
  return 0
}

# suit_hold_list   prints one line per hold file: "KEY|STATE|UNTIL|REASON|PLANS"
# (STATE: held, or expired = waiting for the next plan to show whether it works again)
suit_hold_list() {
  local f now st
  local -A hold=()
  now="$(date +%s)"
  for f in "$(suit_hold_dir)"/*; do
    [[ -f $f && $f != *.tmp && ${f##*/} != .lock ]] || continue
    suit_hold_read "$f" || continue
    st=expired
    if [[ ${hold[until]:-} =~ ^[0-9]+$ ]] && ((hold[until] > now)); then st=held; fi
    printf '%s|%s|%s|%s|%s\n' "${hold[key]:-?}" "$st" "${hold[until]:-}" "${hold[reason]:-}" "${hold[plans]:-}"
  done
  return 0
}

# suit_hold_usage_lines   prints one line per agent with usage figures, for `suit dispatch status`:
#   claude  five_hour 63% (resets 14:00), seven_day 26% (resets Dec 01 08:00)  [after plan foo, 12m ago]
suit_hold_usage_lines() {
  local f k a b c plan at now ws
  now="$(date +%s)"
  for f in "$SUIT_GUARD/dispatch/usage"/*; do
    [[ -f $f ]] || continue
    plan="?" at="$now" ws=""
    while read -r k a b c; do
      case "$k" in
        plan) plan="$a" ;;
        at) [[ $a =~ ^[0-9]+$ ]] && at="$a" ;;
        window)
          if [[ $c =~ ^[0-9]+$ ]] && ((c > now)); then
            ws="${ws:+$ws, }$a $b% (resets $(suit_hold_time "$c"))"
          else
            ws="${ws:+$ws, }$a $b% (reset since)"
          fi
          ;;
      esac
    done <"$f"
    [[ -n $ws ]] || continue
    k="${f##*/}"
    printf '%s  %s  [after plan %s, %s ago]\n' "${k//+//}" "$ws" "$plan" "$(suit_dispatch_ago $((now - at)))"
  done
  return 0
}

# suit_hold_release KEY [--requeue]   ends KEY's hold now. --requeue also sets the plans that
# failed because of it (and are still failed) back to queued, or approved if their approval
# still holds.
suit_hold_release() {
  local key="${1:-}" requeue=0 f p n=0 lockfd
  local -A hold=()
  case "${2:-}" in
    "") ;;
    --requeue) requeue=1 ;;
    *) key="" ;;
  esac
  [[ -n $key && $key != -* ]] || {
    echo "usage: suit dispatch release <agent>[/<provider>] [--requeue]" >&2
    return 2
  }
  f="$(suit_hold_file "$key")"
  suit_hold_read "$f" || {
    echo "suit dispatch: $key is not held (see: suit dispatch status)" >&2
    return 1
  }
  mkdir -p "$(suit_hold_dir)"
  exec {lockfd}>"$(suit_hold_dir)/.lock"
  flock "$lockfd"
  rm -f -- "$f" "$(suit_hold_dir)/streak/${key//\//+}"
  echo "released $key: its plans start again at the dispatcher's next look"
  ((requeue)) || {
    [[ -z ${hold[plans]:-} ]] || echo "plans that failed because of it: ${hold[plans]} (--requeue sets them back to queued)"
    return 0
  }
  for p in ${hold[plans]:-}; do
    suit_plan_file_ok "$p" || continue
    suit_plan_read "$p"
    [[ $PLAN_status == failed ]] || continue
    suit_plan_requeue "$p"
    echo "requeued ${p##*/}"
    n=$((n + 1))
  done
  echo "$n plan(s) back to queued"
}
