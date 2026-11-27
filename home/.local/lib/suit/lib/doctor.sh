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
    *) echo "usage: suit doctor [--deep]" >&2; return 2 ;;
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
    [[ "$rootless" == true ]] && suit_ok "podman is rootless" || suit_bad "podman is not running rootless (got '${rootless:-unknown}')"

    graph="$(engine info --format '{{.Store.GraphRoot}}' 2>/dev/null || true)"
    [[ "$graph" == "$SUIT_STORE" ]] &&
      suit_ok "image store is $SUIT_STORE" ||
      suit_bad "image store is '${graph:-unknown}', expected $SUIT_STORE"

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
    [[ -d $d && -w $d ]] && suit_ok "writable: $d" || suit_bad "not writable: $d"
  done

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
  local img="$SUIT_IMAGE_PREFIX-base" tmp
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
    local code
    code="$("${run[@]}" "$img" curl -s -m 4 -o /dev/null -w '%{http_code}' "$SUIT_CHECK_URL" 2>/dev/null || true)"
    if [[ -z $code || $code == 000 ]]; then
      suit_warn "not reachable from a container: $SUIT_CHECK_URL"
    else
      suit_ok "reachable from a container: $SUIT_CHECK_URL (HTTP $code)"
    fi
  fi
}
