# plan.sh: plans are markdown files with a small header, one task each, run by an agent.
#   suit plan [-C dir] [ls] [dir] [all|<status>]   list a project's plans
#   suit plan [-C dir] approve <id> | all [status] [pattern]
#   suit plan [-C dir] review <id>
#   suit plan [-C dir] run <id>        run one plan now, headless (the dispatcher will call this)
#   suit plan [-C dir] archive [days]  move done plans older than that into plans/archive/
#   suit plan [-C dir] stop <id>       stop a running plan (it becomes failed: stopped by user)
#   suit plan [-C dir] log <id> [--full] [-n N] [-f]   what the plan's agent did, readable (needs jq; -n: last N lines, -f: follow)
# A plan lives in $SUIT_PROJECTS/<project key>/plans/<id>.md. Files starting with _ are ignored.
# The format is in plans-template/_template.md.

# In the order `suit plan ls` sums them up.
SUIT_PLAN_STATUSES=(in-progress approved queued failed blocked draft "done")

# suit_plans_dir DIR   prints the plans folder of the project at DIR
suit_plans_dir() {
  printf '%s/%s/plans\n' "$SUIT_PROJECTS" "$(suit_project_key "$1")"
}

# suit_plan_is_status WORD   succeeds if WORD is a plan status
suit_plan_is_status() {
  local s
  for s in "${SUIT_PLAN_STATUSES[@]}"; do
    [[ $1 == "$s" ]] && return 0
  done
  return 1
}

# suit_plan_read FILE   reads the header (between the first two '---' lines) into PLAN_<field>.
# Only the header is read, so a 'status:' line in the plan's text is never mistaken for it.
# id: is informational (the file name is the id). as: is the plan's role (roles.sh).
suit_plan_read() {
  suit_header_read "$1" PLAN_ status project mode network agent model effort capabilities depends_on budget as
}

# suit_plan_needs_approval   succeeds if the plan just read must be approved by you before it
# runs: it writes to the project, or it wants the open internet. Plans default to network
# 'model' whatever SUIT_NET says, so an unattended plan never gets the internet by accident.
suit_plan_needs_approval() {
  [[ ${PLAN_mode:-ro} == rw || ${PLAN_network:-model} == open ]]
}

# suit_plan_file_ok FILE   succeeds for a real plan file: a regular file, not a symlink, not _*.
# Plans will be writable from containers. A symlink planted there could point at one of your
# files, and suit would read it (and copy it back) when it changes the status.
suit_plan_file_ok() {
  [[ -f $1 && ! -L $1 && ${1##*/} != _* ]]
}

# suit_plan_dir_of [DIR]   prints the plans folder of the project DIR (default: SUIT_DEFAULT_DIR or .)
suit_plan_dir_of() {
  local dir="${1:-${SUIT_DEFAULT_DIR:-.}}" real
  real="$(realpath -e -- "$dir" 2>/dev/null)" && [[ -d $real ]] ||
    {
      echo "suit plan: '$dir' is not a directory" >&2
      return 1
    }
  suit_project_remember "$real"
  suit_plans_dir "$real"
}

# suit_project_remember DIR   writes DIR into projects/<key>/root, so the dispatcher knows
# where each plans folder's project is (the key is a hash and cannot be turned back).
# That folder is never mounted into a container, so an agent cannot point it elsewhere.
suit_project_remember() {
  local pdata
  pdata="$SUIT_PROJECTS/$(suit_project_key "$1")"
  mkdir -p "$pdata"
  if [[ "$(cat "$pdata/root" 2>/dev/null)" != "$1" ]]; then
    printf '%s\n' "$1" >"$pdata/root"
  fi
}

# suit_plan_resolve PLANS NAME   prints the plan file for NAME: the exact id, or the only
# plan whose name contains NAME.
suit_plan_resolve() {
  local plans="$1" name="${2%.md}" g
  local -a hits=()
  [[ -n $name ]] || {
    echo "suit plan: which plan? See: suit plan ls" >&2
    return 2
  }
  if suit_plan_file_ok "$plans/$name.md"; then
    printf '%s\n' "$plans/$name.md"
    return 0
  fi
  for g in "$plans"/*"$name"*.md; do
    if suit_plan_file_ok "$g"; then hits+=("$g"); fi
  done
  case ${#hits[@]} in
    1) printf '%s\n' "${hits[0]}" ;;
    0)
      echo "suit plan: no plan matches '$name'. See: suit plan ls all" >&2
      return 1
      ;;
    *)
      echo "suit plan: '$name' matches ${#hits[@]} plans; be more precise" >&2
      return 1
      ;;
  esac
}

# suit_plan_hash FILE   prints the sha256 of FILE without the status: line of its header, so
# the status can change (approved, in-progress, done) and the approval still holds.
suit_plan_hash() {
  awk '/^---$/ && h < 2 { h++; print; next }   # count the header fences
       h == 1 && /^status:/ { next }            # skip status: inside the header only
       { print }' "$1" | sha256sum | cut -d' ' -f1
}

# suit_plan_approvals_dir PLANS   prints where approvals of these plans are kept. It is under
# $SUIT_GUARD, which is never mounted into a container, so an agent cannot approve its own plan.
suit_plan_approvals_dir() {
  printf '%s/approvals/%s\n' "$SUIT_GUARD" "$(basename "$(dirname "$1")")"
}

# suit_plan_approved PLANS FILE   succeeds if FILE was approved and has not changed since.
suit_plan_approved() {
  local id="${2##*/}" want
  id="${id%.md}"
  want="$(cat "$(suit_plan_approvals_dir "$1")/$id" 2>/dev/null)" || return 1
  [[ -n $want && "$(suit_plan_hash "$2")" == "$want" ]]
}

# suit_plan_set_status FILE STATUS   changes the status: line of the header, nothing else.
# Writes a new file next to it and moves it into place, so the file is never half written.
suit_plan_set_status() {
  local f="$1" st="$2" tmp
  suit_plan_is_status "$st" || {
    echo "suit plan: unknown status '$st'" >&2
    return 2
  }
  suit_plan_file_ok "$f" || {
    echo "suit plan: not a plan file: $f" >&2
    return 1
  }
  tmp="$(mktemp "$f.XXXXXX")"
  SUIT_CLEANUP+=("$tmp")
  awk -v st="$st" '/^---$/ && h < 2 { h++; print; next }
                   h == 1 && /^status:/ { print "status: " st; next }
                   { print }' "$f" >"$tmp"
  mv -- "$tmp" "$f"
}

# suit_plan_check FILE   prints the problems in a plan's header (nothing if it is fine)
suit_plan_check() {
  suit_plan_read "$1"
  [[ -n $PLAN_status ]] || echo "no status: line in the header"
  case "${PLAN_mode:-ro}" in ro | rw) ;; *) echo "mode: must be ro or rw, not '$PLAN_mode'" ;; esac
  case "${PLAN_network:-model}" in
    model | open) ;;
    # Every agent reaches its model over the network, a local one too: with none it cannot work.
    none) echo "network: none leaves the agent without its model; use model (only the model) or open (internet)" ;;
    *) echo "network: must be model or open, not '$PLAN_network'" ;;
  esac
  if [[ -n $PLAN_as && ! $PLAN_as =~ ^[a-z0-9_-]+$ ]]; then
    echo "as: must be a role name (a-z, 0-9, _ and -), not '$PLAN_as'"
  fi
  if [[ -n $PLAN_budget && ! $PLAN_budget =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    echo "budget: must be dollars like 0.50 or 2, not '$PLAN_budget'"
  fi
  return 0
}

# suit_plan_approve_file PLANS FILE [HASH]   approves one plan. HASH is the content you saw
# (from review); without it, the file as it is now.
suit_plan_approve_file() {
  local plans="$1" f="$2" hash="${3:-}" ad id problems
  id="${f##*/}"
  id="${id%.md}"
  problems="$(suit_plan_check "$f")"
  if [[ -n $problems ]]; then
    printf 'suit plan: %s not approved:\n%s\n' "$id" "$problems" | sed '2,$s/^/  /' >&2
    return 1
  fi
  suit_plan_read "$f" # the check ran in a subshell $(...): its PLAN_ values did not reach us
  case "$PLAN_status" in
    draft | queued | approved | failed | blocked) ;;
    *)
      echo "suit plan: $id is '$PLAN_status'; only draft, queued, failed or blocked plans can be approved" >&2
      return 1
      ;;
  esac
  [[ -n $hash ]] || hash="$(suit_plan_hash "$f")"
  ad="$(suit_plan_approvals_dir "$plans")"
  mkdir -p "$ad"
  printf '%s\n' "$hash" >"$ad/$id"
  suit_plan_set_status "$f" approved
}

