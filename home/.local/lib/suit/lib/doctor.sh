# doctor.sh: verify the host setup. Exit 0 only if every required check passes.
#   suit doctor           host checks
#   suit doctor --deep    also start containers and verify the isolation properties

# Result lines. They use the locals fail, ok_m and bad_m of suit_doctor, which bash
# makes visible to the functions it calls (dynamic scoping).
suit_ok() { printf '  %s %s\n' "$ok_m" "$1"; }
suit_bad() {
  printf '  %s %s\n' "$bad_m" "$1"
  fail=1
}
suit_warn() { printf '  warn %s\n' "$1"; } # does not fail the run

suit_doctor() {
  local fail=0 ok_m bad_m deep=0
  case "${1:-}" in
    "") ;;
    --deep) deep=1 ;;
    *)
      echo "usage: suit doctor [--deep]" >&2
      return 2
      ;;
  esac
  if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    ok_m=$'\e[32mok\e[0m  '
    bad_m=$'\e[31mFAIL\e[0m'
  else
    ok_m="ok  "
    bad_m="FAIL"
  fi

  echo "suit doctor"

  # Engine
  if command -v "$SUIT_ENGINE" >/dev/null 2>&1; then
    suit_ok "engine '$SUIT_ENGINE' found"
  else
    suit_bad "engine '$SUIT_ENGINE' not found (install it, or set SUIT_ENGINE in $SUIT_CONFIG/suit.env)"
    echo
    echo "doctor: stopping early, no engine."
    return 1
  fi

  if [[ "$SUIT_ENGINE" == podman ]]; then
    suit_engine_env
    local rootless graph
    rootless="$(engine info --format '{{.Host.Security.Rootless}}' 2>/dev/null || true)"
    if [[ "$rootless" == true ]]; then
      suit_ok "podman is rootless"
    else
      suit_bad "podman is not running rootless (got '${rootless:-unknown}')"
    fi

    graph="$(engine info --format '{{.Store.GraphRoot}}' 2>/dev/null || true)"
    if [[ "$graph" == "$SUIT_STORE" ]]; then
      suit_ok "image store is $SUIT_STORE"
    else
      suit_bad "image store is '${graph:-unknown}', expected $SUIT_STORE"
    fi

    if grep -q "^${USER:-$(id -un)}:" /etc/subuid 2>/dev/null && grep -q "^${USER:-$(id -un)}:" /etc/subgid 2>/dev/null; then
      suit_ok "subuid/subgid ranges present"
    else
      suit_bad "no subuid/subgid entry for this user (see host/README.md)"
    fi
  fi

  # Data folders
  suit_make_dirs
  local d
  for d in "$SUIT_DATA" "$SUIT_PROJECTS" "$SUIT_AGENTS" "$SUIT_GUARD"; do
    if [[ -d $d && -w $d ]]; then suit_ok "writable: $d"; else suit_bad "not writable: $d"; fi
  done

  suit_doctor_plans

  ((deep)) && suit_doctor_deep

  echo
  if ((fail)); then
    echo "doctor: problems found."
    return 1
  fi
  echo "doctor: all checks passed."
}

