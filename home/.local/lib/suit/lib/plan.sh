# plan.sh: plans are markdown files with a small header, one task each, run by an agent.
#   suit plan [ls] [dir] [all|<status>]   list a project's plans
# A plan lives in $SUIT_PROJECTS/<project key>/plans/<id>.md. Files starting with _ are ignored.
# The format is in plans-template/_template.md.

# In the order `suit plan ls` sums them up.
SUIT_PLAN_STATUSES=(in-progress approved queued failed blocked draft done)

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
suit_plan_read() {
  local line k v seen=0
  PLAN_id="" PLAN_status="" PLAN_project="" PLAN_mode="" PLAN_network=""
  PLAN_agent="" PLAN_model="" PLAN_effort="" PLAN_capabilities="" PLAN_depends_on=""
  while IFS= read -r line; do
    if [[ $line == --- ]]; then
      (( ++seen >= 2 )) && break
      continue
    fi
    (( seen == 1 )) || continue
    [[ $line == *:* ]] || continue
    k="${line%%:*}"                      # "mode: ro  # x" -> "mode"
    v="${line#*:}"                       #                -> " ro  # x"
    v="${v%%[[:space:]]#*}"              # drop the comment -> " ro"
    v="${v#"${v%%[![:space:]]*}"}"       # trim leading spaces
    v="${v%"${v##*[![:space:]]}"}"       # trim trailing spaces
    case "$k" in
      id|status|project|mode|network|agent|model|effort|capabilities|depends_on)
        printf -v "PLAN_$k" '%s' "$v" ;;
    esac
  done < "$1"
}

# suit_plan_needs_approval   succeeds if the plan just read must be approved by you before it
# runs: it writes to the project, or it wants the open internet. Plans default to network
# 'model' whatever SUIT_NET says, so an unattended plan never gets the internet by accident.
suit_plan_needs_approval() {
  [[ ${PLAN_mode:-ro} == rw || ${PLAN_network:-model} == open ]]
}

# suit plan ...
suit_plan() {
  case "${1:-ls}" in
    ls|list) shift || true; suit_plan_ls "$@" ;;
    approve|review|run) echo "suit plan: '$1' is not implemented yet." >&2; return 64 ;;
    *) suit_plan_ls "$@" ;;              # suit plan all, suit plan ~/proj queued
  esac
}

# suit_plan_ls [dir] [all|<status>]   plans that need you first; draft and done are hidden
# unless you ask for 'all' or that status.
suit_plan_ls() {
  local dir="" filter="" a real plans f id st short n dep first note flag prio
  local w=2 cols=0 avail s sum="" hid="" Y="" R="" m nt ag
  local -A st_of=() mode_of=() net_of=() agent_of=() deps_of=() appr_of=() count=()
  local -a ids=() rows=()
  local datep='20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]-'   # ids start with a date; hidden in the list

  for a in "$@"; do
    if [[ $a == all ]] || suit_plan_is_status "$a"; then
      filter="$a"
    elif [[ -z $dir ]]; then
      dir="$a"
    else
      echo "usage: suit plan ls [dir] [all|<status>]" >&2; return 2
    fi
  done
  dir="${dir:-${SUIT_DEFAULT_DIR:-.}}"
  real="$(realpath -e -- "$dir" 2>/dev/null)" && [[ -d $real ]] ||
    { echo "suit plan: '$dir' is not a directory" >&2; return 1; }
  plans="$(suit_plans_dir "$real")"

  if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
    Y=$'\e[1;33m'; R=$'\e[0m'
    cols="$(tput cols 2>/dev/null || echo 0)"
  fi

  # 1. Read every header first: a plan's note needs the status of the plans it depends on.
  for f in "$plans"/*.md; do
    [[ -f $f && ${f##*/} != _* ]] || continue
    suit_plan_read "$f"
    [[ -n $PLAN_status ]] || continue
    id="${f##*/}"; id="${id%.md}"
    ids+=("$id")
    st_of[$id]="$PLAN_status"
    mode_of[$id]="${PLAN_mode:-ro}"
    net_of[$id]="${PLAN_network:-model}"
    agent_of[$id]="${PLAN_agent:-$SUIT_RUNNER}"
    deps_of[$id]="$PLAN_depends_on"
    appr_of[$id]=0
    if suit_plan_needs_approval; then appr_of[$id]=1; fi
    count[$PLAN_status]=$(( ${count[$PLAN_status]:-0} + 1 ))
  done

  # 2. One row per plan: "priority|status|mode|net|agent|id|note|highlight"
  for id in "${ids[@]}"; do
    st="${st_of[$id]}"
    case "$filter" in
      "")  [[ $st == draft || $st == done ]] && continue ;;
      all) ;;
      *)   [[ $st == "$filter" ]] || continue ;;
    esac
    short="${id#$datep}"
    (( ${#short} > w )) && w=${#short}

    n=0; first=""                        # dependencies that are not done yet
    for dep in ${deps_of[$id]//[\[\],]/ }; do
      [[ ${st_of[$dep]:-} == done ]] && continue
      n=$(( n + 1 ))
      (( n <= 3 )) && first+="${first:+, }${dep#$datep}"
    done

    flag=0; note=""
    case "$st" in
      queued)
        if (( appr_of[$id] )); then
          prio=0; flag=1; note="NEEDS APPROVAL: suit plan approve $short"
        else
          prio=3; note="runs automatically (read-only, no internet)"
        fi ;;
      in-progress) prio=1; note="running" ;;
      approved)    prio=2; note="approved, waiting for the dispatcher" ;;
      failed)      prio=4; note="see the log and the plan's Results" ;;
      blocked)     prio=5; note="see the plan's Results" ;;
      draft)       prio=6; note="draft, not requested" ;;
      done)        prio=7 ;;
      *)           prio=8; note="unknown status" ;;
    esac
    if [[ $st != done ]] && (( n )); then
      note+="${note:+; }waiting on $first"
      (( n > 3 )) && note+=" +$(( n - 3 )) more"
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

  if (( ${#rows[@]} )); then
    (( w > 36 )) && w=36
    printf '%-12s %-4s %-5s %-8s %-*s  %s\n' STATUS MODE NET AGENT "$w" ID NOTE
    while IFS='|' read -r prio st m nt ag short note flag; do
      avail=$(( cols - 12 - 1 - 4 - 1 - 5 - 1 - 8 - 1 - w - 2 ))
      if (( avail > 10 && ${#note} > avail )); then note="${note:0:avail-1}…"; fi
      if (( flag )); then note="$Y$note$R"; fi
      printf '%-12s %-4s %-5s %-8s %-*.*s  %s\n' "$st" "$m" "$nt" "$ag" "$w" "$w" "$short" "$note"
    done < <(printf '%s\n' "${rows[@]}" | sort -t'|' -k1,1n -k6,6)
  fi

  if [[ -z $filter ]]; then
    for s in draft done; do
      if (( ${count[$s]:-0} )); then hid+="${count[$s]} $s, "; fi
    done
    if [[ -n $hid ]]; then echo "(hidden: ${hid%, }; see: suit plan ls all)"; fi
  fi
  return 0
}