# suit_plan_approve PLANS <id> | all [status] [pattern]
suit_plan_approve() {
  local plans="$1" want pat g f ans need=0
  local -a list=()
  shift
  if [[ ${1:-} != all ]]; then
    f="$(suit_plan_resolve "$plans" "${1:-}")" || return 1
    suit_plan_approve_file "$plans" "$f" || return 1
    echo "approved ${f##*/}"
    return 0
  fi

  want="${2:-queued}"
  pat="${3:-}"
  suit_plan_is_status "$want" || {
    echo "suit plan: unknown status '$want'" >&2
    return 2
  }
  for g in "$plans"/*.md; do
    suit_plan_file_ok "$g" || continue
    suit_plan_read "$g"
    [[ $PLAN_status == "$want" ]] || continue
    [[ -z $pat || ${g##*/} == *"$pat"* ]] || continue
    list+=("$g")
    if suit_plan_needs_approval; then need=$((need + 1)); fi
  done
  if ((${#list[@]} == 0)); then
    echo "no $want plans${pat:+ matching '$pat'}"
    return 0
  fi
  read -r -p "Approve ${#list[@]} $want plans ($need writable or with internet)? [y/N] " ans || ans=""
  [[ $ans == [yY]* ]] || {
    echo "cancelled"
    return 1
  }
  for g in "${list[@]}"; do
    if suit_plan_approve_file "$plans" "$g"; then echo "approved ${g##*/}"; fi
  done
  return 0
}

# ---------------------------------------------------------------- auto-approve
# A project can let the dispatcher approve its writable plans for you (suit plan auto-approve on).
# Only mode: rw with network: model: internet plans always wait for you. The switch is a file in
# $SUIT_GUARD/auto-approve/<project key>, never mounted, so no agent can turn it on. It holds
# since=<epoch> and until=<epoch> (0: no end). An expired file is simply off.

# suit_plan_auto_file PLANS   prints where this project's switch is kept
suit_plan_auto_file() {
  printf '%s/auto-approve/%s\n' "$SUIT_GUARD" "$(basename "$(dirname "$1")")"
}

# suit_plan_auto_until PLANS   prints when auto-approve ends (0: no end) and succeeds while it is
# on; fails when it is off or over. Sets AUTO_since for the caller.
suit_plan_auto_until() {
  local f k v since="" until=""
  f="$(suit_plan_auto_file "$1")"
  [[ -f $f ]] || return 1
  while IFS='=' read -r k v; do
    case "$k" in
      since) since="$v" ;;
      until) until="$v" ;;
    esac
  done <"$f"
  [[ $since =~ ^[0-9]+$ && $until =~ ^[0-9]+$ ]] || return 1
  ((until == 0 || until > $(date +%s))) || return 1
  AUTO_since="$since"
  echo "$until"
}

# suit_plan_auto_state PLANS   one line: "on until 22:00", "on (no end)" or "off"
suit_plan_auto_state() {
  local until
  if until="$(suit_plan_auto_until "$1")"; then
    if ((until == 0)); then echo "on (no end)"; else echo "on until $(suit_hold_time "$until")"; fi
  else
    echo "off"
  fi
}

# suit_plan_auto_approve PLANS [on [--for DURATION] | off]   turns auto-approve on or off for
# this project, or shows it. DURATION: 30m, 8h, 2d.
suit_plan_auto_approve() {
  local plans="$1" f until=0 dur n
  f="$(suit_plan_auto_file "$plans")"
  case "${2:-}" in
    "") echo "auto-approve: $(suit_plan_auto_state "$plans")" ;;
    on)
      if [[ ${3:-} == --for ]]; then
        dur="${4:-}"
        [[ $dur =~ ^([1-9][0-9]*)([mhd])$ ]] || {
          echo "suit plan: --for needs a duration like 30m, 8h or 2d, not '$dur'" >&2
          return 2
        }
        n="${BASH_REMATCH[1]}" # the number; BASH_REMATCH[2] is the unit
        case "${BASH_REMATCH[2]}" in
          m) n=$((n * 60)) ;;
          h) n=$((n * 3600)) ;;
          d) n=$((n * 86400)) ;;
        esac
        until=$(($(date +%s) + n))
      elif (($# > 2)); then
        echo "usage: suit plan auto-approve on [--for 30m|8h|2d]" >&2
        return 2
      fi
      mkdir -p "${f%/*}"
      printf 'since=%s\nuntil=%s\n' "$(date +%s)" "$until" >|"$f"
      echo "auto-approve: $(suit_plan_auto_state "$plans")"
      echo "The dispatcher now approves this project's queued writable plans (mode rw, network model)"
      echo "without asking you. Internet plans (network open) still wait for you."
      ;;
    off)
      rm -f -- "$f"
      echo "auto-approve: off"
      ;;
    *)
      echo "usage: suit plan auto-approve [on [--for 30m|8h|2d] | off]" >&2
      return 2
      ;;
  esac
}