# Runs with the exact flags `suit run` uses (SUIT_HARDEN). Called by suit_doctor.
suit_doctor_deep() {
  local img="$SUIT_IMAGE_PREFIX-base" tmp code
  echo
  echo "container checks (image $img)"

  if ! engine image exists "$img" 2>/dev/null; then
    suit_bad "image $img not built (run: suit rebuild base)"
    return
  fi

  suit_harden_flags
  tmp="$(mktemp -d)"
  SUIT_CLEANUP+=("$tmp")
  local run=(engine run --rm "${SUIT_HARDEN[@]}")

  # 1. Files written to a writable mount belong to you, not to a stray uid.
  if "${run[@]}" -v "$tmp:/workspace:rw" "$img" sh -c 'echo hi > /workspace/probe' 2>/dev/null &&
    [[ "$(stat -c %u "$tmp/probe" 2>/dev/null)" == "$(id -u)" ]]; then
    suit_ok "writable mount: files are owned by you (uid $(id -u))"
  else
    suit_bad "writable mount: write failed or file owner is not uid $(id -u)"
  fi

  # 2. A read-only mount really is read-only.
  if "${run[@]}" -v "$tmp:/workspace:ro" "$img" sh -c 'echo x > /workspace/ro-probe' >/dev/null 2>&1 ||
    [[ -e "$tmp/ro-probe" ]]; then
    suit_bad "read-only mount: the container was able to write"
  else
    suit_ok "read-only mount: writes are refused"
  fi

  # 3. No capabilities, no privilege escalation.
  if "${run[@]}" "$img" sh -c 'grep -Eq "^CapEff:[[:space:]]+0+$" /proc/self/status && grep -Eq "^NoNewPrivs:[[:space:]]+1$" /proc/self/status' 2>/dev/null; then
    suit_ok "all capabilities dropped, no-new-privileges set"
  else
    suit_bad "capabilities or no-new-privileges not as expected"
  fi

  # 4. Nothing from your host leaks in: not your home, not the engine's socket, no socket at all.
  #    Host values arrive as $1 and $2 (sh -c 'script' NAME ARG...), so no quoting can break.
  if "${run[@]}" "$img" sh -c '
      test ! -e "$1" &&
      test ! -S "/run/user/$2/podman/podman.sock" && test ! -S "/run/user/$2/docker.sock" &&
      test ! -S /run/podman/podman.sock && test ! -S /var/run/docker.sock &&
      test -z "$(find / \( -path /proc -o -path /sys \) -prune -o -type s -print 2>/dev/null | head -n 1)"
    ' sh "$HOME" "$(id -u)" 2>/dev/null; then
    suit_ok "host home and engine sockets are not visible"
  else
    suit_bad "host home or an engine socket is visible inside the container"
  fi

  # 5. Home is a writable scratch tmpfs.
  if "${run[@]}" "$img" sh -c 'touch "$HOME/probe"' 2>/dev/null; then
    suit_ok "container home is writable scratch"
  else
    suit_bad "container home is not writable"
  fi

  # 6. Optional: a host service you rely on (a local model server, say) is reachable from a container.
  #    Any HTTP answer counts, even 401 or 403: it proves the network path works.
  if [[ -n "${SUIT_CHECK_URL:-}" ]]; then
    code="$("${run[@]}" "$img" curl -s -m 4 -o /dev/null -w '%{http_code}' "$SUIT_CHECK_URL" 2>/dev/null || true)"
    if [[ -z $code || $code == 000 ]]; then
      suit_warn "not reachable from a container: $SUIT_CHECK_URL"
    else
      suit_ok "reachable from a container: $SUIT_CHECK_URL (HTTP $code)"
    fi
  fi

  # 7. Network mode 'none' really has no network.
  code="$("${run[@]}" --network=none "$img" curl -s -m 4 -o /dev/null -w '%{http_code}' https://example.com 2>/dev/null || true)"
  if [[ -z $code || $code == 000 ]]; then
    suit_ok "network mode 'none': no connection possible"
  else
    suit_bad "network mode 'none': a request got an answer (HTTP $code)"
  fi

  # 8. Overlay mounts (plan runs get the agent state this way): the container can write, the
  #    source folder does not change, and the writes land in the upper folder.
  local ov="$tmp/overlay"
  mkdir -p "$ov/lower" "$ov/upper" "$ov/work"
  echo original >"$ov/lower/file"
  if "${run[@]}" -v "$ov/lower:/state:O,upperdir=$ov/upper,workdir=$ov/work" "$img" \
    sh -c 'echo changed > /state/file && echo new > /state/new' 2>/dev/null &&
    [[ "$(cat "$ov/lower/file")" == original && ! -e $ov/lower/new && -f $ov/upper/new ]]; then
    suit_ok "overlay mounts work (plan runs read the agent state; their writes are thrown away)"
  else
    suit_bad "overlay mounts do not work; plan runs need them for the agent state (see host/README.md)"
  fi

  suit_doctor_net "$tmp"
  suit_doctor_tools "$tmp"
}

# suit_doctor_curl IMAGE [curl args] URL   prints the HTTP status a model-mode container gets.
# 403 = refused by the proxy, 000 = no connection. For https the proxy answers the tunnel
# request (CONNECT), which curl reports separately as %{http_connect}, so that one wins if it is 403.
suit_doctor_curl() {
  local img="$1" out c h
  shift
  out="$(engine run --rm "${SUIT_HARDEN[@]}" "${SUIT_NET_FLAGS[@]}" "$img" \
    curl -s -m 8 -o /dev/null -w '%{http_connect} %{http_code}' "$@" 2>/dev/null || true)"
  read -r c h <<<"$out"
  if [[ $c == 403 ]]; then echo 403; else echo "${h:-000}"; fi
}