# suit_plan_auto_try PLANS FILE   approves FILE if this project's auto-approve is on and FILE is a
# queued plan with mode rw and network model and a valid header. Prints a line when it did.
suit_plan_auto_try() {
  local plans="$1" f="$2" id log AUTO_since=""
  suit_plan_auto_until "$plans" >/dev/null || return 0
  suit_plan_read "$f"
  [[ $PLAN_status == queued && ${PLAN_mode:-ro} == rw && ${PLAN_network:-model} == model ]] || return 0
  [[ -z "$(suit_plan_check "$f")" ]] || return 0 # an invalid plan waits for you, and plan ls says why
  id="${f##*/}"
  id="${id%.md}"
  suit_plan_approve_file "$plans" "$f" 2>/dev/null || return 0
  log="$(dirname "$plans")/logs/$id.log"
  mkdir -p "${log%/*}"
  echo "$(date '+%F %T') $id: auto-approved (auto-approve on since $(suit_hold_time "$AUTO_since"))" | tee -a "$log"
}

# suit_plan_review PLANS <id>   shows a plan, then offers to approve exactly what you saw.
suit_plan_review() {
  local plans="$1" f hash ans
  f="$(suit_plan_resolve "$plans" "${2:-}")" || return 1
  hash="$(suit_plan_hash "$f")"
  if command -v bat >/dev/null 2>&1; then
    bat --paging=always -l md -- "$f"
  elif command -v less >/dev/null 2>&1; then
    less -FSRXc -- "$f"
  else
    cat -- "$f"
  fi
  suit_plan_read "$f"
  case "$PLAN_status" in draft | queued | failed | blocked) ;; *) return 0 ;; esac
  read -r -p "Approve ${f##*/}? [y/N] " ans || ans=""
  [[ $ans == [yY]* ]] || return 0
  # The plans folder will be writable by agents: approve only the version you just read.
  if [[ "$(suit_plan_hash "$f")" != "$hash" ]]; then
    echo "suit plan: ${f##*/} changed while you were reading it. Review it again." >&2
    return 1
  fi
  suit_plan_approve_file "$plans" "$f" "$hash" || return 1
  echo "approved ${f##*/}"
}

# suit_plan_model_allowed AGENT MODEL   succeeds if MODEL may be used by plans for AGENT.
# The list is SUIT_MODELS_<agent> in suit.env (space-separated); unset or empty = no limit.
# An empty MODEL (the agent's own default) is always allowed.
suit_plan_model_allowed() {
  local var="SUIT_MODELS_$1" m
  [[ -n $2 && -n ${!var:-} ]] || return 0 # ${!var}: the value of the variable named in var
  for m in ${!var}; do
    [[ $m == "$2" ]] && return 0
  done
  return 1
}

# suit_plan_effective   after suit_plan_read: what the plan runs with, its role (as:) included.
# Sets PLAN_EFF_agent, PLAN_EFF_model, PLAN_EFF_effort, PLAN_EFF_caps (space-separated). The
# plan's own fields win (a role's model and effort count only for the role's own agent, see
# suit_role_defaults) and capabilities add up. Mode and network are never taken from a role:
# agents choose roles, and a plan's access must stay what its header (and your approval) says.
# Fails for a missing or broken role, with the reason in PLAN_EFF_problem (PLAN_EFF_* then hold
# the plan's own fields).
suit_plan_effective() {
  PLAN_EFF_agent="${PLAN_agent:-$SUIT_RUNNER}" PLAN_EFF_model="$PLAN_model"
  PLAN_EFF_effort="$PLAN_effort" PLAN_EFF_caps="$PLAN_capabilities" PLAN_EFF_problem=""
  [[ -n $PLAN_as ]] || return 0
  PLAN_EFF_problem="$(suit_role_check "$PLAN_as")"
  if [[ -n $PLAN_EFF_problem ]]; then
    PLAN_EFF_problem="role '$PLAN_as': ${PLAN_EFF_problem//$'\n'/; }"
    return 1
  fi
  suit_role_defaults "$PLAN_as" "$PLAN_agent"
  PLAN_EFF_agent="$ROLE_EFF_agent"
  PLAN_EFF_model="${PLAN_model:-$ROLE_EFF_model}"
  PLAN_EFF_effort="${PLAN_effort:-$ROLE_EFF_effort}"
  # shellcheck disable=SC2086  # unquoted on purpose: one word per capability
  PLAN_EFF_caps="$(printf '%s\n' $PLAN_capabilities $ROLE_capabilities | sort -u | paste -sd' ')"
  return 0
}

# suit_plan_writers   prints how many writable plans may run at once in one project:
# SUIT_PLAN_WRITERS when it is a whole number of 1 or more, else 1 (the safe value)
suit_plan_writers() {
  if [[ ${SUIT_PLAN_WRITERS:-1} =~ ^[1-9][0-9]*$ ]]; then echo "$SUIT_PLAN_WRITERS"; else echo 1; fi
}

# suit_plan_requeue FILE   puts a plan back in line: approved if it needs an approval and its
# approval still holds (the file is unchanged), else queued
suit_plan_requeue() {
  suit_plan_read "$1"
  if suit_plan_needs_approval && suit_plan_approved "$(dirname "$1")" "$1"; then
    suit_plan_set_status "$1" approved
  else
    suit_plan_set_status "$1" queued
  fi
}

# suit_plan_dep_status PLANS ID   prints the status of plan ID, looking in plans/archive/ too
# (only done plans are archived). Prints nothing if there is no such plan.
suit_plan_dep_status() {
  local f
  for f in "$1/$2.md" "$1/archive/$2.md"; do
    if suit_plan_file_ok "$f"; then
      suit_plan_read "$f"
      printf '%s\n' "$PLAN_status"
      return 0
    fi
  done
  return 0
}

# suit_plan_wait_reason PLANS FILE   prints why the plan cannot start now (nothing if it can):
# its status, a missing approval, dependencies not done, or a hold on its agent (hold.sh).
# An approved plan that changed since is reset to draft. Used by suit plan run and by the
# dispatcher.
suit_plan_wait_reason() {
  local plans="$1" f="$2" id dep st deps agent model
  id="${f##*/}"
  id="${id%.md}"
  suit_plan_read "$f"
  case "$PLAN_status" in
    queued)
      if suit_plan_needs_approval; then
        echo "needs your approval first (mode rw or network open): suit plan review $id"
        return 0
      fi
      ;;
    approved)
      if ! suit_plan_approved "$plans" "$f"; then
        suit_plan_set_status "$f" draft
        echo "changed after it was approved (or was never approved); reset to draft. Review it: suit plan review $id"
        return 0
      fi
      ;;
    in-progress)
      echo "is already running"
      return 0
      ;;
    *)
      echo "is '$PLAN_status'; only queued or approved plans run"
      return 0
      ;;
  esac
  # Keep what we need: suit_plan_dep_status reads the other plans' headers over PLAN_*.
  suit_plan_effective || true # a broken role: suit plan run blocks the plan, not this check
  deps="$PLAN_depends_on" agent="$PLAN_EFF_agent" model="$PLAN_EFF_model"
  for dep in ${deps//[\[\],]/ }; do
    st="$(suit_plan_dep_status "$plans" "$dep")"
    if [[ $st != "done" ]]; then
      echo "waits on $dep (${st:-missing})"
      return 0
    fi
  done
  suit_hold_reason "$agent" "$model"
}

# suit_plan_container ID   prints the name of the container a plan run uses
suit_plan_container() {
  printf 'suit-plan-%s\n' "${1//[^a-zA-Z0-9_.-]/-}"
}

# suit_plan_alive ID   succeeds if the plan's container exists (the run is really going on)
suit_plan_alive() {
  suit_engine_env
  engine container exists "$(suit_plan_container "$1")" 2>/dev/null
}

# suit_plan_reconcile PLANS [MIN_AGE]   marks failed the in-progress plans whose run has died
# (a reboot, a crash): no container is left, so nothing will ever finish them. MIN_AGE (seconds,
# default 0) skips plans changed more recently: a run that just started has no container yet.
suit_plan_reconcile() {
  local plans="$1" min_age="${2:-0}" f id log now
  now="$(date +%s)"
  for f in "$plans"/*.md; do
    suit_plan_file_ok "$f" || continue
    suit_plan_read "$f"
    [[ $PLAN_status == in-progress ]] || continue
    ((now - $(stat -c %Y -- "$f") >= min_age)) || continue
    id="${f##*/}"
    id="${id%.md}"
    suit_plan_alive "$id" && continue
    log="$(dirname "$plans")/logs/$id.log"
    mkdir -p "${log%/*}"
    suit_plan_note "$f" "failed: its run was interrupted (no container was left: a reboot, a crash). Try again."
    suit_plan_set_status "$f" failed
    echo "$(date '+%F %T') $id: interrupted (no container found); set to failed" | tee -a "$log"
  done
  return 0
}

# suit_plan_stop_id PLANS ID   stops the container of a running plan. A marker file next to its
# log tells the run why it ended, so the plan becomes "failed (stopped by user)".
suit_plan_stop_id() {
  local plans="$1" id="$2" logs
  logs="$(dirname "$plans")/logs"
  mkdir -p "$logs"
  : >"$logs/$id.stop"
  suit_engine_env
  engine stop -t 10 "$(suit_plan_container "$id")" >/dev/null
}

# suit_plan_stop PLANS <id>   stops one running plan
suit_plan_stop() {
  local plans="$1" f id
  f="$(suit_plan_resolve "$plans" "${2:-}")" || return 1
  id="${f##*/}"
  id="${id%.md}"
  suit_plan_read "$f"
  [[ $PLAN_status == in-progress ]] || {
    echo "suit plan: $id is not running (status: $PLAN_status)" >&2
    return 1
  }
  suit_plan_alive "$id" || {
    echo "suit plan: $id has no container; the dispatcher will mark it failed" >&2
    return 1
  }
  suit_plan_stop_id "$plans" "$id"
  echo "stopped $id (it will be marked failed: stopped by user)"
}