# suit_doctor_net DIR   checks network mode 'model' with a test proxy that allows only
# example.com (plus the host of SUIT_CHECK_URL, if set). DIR holds the allowed list.
suit_doctor_net() {
  local dir="$1" pimg="$SUIT_IMAGE_PREFIX-proxy" img="$SUIT_IMAGE_PREFIX-base" host="" code
  local -a run=()
  echo
  echo "network mode 'model' (image $pimg)"

  if ! engine image exists "$pimg" 2>/dev/null; then
    suit_bad "image $pimg not built (run: suit rebuild proxy)"
    return
  fi

  printf 'example.com\n' >"$dir/allowed-hosts"
  if [[ -n "${SUIT_CHECK_URL:-}" ]]; then
    host="${SUIT_CHECK_URL#*://}" # drop the scheme:    http://h:8080/v1 -> h:8080/v1
    host="${host%%[/:]*}"         # drop port and path: h:8080/v1 -> h
    printf '%s\n' "$host" >>"$dir/allowed-hosts"
  fi

  if ! suit_net_proxy "$dir"; then
    suit_bad "the proxy container did not start"
    return
  fi
  run=(suit_doctor_curl "$img")

  # a. An allowed host answers through the proxy.
  code="$("${run[@]}" https://example.com 2>/dev/null || true)"
  case "$code" in
    403) suit_bad "allowed host example.com was refused by the proxy (check FilterType in tinyproxy.conf)" ;;
    000 | "") suit_warn "no answer from example.com through the proxy (is the host online?)" ;;
    *) suit_ok "allowed host gets through the proxy (example.com, HTTP $code)" ;;
  esac

  # b. Any other host is refused. 403 is the proxy's refusal; 000 means no connection at all.
  code="$("${run[@]}" https://example.org 2>/dev/null || true)"
  case "$code" in
    403 | 000 | "") suit_ok "other hosts are refused (example.org)" ;;
    *) suit_bad "example.org got through the proxy (HTTP $code)" ;;
  esac

  # c. Going around the proxy goes nowhere, even to an allowed host.
  code="$("${run[@]}" --noproxy '*' https://example.com 2>/dev/null || true)"
  if [[ -z $code || $code == 000 ]]; then
    suit_ok "no way around the proxy (direct connection fails)"
  else
    suit_bad "a direct connection got an answer without the proxy (HTTP $code)"
  fi

  # d. Your host service: reachable through the proxy, not directly.
  if [[ -n $host ]]; then
    code="$("${run[@]}" "$SUIT_CHECK_URL" 2>/dev/null || true)"
    if [[ -z $code || $code == 000 || $code == 403 ]]; then
      suit_warn "not reachable through the proxy: $SUIT_CHECK_URL (HTTP ${code:-000})"
    else
      suit_ok "reachable through the proxy: $SUIT_CHECK_URL (HTTP $code)"
    fi
    code="$("${run[@]}" --noproxy '*' "$SUIT_CHECK_URL" 2>/dev/null || true)"
    if [[ -z $code || $code == 000 ]]; then
      suit_ok "$host is not reachable directly"
    else
      suit_bad "$host answered without the proxy (HTTP $code)"
    fi
  fi
}