# suit_plan_image AGENT [CAP...]   prints the image a plan runs in: <prefix>-<agent>, or
# <prefix>-<agent>-<caps> (the same name suit run picks)
suit_plan_image() {
  local agent="$1"
  shift
  if (($#)); then
    printf '%s-%s-%s\n' "$SUIT_IMAGE_PREFIX" "$agent" "$(suit_mix_key "$@")"
  else
    printf '%s-%s\n' "$SUIT_IMAGE_PREFIX" "$agent"
  fi
}

# suit_plan_image_problem AGENT [CAP...]   prints why the plan's image is not there and what to
# run (nothing if it is there), or "build:IMAGE" when suit should build it (a mix, with
# SUIT_PLAN_BUILD=1). The base and agent images are never built unattended: suit rebuild is yours.
suit_plan_image_problem() {
  local agent="$1" img
  shift
  suit_engine_env
  img="$(suit_plan_image "$agent" "$@")"
  engine image exists "$img" 2>/dev/null && return 0
  if (($# == 0)); then
    echo "agent image $img not built: run suit rebuild $agent"
  elif ! engine image exists "$SUIT_IMAGE_PREFIX-base" 2>/dev/null; then
    echo "base image not built: run suit rebuild base"
  elif [[ $SUIT_PLAN_BUILD == 1 ]]; then
    echo "build:$img"
  else
    echo "needs image $img: run suit mix -a $agent $*"
  fi
}

# suit_plan_build LOGS ID LOG IMAGE AGENT CAP...   builds a plan's missing mix image, the way
# suit mix does. The output goes to LOGS/ID.build.log (not the plan's log: hundreds of lines).
# A lock per image: a second plan wanting the same one waits, then finds it built.
# LOGS/ID.building names the image while it builds (suit dispatch status shows it).
suit_plan_build() {
  local logs="$1" id="$2" log="$3" img="$4" agent="$5" lockfd rc=0
  shift 5
  mkdir -p "$SUIT_GUARD/locks"
  exec {lockfd}>"$SUIT_GUARD/locks/build-${img##*/}.lock"
  flock "$lockfd"
  if engine image exists "$img" 2>/dev/null; then # another plan built it while we waited
    exec {lockfd}>&-
    return 0
  fi
  printf '%s\n' "$img" >"$logs/$id.building"
  SUIT_CLEANUP+=("$logs/$id.building")
  echo "$(date '+%F %T') $id: building image $img (first plan with these capabilities; this can take minutes). Output: $logs/$id.build.log" | tee -a "$log"
  suit_mix -a "$agent" "$@" >"$logs/$id.build.log" 2>&1 || rc=$?
  rm -f -- "$logs/$id.building"
  exec {lockfd}>&- # let go of the lock: the plan does not need it while it runs
  if ((rc == 0)); then
    echo "$(date '+%F %T') $id: built $img" | tee -a "$log"
  fi
  return "$rc"
}

# suit_plan_building LOGS ID   prints the image a plan is building now (nothing if none). The
# marker file alone could be left by a killed run; the build lock says it is really going on.
suit_plan_building() {
  local img
  img="$(cat "$1/$2.building" 2>/dev/null)" || return 0
  [[ -n $img ]] || return 0
  if ! flock -n "$SUIT_GUARD/locks/build-${img##*/}.lock" true 2>/dev/null; then
    printf '%s\n' "$img"
  fi
  return 0
}

# suit_plan_note FILE TEXT   adds "- suit, <time>: TEXT" at the end of a plan (its Results, in
# the template's order), so whoever retries it reads why suit ended it. A plan that was approved
# stays approved: suit writes the new file itself, and records the approval of exactly what it
# wrote (a change someone made meanwhile is overwritten, never approved).
suit_plan_note() {
  local f="$1" text="$2" plans tmp id was=0
  plans="$(dirname "$f")"
  id="${f##*/}"
  id="${id%.md}"
  suit_plan_file_ok "$f" || return 0
  if suit_plan_approved "$plans" "$f"; then was=1; fi
  tmp="$(mktemp "$f.XXXXXX")"
  SUIT_CLEANUP+=("$tmp")
  {
    cat -- "$f"
    printf '\n- suit, %s: %s\n' "$(date '+%F %T')" "$text"
  } >"$tmp"
  if ((was)); then printf '%s\n' "$(suit_plan_hash "$tmp")" >"$(suit_plan_approvals_dir "$plans")/$id"; fi
  mv -f -- "$tmp" "$f"
}

# suit_plan_block FILE LOG REASON   the plan cannot run as written: mark it blocked and say why
# (in its log and in the plan itself).
suit_plan_block() {
  local id="${1##*/}"
  id="${id%.md}"
  suit_plan_note "$1" "blocked: $3"
  suit_plan_set_status "$1" blocked
  echo "$(date '+%F %T') $id: blocked: $3" | tee -a "$2" >&2
  return 1
}

# suit_plan_run ROOT PLANS <id>   runs one plan headless, if it is allowed to run now:
# queued and read-only without internet, or approved (and unchanged since). The agent fills in
# the plan's Results and status; if it stops without doing so, the plan is marked failed.
suit_plan_run() {
  local root="$1" plans="$2" f id why problems st proj real agent cap logs log lockfd slot slots lockbase rc=0 flag=-r
  local model budget off usage limit ltype reset holdkey outcome holdplan last line windows costs cost note _
  local -a caps=() runargs=()
  f="$(suit_plan_resolve "$plans" "${3:-}")" || return 1
  id="${f##*/}"
  id="${id%.md}"

  logs="$(dirname "$plans")/logs" # next to plans/, never mounted into a container
  mkdir -p "$logs"
  log="$logs/$id.log"

  # Not now (status, approval, dependencies): say so and change nothing.
  why="$(suit_plan_wait_reason "$plans" "$f")"
  [[ -z $why ]] || {
    echo "suit plan: $id $why" >&2
    return 1
  }

  # Cannot run as written: blocked, so the dispatcher does not retry it every few seconds.
  problems="$(suit_plan_check "$f")"
  [[ -z $problems ]] || {
    suit_plan_block "$f" "$log" "invalid header: ${problems//$'\n'/; }"
    return 1
  }
  suit_plan_read "$f"

  # What it runs with, its role included (from here on PLAN_EFF_*, not the plan's own fields).
  if ! suit_plan_effective; then
    suit_plan_block "$f" "$log" "$PLAN_EFF_problem (see: suit list)"
    return 1
  fi
  agent="$PLAN_EFF_agent"
  if ! suit_plan_model_allowed "$agent" "$PLAN_EFF_model"; then
    suit_plan_block "$f" "$log" "model '$PLAN_EFF_model' is not in SUIT_MODELS_$agent"
    return 1
  fi
  # Ask the agent's runner now whether it takes this agent/model/effort (the same check suit run
  # does later), so a bad plan is blocked before it starts instead of failing halfway. In a
  # subshell ( ... ): loading the runner here must not change anything for the real run.
  if ! why="$(
    suit_load_runner "$agent" 2>&1 || exit 1
    if [[ -n $PLAN_EFF_model || -n $PLAN_EFF_effort ]]; then
      declare -F runner_model_args >/dev/null || { echo "agent '$agent' takes no model: or effort:"; exit 1; }
      RUNNER_MODEL_ARGS=()
      runner_model_args headless "$PLAN_EFF_model" "$PLAN_EFF_effort" 2>&1 >/dev/null || exit 1
    fi
    if [[ -n $PLAN_budget ]] && ! declare -F runner_budget_args >/dev/null; then
      echo "agent '$agent' cannot cap a plan's cost (budget:); remove it, or use claude"
      exit 1
    fi
  )"; then
    suit_plan_block "$f" "$log" "${why#suit*: }"
    return 1
  fi
  read -r -a caps <<<"$PLAN_EFF_caps"
  for cap in "${caps[@]}"; do
    if [[ ! $cap =~ ^[a-z0-9_]+$ ]] || ! suit_cap_dir "$cap" >/dev/null; then
      suit_plan_block "$f" "$log" "unknown capability '$cap' (see: suit list)"
      return 1
    fi
  done

  # project: is a folder inside the project root (usually "."), never an outside path.
  proj="${PLAN_project:-.}"
  [[ $proj != /* && $proj != "~"* ]] || {
    suit_plan_block "$f" "$log" "project: must be relative"
    return 1
  }
  real="$(realpath -e -- "$root/$proj" 2>/dev/null)" && [[ -d $real ]] ||
    {
      suit_plan_block "$f" "$log" "no folder '$proj' in $root"
      return 1
    }
  [[ $real == "$root" || $real == "$root"/* ]] ||
    {
      suit_plan_block "$f" "$log" "project '$proj' is outside $root"
      return 1
    }

  # The image it runs in. A missing one is not the agent's fault, so it never counts as a
  # failure: blocked, or (a new capability combination, SUIT_PLAN_BUILD=1) built right now.
  why="$(suit_plan_image_problem "$agent" "${caps[@]}")"
  if [[ $why == build:* ]]; then
    if ! suit_plan_build "$logs" "$id" "$log" "${why#build:}" "$agent" "${caps[@]}"; then
      suit_plan_block "$f" "$log" "building its image failed (see $logs/$id.build.log)"
      return 1
    fi
    # The build took a while: the plan may have changed, or been started by hand meanwhile.
    why="$(suit_plan_wait_reason "$plans" "$f")"
    [[ -z $why ]] || {
      echo "suit plan: $id $why" >&2
      return 1
    }
    suit_plan_read "$f"
  elif [[ -n $why ]]; then
    suit_plan_block "$f" "$log" "$why"
    return 1
  fi

  # Writable plans per project at a time: SUIT_PLAN_WRITERS slots (1 by default), one lock file
  # each: <key>.lock, then <key>.2.lock, <key>.3.lock... The first free one is ours; flock holds
  # it until this process ends.
  if [[ ${PLAN_mode:-ro} == rw ]]; then
    mkdir -p "$SUIT_GUARD/locks"
    slots="$(suit_plan_writers)"
    lockbase="$SUIT_GUARD/locks/$(basename "$(dirname "$plans")")"
    for ((slot = 1; slot <= slots; slot++)); do
      if ((slot == 1)); then exec {lockfd}>"$lockbase.lock"; else exec {lockfd}>"$lockbase.$slot.lock"; fi
      flock -n "$lockfd" && break
      exec {lockfd}>&- # taken: close it and try the next slot
    done
    ((slot <= slots)) || {
      echo "suit plan: $id: $slots writable plan(s) already running on this project (SUIT_PLAN_WRITERS=$slots)" >&2
      return 1
    }
  fi

  [[ ${PLAN_mode:-ro} == rw ]] && flag=-w
  # Everything explicit, so suit run takes nothing but the text from the role (--as): mode and
  # network are the plan's alone.
  runargs=(-a "$agent" -n "${PLAN_network:-model}" "$flag")
  [[ -n $PLAN_EFF_model ]] && runargs+=(-m "$PLAN_EFF_model")
  [[ -n $PLAN_EFF_effort ]] && runargs+=(-e "$PLAN_EFF_effort")
  [[ -n $PLAN_as ]] && runargs+=(--as "$PLAN_as")
  runargs+=("${caps[@]}" "$real"
    "Execute the plan in /plans/$id.md. Follow the plan rules in your instructions (\"Plans\"): when you stop, fill in its Results and set its status.")

  rm -f -- "$logs/$id.stop" # a stop request left over from an earlier run
  suit_plan_set_status "$f" in-progress
  echo "$(date '+%F %T') $id: starting (${agent}${PLAN_EFF_model:+ $PLAN_EFF_model}${PLAN_as:+, as $PLAN_as}, ${PLAN_mode:-ro}, network ${PLAN_network:-model}). Log: $log" | tee -a "$log"

  # These locals are seen by suit_run (bash passes a caller's locals down), so no subshell is
  # needed and suit's cleanup still removes the proxy and temp folders.
  # shellcheck disable=SC2034  # read by suit_run, not here
  local SUIT_HEADLESS=1 SUIT_PLAN_ID="$id" SUIT_PLANS_DIR="$plans" SUIT_PLAN_BUDGET="$PLAN_budget" SUIT_PLAN_ROOT="$root"
  local SUIT_NAME
  # shellcheck disable=SC2034  # read by suit_run too
  SUIT_NAME="$(suit_plan_container "$id")"
  model="$PLAN_EFF_model" budget="$PLAN_budget" # the agent may edit the header; go by what was run
  off="$(stat -c %s -- "$log")" # this run's events start here; earlier runs are above
  suit_run "${runargs[@]}" </dev/null >>"$log" 2>&1 || rc=$?

  # What the agent's log says about usage limits and cost. Its runner reads this run's part of
  # the log (runner_usage, optional) and prints "rejected ...", "window ..." and "cost ..." lines.
  usage="$(
    suit_load_runner "$agent" >/dev/null 2>&1 || exit 0
    declare -F runner_usage >/dev/null || exit 0
    tail -c "+$((off + 1))" -- "$log" | runner_usage
  )" || usage=""
  limit="$(grep -m 1 '^rejected ' <<<"$usage" || true)"
  read -r _ ltype reset <<<"$limit" || true
  holdkey="$(suit_hold_key "$agent" "$model")"
  costs="$(grep '^cost ' <<<"$usage" || true)"
  cost="$(awk '{ s += $2 } END { printf "%.4f\n", s }' <<<"$costs")"

  st=""
  if suit_plan_file_ok "$f"; then
    suit_plan_read "$f"
    st="$PLAN_status"
  fi
  outcome=ok holdplan="" note=""
  if [[ $st == in-progress ]]; then
    if [[ -e $logs/$id.stop ]]; then
      suit_plan_set_status "$f" failed
      st="failed (stopped by user)"
      outcome="" # says nothing about the agent
    elif [[ -n $limit ]]; then
      # Cut off by a usage limit. A read-only plan can simply run again after the reset; a
      # writable one may have left half-done changes, so you decide (release --requeue).
      outcome=limit
      if [[ ${PLAN_mode:-ro} == rw ]]; then
        suit_plan_set_status "$f" failed
        st="failed (usage limit; it may have left half-done changes: check, then suit dispatch release $holdkey --requeue)"
        holdplan="$f"
      elif (($(grep -c 'usage limit: back in line' "$log" || true) >= 2)); then
        suit_plan_set_status "$f" failed
        st="failed (usage limit a third time)"
        holdplan="$f"
      else
        suit_plan_requeue "$f"
        suit_plan_read "$f"
        st="$PLAN_status (usage limit: back in line)"
      fi
    elif [[ -n $budget ]] && awk -v c="$cost" -v b="$budget" 'BEGIN { exit !(c >= b) }'; then
      # Stopped by its own budget: (the agent ended the run there). The agent works fine.
      suit_plan_set_status "$f" failed
      st="failed (plan budget of \$$budget used up: it cost \$$cost)"
      outcome=""
    else
      outcome=nostatus
      suit_plan_set_status "$f" failed
      st="failed (the agent did not set a status)"
      # Unknown why: keep the agent's last event in sight (a limit or error suit does not know yet).
      last="$(tail -c "+$((off + 1))" -- "$log" | grep '^{' | tail -n 1 | cut -c 1-400 || true)"
      if [[ -n $last ]]; then echo "$(date '+%F %T') $id: the agent's last event: $last" | tee -a "$log"; fi
      note="failed: the agent ended without setting a status.${last:+ Its last event: \`${last:0:300}\`.}"
    fi
    # The agent left it in-progress, so suit ended it: say why in the plan, for whoever retries it.
    note="${note:-$st}"
    suit_plan_note "$f" "${note%.}. See: suit plan log $id"
  elif [[ -n $limit ]]; then
    outcome=limit # it finished, but the next plan would be refused
  fi
  rm -f -- "$logs/$id.stop"
  if [[ -n $outcome ]]; then
    # A limit hold lists only the plans that became failed; a failure counts this plan.
    [[ $outcome == limit ]] || holdplan="$f"
    while IFS= read -r line; do
      echo "$(date '+%F %T') $id: $line" | tee -a "$log"
    done < <(suit_hold_after_run "$holdkey" "$outcome" "$holdplan" "$ltype" "$reset")
  fi
  # Usage windows the agent reported: kept for `suit dispatch status`, and a window at
  # SUIT_LIMIT_PAUSE_AT holds the agent before the wall (not after a refusal: held already).
  windows="$(grep '^window ' <<<"$usage" || true)"
  if [[ -n $windows ]]; then
    while IFS= read -r line; do
      echo "$(date '+%F %T') $id: $line" | tee -a "$log"
    done < <(suit_hold_usage "$holdkey" "$agent" "$id" "$([[ $outcome == limit ]] && echo 0 || echo 1)" "$windows" 2>&1)
  fi
  # What the run cost: into spend.log, and a SUIT_DAILY_BUDGET_* reached holds until midnight.
  if [[ -n $costs ]]; then
    while IFS= read -r line; do
      echo "$(date '+%F %T') $id: $line" | tee -a "$log"
    done < <(suit_hold_spend "$holdkey" "$(basename "$(dirname "$plans")")/$id" "$costs")
  fi
  echo "$(date '+%F %T') $id: finished, exit $rc, status ${st:-unknown}" | tee -a "$log"
  return "$rc"
}

# suit plan [-C dir] <subcommand> ...
suit_plan() {
  local dir="" sub plans root
  if [[ ${1:-} == -C ]]; then
    (($# >= 2)) || {
      echo "suit plan: -C needs a directory" >&2
      return 2
    }
    dir="$2"
    shift 2
  fi
  sub="${1:-ls}"
  (($#)) && shift
  case "$sub" in
    ls | list) suit_plan_ls ${dir:+"$dir"} "$@" ;;
    auto-approve)
      plans="$(suit_plan_dir_of "$dir")" || return 1
      suit_plan_auto_approve "$plans" "$@"
      ;;
    approve | review | archive | stop | log)
      plans="$(suit_plan_dir_of "$dir")" || return 1
      "suit_plan_$sub" "$plans" "$@"
      ;;
    run)
      plans="$(suit_plan_dir_of "$dir")" || return 1
      root="$(realpath -e -- "${dir:-${SUIT_DEFAULT_DIR:-.}}")"
      suit_plan_run "$root" "$plans" "$@"
      ;;
    *) suit_plan_ls ${dir:+"$dir"} "$sub" "$@" ;; # suit plan all, suit plan ~/proj queued
  esac
}

# suit_plan_ls [dir] [all|<status>]   plans that need you first; draft and done are hidden
# unless you ask for 'all' or that status.
suit_plan_ls() {
  local dir="" filter="" a plans f id st short n dep first note flag prio
  local w=2 cols=0 avail s sum="" hid="" Y="" R="" m nt ag bad
  local -A st_of=() mode_of=() net_of=() agent_of=() deps_of=() appr_of=() valid_of=() bad_of=() alive_of=() count=()
  local -a ids=() rows=()
  local datep='20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]-' # ids start with a date; hidden in the list
  local writers_on="" nwriting=0                     # writable plans in progress

  for a in "$@"; do
    if [[ $a == all ]] || suit_plan_is_status "$a"; then
      filter="$a"
    elif [[ -z $dir ]]; then
      dir="$a"
    else
      echo "usage: suit plan ls [dir] [all|<status>]" >&2
      return 2
    fi
  done
  plans="$(suit_plan_dir_of "$dir")" || return 1

  if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
    Y=$'\e[1;33m'
    R=$'\e[0m'
    cols="$(tput cols 2>/dev/null || echo 0)"
  fi

  # 1. Read every header first: a plan's note needs the status of the plans it depends on.
  for f in "$plans"/*.md; do
    suit_plan_file_ok "$f" || continue
    bad="$(suit_plan_check "$f")"
    suit_plan_read "$f"
    [[ -n $PLAN_status ]] || continue
    id="${f##*/}"
    id="${id%.md}"
    ids+=("$id")
    st_of[$id]="$PLAN_status"
    mode_of[$id]="${PLAN_mode:-ro}"
    net_of[$id]="${PLAN_network:-model}"
    suit_plan_effective || true # the agent its role (as:) picks, if the plan names none
    agent_of[$id]="$PLAN_EFF_agent"
    deps_of[$id]="$PLAN_depends_on"
    bad_of[$id]="${bad%%$'\n'*}" # first problem only
    appr_of[$id]=0
    if suit_plan_needs_approval; then appr_of[$id]=1; fi
    alive_of[$id]=1
    if [[ $PLAN_status == in-progress ]] && command -v "$SUIT_ENGINE" >/dev/null 2>&1 &&
      ! suit_plan_alive "$id"; then
      alive_of[$id]=0
    fi
    valid_of[$id]=0
    if [[ $PLAN_status == approved ]] && suit_plan_approved "$plans" "$f"; then valid_of[$id]=1; fi
    count[$PLAN_status]=$((${count[$PLAN_status]:-0} + 1))
    if [[ $PLAN_status == in-progress && ${PLAN_mode:-ro} == rw ]]; then # writable plans running now
      # shellcheck disable=SC2295  # $datep is a pattern on purpose: strip a leading date
      writers_on+="${writers_on:+, }${id#$datep}"
      nwriting=$((nwriting + 1))
    fi
  done

  # 2. One row per plan: "priority|status|mode|net|agent|id|note|highlight"
  for id in "${ids[@]}"; do
    st="${st_of[$id]}"
    case "$filter" in
      "") [[ $st == draft || $st == "done" ]] && continue ;;
      all) ;;
      *) [[ $st == "$filter" ]] || continue ;;
    esac
    # shellcheck disable=SC2295  # $datep is a pattern on purpose: strip a leading date
    short="${id#$datep}"
    ((${#short} > w)) && w=${#short}

    n=0
    first="" # dependencies that are not done yet
    for dep in ${deps_of[$id]//[\[\],]/ }; do
      [[ ${st_of[$dep]:-} == "done" ]] && continue
      [[ -z ${st_of[$dep]:-} && "$(suit_plan_dep_status "$plans" "$dep")" == "done" ]] && continue
      n=$((n + 1))
      # shellcheck disable=SC2295  # as above
      ((n <= 3)) && first+="${first:+, }${dep#$datep}"
    done

    flag=0
    note=""
    case "$st" in
      queued)
        if ((appr_of[$id])); then
          prio=0
          flag=1
          note="NEEDS APPROVAL: suit plan approve $short"
        else
          prio=3
          note="runs automatically (read-only, no internet)"
        fi
        ;;
      in-progress)
        prio=1
        note="running"
        if ((! alive_of[$id])); then
          flag=1
          note="interrupted? no container running (the dispatcher will set it to failed)"
        fi
        ;;
      approved)
        if ((valid_of[$id])); then
          prio=2
          note="approved, waiting for the dispatcher"
          if [[ ${mode_of[$id]} == rw ]] && ((nwriting >= $(suit_plan_writers))); then
            note="approved; waits while $writers_on writes to this project (SUIT_PLAN_WRITERS)"
          fi
        else
          prio=0
          flag=1
          note="CHANGED AFTER APPROVAL (or never approved): suit plan review $short"
        fi
        ;;
      failed)
        prio=4
        note="see the log and the plan's Results"
        ;;
      blocked)
        prio=5
        note="see the plan's Results and its log"
        ;;
      draft)
        prio=6
        note="draft, not requested"
        ;;
      done) prio=7 ;;
      *)
        prio=8
        note="unknown status"
        ;;
    esac
    if [[ -n ${bad_of[$id]} && $st != "done" ]]; then
      prio=0
      flag=1
      note="INVALID: ${bad_of[$id]}"
    fi
    if [[ $st != "done" ]] && ((n)); then
      note+="${note:+; }waiting on $first"
      ((n > 3)) && note+=" +$((n - 3)) more"
    fi
    rows+=("$prio|$st|${mode_of[$id]}|${net_of[$id]}|${agent_of[$id]}|$short|$note|$flag")
  done

  # 3. Print: a summary line, then the rows by priority, then what was hidden.
  for s in "${SUIT_PLAN_STATUSES[@]}"; do
    if [[ -n ${count[$s]:-} ]]; then sum+="$s ${count[$s]}   "; fi
  done
  if [[ -z $sum ]]; then
    echo "no plans (folder: $plans)"
    return 0
  fi
  echo "${sum%   }"
  a="$(suit_plan_auto_state "$plans")"
  if [[ $a != off ]]; then echo "auto-approve: $a: writable plans (network model) are approved for you (suit plan auto-approve off)"; fi

  if ((${#rows[@]})); then
    ((w > 36)) && w=36
    printf '%-12s %-4s %-5s %-8s %-*s  %s\n' STATUS MODE NET AGENT "$w" ID NOTE
    while IFS='|' read -r prio st m nt ag short note flag; do
      avail=$((cols - 12 - 1 - 4 - 1 - 5 - 1 - 8 - 1 - w - 2))
      if ((avail > 10 && ${#note} > avail)); then note="${note:0:avail-1}…"; fi
      if ((flag)); then note="$Y$note$R"; fi
      printf '%-12s %-4s %-5s %-8s %-*.*s  %s\n' "$st" "$m" "$nt" "$ag" "$w" "$w" "$short" "$note"
    done < <(printf '%s\n' "${rows[@]}" | sort -t'|' -k1,1n -k6,6)
  fi

  if [[ -z $filter ]]; then
    for s in draft "done"; do
      if ((${count[$s]:-0})); then hid+="${count[$s]} $s, "; fi
    done
    if [[ -n $hid ]]; then echo "(hidden: ${hid%, }; see: suit plan ls all)"; fi
  fi
  return 0
}

# suit_plan_archive_dir PLANS   prints plans/archive, creating it. Refuses a symlink there:
# an agent could plant one pointing at your files, and suit would move plans into them.
suit_plan_archive_dir() {
  local a="$1/archive"
  if [[ -L $a || (-e $a && ! -d $a) ]]; then
    echo "suit plan: $a is not a plain folder; not archiving" >&2
    return 1
  fi
  mkdir -p "$a"
  printf '%s\n' "$a"
}

# suit_plan_archive PLANS [days]   moves done plans not changed for DAYS (default
# SUIT_PLAN_ARCHIVE_DAYS, else 14; 0 = all done plans) into plans/archive/ and forgets their
# approvals. They still count as done for depends_on. Undo: move a file back.
suit_plan_archive() {
  local logs
  logs="$(dirname "$1")/logs"
  local plans="$1" days="${2:-${SUIT_PLAN_ARCHIVE_DAYS:-14}}" arch ad f g id cutoff moved=0
  [[ $days =~ ^[0-9]+$ ]] || {
    echo "usage: suit plan archive [days]" >&2
    return 2
  }
  arch="$(suit_plan_archive_dir "$plans")" || return 1
  ad="$(suit_plan_approvals_dir "$plans")"
  cutoff=$(($(date +%s) - days * 86400))
  for f in "$plans"/*.md; do
    suit_plan_file_ok "$f" || continue
    suit_plan_read "$f"
    [[ $PLAN_status == "done" ]] || continue
    (($(stat -c %Y -- "$f") <= cutoff)) || continue # %Y: last change, in seconds
    id="${f##*/}"
    id="${id%.md}"
    if [[ -e $arch/$id.md ]]; then
      echo "suit plan: $id is already in the archive; left in place" >&2
      continue
    fi
    mv -- "$f" "$arch/$id.md"
    rm -f -- "$ad/$id"
    for g in "$logs/$id.log" "$logs/$id.build.log"; do # its logs go along
      [[ -f $g ]] || continue
      mkdir -p "$logs/archive"
      mv -- "$g" "$logs/archive/${g##*/}"
    done
    echo "archived $id"
    moved=$((moved + 1))
  done
  echo "$moved plan(s) archived (done, unchanged for $days days or more) into $arch"
}

# suit_have_jq   succeeds if jq is installed on this host (suit plan log needs it to be readable)
suit_have_jq() { command -v jq >/dev/null 2>&1; }

# suit_plan_log PLANS <id> [--full] [-n N] [-f]   shows what a plan's agent did: commands, files
# read and changed, errors, its answer and the cost. Plan runs log the agent's events as JSON
# lines; plan-log.jq turns them into readable lines. --full: whole tool outputs instead of 3
# lines. -n N: only the last N lines (for watch). -f: then keep showing new lines as the log
# grows, until Ctrl-C. Works for archived plans too. Without jq it shows the raw log.
suit_plan_log() {
  local plans="$1" f="" id log full=0 logs a last="" follow=0 size
  local usage="usage: suit plan log <id> [--full] [-n N] [-f]"
  shift
  local -a rest=() show=()
  while (($#)); do
    case "$1" in
      --full) full=1 ;;
      -f | --follow) follow=1 ;;
      -n | --lines)
        [[ ${2:-} =~ ^[0-9]+$ ]] || { echo "$usage (-n needs a number)" >&2; return 2; }
        last="$2"
        shift
        ;;
      *) rest+=("$1") ;;
    esac
    shift
  done
  ((${#rest[@]} == 1)) || { echo "$usage" >&2; return 2; }
  logs="$(dirname "$plans")/logs"
  if f="$(suit_plan_resolve "$plans" "${rest[0]}" 2>/dev/null)"; then
    id="${f##*/}"
    id="${id%.md}"
    log="$logs/$id.log"
  elif [[ -f $logs/archive/${rest[0]%.md}.log ]]; then # an archived plan: give its whole id
    log="$logs/archive/${rest[0]%.md}.log"
  else
    suit_plan_resolve "$plans" "${rest[0]}" >/dev/null # says why
    return 1
  fi
  [[ -f $log ]] || { echo "suit plan: no log yet for ${log##*/}: the plan has not run" >&2; return 1; }
  # show: what turns log lines into what you read (jq, or nothing without it).
  # --unbuffered: each line is printed as soon as it is read (for -f).
  if suit_have_jq; then
    show=(jq --unbuffered -Rr --argjson full "$full" -f "$SUIT_LIB/plan-log.jq")
  else
    echo "(raw log: install jq to read it easily: sudo pacman -S jq)" >&2
    show=(cat)
  fi
  # The log as it is now (its last N readable lines with -n)...
  size="$(stat -c %s -- "$log")"
  if [[ -n $last ]]; then
    head -c "$size" -- "$log" | "${show[@]}" | tail -n "$last"
  else
    head -c "$size" -- "$log" | "${show[@]}"
  fi
  # Still running: say how long the log has been quiet. A model writing a long answer logs
  # nothing until it is done, so minutes of silence can be normal (suit dispatch status shows
  # whether its container is alive).
  if ((! follow)) && [[ -n $f ]]; then
    suit_plan_read "$f"
    if [[ $PLAN_status == in-progress ]]; then
      echo "… still running: the log last changed $(suit_dispatch_ago $(($(date +%s) - $(stat -c %Y -- "$log")))) ago"
    fi
  fi
  ((follow)) || return 0
  # ...then what is written after that byte (none twice, none missed), until Ctrl-C.
  # tail -F keeps going if the file is replaced (archived and written again); --pid=$$: it ends
  # with this suit process, however that ends ($$ is the shell's own pid).
  tail -c "+$((size + 1))" -F --pid=$$ -- "$log" 2>/dev/null | "${show[@]}"
}