# suit_doctor_plans   host checks for plans and the dispatcher (no containers)
suit_doctor_plans() {
  local t perm rf root key plans f id n_bad=0 n_stuck=0 n_link=0 n_orph=0 n_role=0 a now hkey hst huntil hreason _
  local -a gone=() moved=() orphans=()
  local -A info=() seen=()
  echo
  echo "plans and dispatcher"
  now="$(date +%s)"

  # Tools the plan code relies on.
  for t in flock awk sha256sum stat realpath; do
    command -v "$t" >/dev/null 2>&1 || suit_bad "missing tool: $t"
  done
  suit_have_jq || suit_warn "jq is not installed: suit plan log can only show raw JSON (sudo pacman -S jq)"
  for t in plan-wait plan-new; do
    [[ -x $SUIT_LIB/tools/$t ]] || suit_bad "$SUIT_LIB/tools/$t is missing or not executable"
  done

  # Approvals live in guard: other users should not even read it.
  perm="$(stat -c %a "$SUIT_GUARD")"
  if ((8#$perm & 8#077)); then
    suit_warn "$SUIT_GUARD is readable by other users (mode $perm). Fix: chmod 700 $SUIT_GUARD"
  else
    suit_ok "guard folder is private (mode $perm)"
  fi

  if engine image exists "$SUIT_IMAGE_PREFIX-proxy" 2>/dev/null; then
    suit_ok "proxy image built (network mode 'model')"
  else
    suit_bad "proxy image not built; network mode 'model' (the default) cannot start. Run: suit rebuild proxy"
  fi

  # Every project: its folder still there, and its plans in order.
  for rf in "$SUIT_PROJECTS"/*/root; do
    [[ -f $rf ]] || continue
    root="$(<"$rf")"
    key="${rf%/root}"
    key="${key##*/}"
    if [[ ! -d $root ]]; then
      gone+=("$root ($key)")
      continue
    fi
    if [[ "$(suit_project_key "$root")" != "$key" ]]; then
      moved+=("$root ($key)")
      continue
    fi
    plans="$SUIT_PROJECTS/$key/plans"
    a="$(suit_plan_auto_state "$plans")"
    if [[ $a != off ]]; then
      suit_warn "auto-approve is $a for $root: its writable plans run without your review (suit plan -C $root auto-approve off)"
    fi
    for f in "$plans"/*.md "$plans"/archive; do
      if [[ -L $f ]]; then n_link=$((n_link + 1)); fi
    done
    for f in "$plans"/*.md; do
      suit_plan_file_ok "$f" || continue
      id="${f##*/}"
      id="${id%.md}"
      if [[ -n "$(suit_plan_check "$f")" ]]; then n_bad=$((n_bad + 1)); fi
      suit_plan_read "$f"
      # shellcheck disable=SC2154  # PLAN_* are set by suit_plan_read (plan.sh)
      if [[ $PLAN_status == in-progress ]] && ((now - $(stat -c %Y -- "$f") >= 60)) && ! suit_plan_alive "$id"; then
        n_stuck=$((n_stuck + 1))
      fi
      # A role (as:) that does not exist or is broken: the plan will be blocked when it runs.
      if [[ $PLAN_status != "done" ]] && ! suit_plan_effective; then n_role=$((n_role + 1)); fi
    done
    for a in "$SUIT_GUARD/approvals/$key"/*; do
      [[ -f $a ]] || continue
      id="${a##*/}"
      if [[ ! -e $plans/$id.md && ! -e $plans/archive/$id.md ]]; then
        n_orph=$((n_orph + 1))
        orphans+=("$a")
      fi
    done
  done
  if ((${#gone[@]})); then
    suit_warn "${#gone[@]} project folder(s) no longer exist; their plans are left in $SUIT_PROJECTS: ${gone[*]}"
  fi
  if ((${#moved[@]})); then
    suit_warn "${#moved[@]} project(s) whose root file does not match their key: ${moved[*]}"
  fi
  ((n_bad == 0)) || suit_warn "$n_bad plan(s) with an invalid header (see: suit plan ls, INVALID)"
  ((n_role == 0)) || suit_warn "$n_role plan(s) whose as: names a missing or broken role (they will be blocked; see: suit list)"
  ((n_stuck == 0)) || suit_warn "$n_stuck plan(s) in-progress with no container (a dispatcher sets them to failed)"
  ((n_link == 0)) || suit_warn "$n_link symlink(s) in plans folders (ignored by suit; an agent may have planted them)"
  if ((n_orph)); then
    suit_warn "$n_orph approval(s) whose plan is gone (harmless; delete them with rm):"
    for a in "${orphans[@]}"; do printf '         %s\n' "$a"; done
  fi
  if ((${#gone[@]} + ${#moved[@]} + n_bad + n_stuck + n_link + n_orph + n_role == 0)); then
    suit_ok "projects and plans look consistent"
  fi

  # The dispatcher.
  if suit_dispatch_running; then
    suit_dispatch_read_info
    suit_ok "dispatcher ${info[state]:-running} (pid ${info[pid]:-?}, ${info[mode]:-?})"
  else
    suit_ok "dispatcher not running (start: suit dispatch start)"
  fi
  if [[ -e $SUIT_GUARD/dispatch/paused ]]; then suit_warn "dispatcher is paused (suit dispatch resume)"; fi
  # Holds (hold.sh): one note each; a file without a usable until= is never held, so say so.
  while IFS='|' read -r hkey hst huntil hreason _; do
    if [[ ! $huntil =~ ^[0-9]+$ ]]; then
      suit_warn "hold file for $hkey is damaged (no until=); delete it: suit dispatch release $hkey"
    elif [[ $hst == held ]]; then
      suit_warn "$hkey is held until $(suit_hold_time "$huntil") ($hreason): suit dispatch release $hkey"
    fi
  done < <(suit_hold_list)
  if ! [[ $SUIT_FAIL_HOLD_AFTER =~ ^[0-9]+$ && $SUIT_FAIL_HOLD_MINUTES =~ ^[1-9][0-9]*$ ]]; then
    suit_warn "suit.env: SUIT_FAIL_HOLD_AFTER and SUIT_FAIL_HOLD_MINUTES must be whole numbers (using 3 and 30)"
  fi
  while read -r t; do # SUIT_LIMIT_PAUSE_AT, or each agent's own; a bad global one is said once
    a="$(suit_hold_pause_at "$t" 2>&1 >/dev/null)" # 2>&1 >/dev/null: keep only the warning
    [[ -n $a && -z ${seen[$a]:-} ]] || continue
    seen[$a]=1
    suit_warn "suit.env: ${a#suit: }"
  done < <(suit_runners)
  while read -r t; do # roles (roles.sh): a broken one refuses suit --as and blocks its plans
    a="$(suit_role_check "$t")"
    [[ -z $a ]] || suit_warn "role $t ($(suit_role_file "$t")): ${a//$'\n'/; }"
  done < <(suit_role_names)
  if [[ ! ${SUIT_PLAN_WRITERS:-1} =~ ^[1-9][0-9]*$ ]]; then
    suit_warn "suit.env: SUIT_PLAN_WRITERS must be a whole number of 1 or more, not '$SUIT_PLAN_WRITERS' (1 is used)"
  elif ((SUIT_PLAN_WRITERS > 1)); then
    suit_warn "suit.env: SUIT_PLAN_WRITERS=$SUIT_PLAN_WRITERS: writable plans of one project run side by side and can overwrite each other's changes"
  fi
  case "$SUIT_PLAN_BUILD" in 0 | 1) ;; *) suit_warn "suit.env: SUIT_PLAN_BUILD must be 0 or 1, not '$SUIT_PLAN_BUILD' (anything but 1 blocks)" ;; esac
  while read -r t; do # daily budgets are dollars
    [[ ${!t} =~ ^[0-9]+(\.[0-9]+)?$ ]] || suit_warn "suit.env: $t must be dollars like 2.00, not '${!t}' (ignored)"
  done < <(compgen -v SUIT_DAILY_BUDGET_ || true)
  if command -v systemctl >/dev/null 2>&1 && systemctl --user cat suit-dispatch >/dev/null 2>&1; then
    suit_ok "service suit-dispatch: $(systemctl --user is-enabled suit-dispatch 2>/dev/null || true), $(systemctl --user is-active suit-dispatch 2>/dev/null || true)"
  else
    suit_warn "service suit-dispatch is not installed (./install.sh links it)"
  fi
  return 0
}

# suit_doctor_tools DIR   checks plan-new and plan-wait inside a container, mounted the way
# `suit run` mounts them (DIR is a temp folder standing in for a plans folder).
suit_doctor_tools() {
  local dir="$1/plans" img="$SUIT_IMAGE_PREFIX-base"
  echo
  echo "plan tools in a container"
  mkdir -p "$dir"
  if engine run --rm "${SUIT_HARDEN[@]}" --network=none \
    -v "$dir:/plans" -v "$SUIT_LIB/plans-template/_template.md:/plans/_template.md:ro" \
    -v "$SUIT_LIB/tools/plan-wait:/usr/local/bin/plan-wait:ro" \
    -v "$SUIT_LIB/tools/plan-new:/usr/local/bin/plan-new:ro" \
    "$img" sh -c 'p=$(plan-new doctor-check) && test -s "$p" && plan-wait --help >/dev/null' >/dev/null 2>&1 &&
    compgen -G "$dir/*-doctor-check.md" >/dev/null; then
    suit_ok "plan-new and plan-wait work (a test plan was written through /plans)"
  else
    suit_bad "plan-new or plan-wait failed inside a container"
  fi
}
