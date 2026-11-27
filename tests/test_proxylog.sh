# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# The proxy's log: one per run, refused hosts reported where you see them, a short history.
# Also: run folders left behind by a killed suit are swept.

setup_project() {
  P="$(project p)"
  PL="$(plans_of "$P")"
  build_images
  HIST="$XDG_DATA_HOME/suit/logs/proxy.log"
}

test_plan_log_names_refused_hosts() {
  setup_project
  mkplan "$PL" a
  FAKE_REFUSE="pypi.org example.org pypi.org" suit plan -C "$P" run a >/dev/null
  assert_file_has "$(dirname "$PL")/logs/a.log" \
    "suit: the proxy refused: example.org, pypi.org (add them to SUIT_NET_ALLOW"
}

test_session_shows_refused_hosts_at_the_end() {
  setup_project
  run env FAKE_REFUSE="example.org" "$SUIT" "$P"
  assert_contains "$OUT" "suit: the proxy refused: example.org"
}

test_nothing_refused_says_nothing() {
  setup_project
  run suit "$P"
  assert_not_contains "$OUT" "refused"
  [[ ! -e $HIST ]] || fail "a history entry without any refusal"
}

test_history_names_the_run_and_stays_short() {
  setup_project
  mkdir -p "${HIST%/*}"
  seq 1200 | sed 's/^/old line /' >"$HIST"
  mkplan "$PL" a
  FAKE_REFUSE="example.org" suit plan -C "$P" run a >/dev/null
  assert_eq 1000 "$(wc -l <"$HIST")" "history lines"
  assert_contains "$(tail -n 1 "$HIST")" "a (opencode, p) refused example.org"
}

test_open_network_has_no_proxy_log() {
  setup_project
  run env SUIT_NET=open FAKE_REFUSE="example.org" "$SUIT" "$P"
  assert_not_contains "$OUT" "refused"
}

test_claude_may_reach_platform_claude_com() {
  setup_project
  suit -a claude "$P" >/dev/null
  assert_file_has "$FAKE_DIR/instructions" "- platform.claude.com"
}

# ---------------------------------------------------------------- leftover run folders

test_sweep_removes_dead_leftovers_only() {
  setup_project
  local t="$XDG_DATA_HOME/suit/tmp"
  mkdir -p "$t/run.dead" "$t/run.live" "$t/run.young" "$t/mix.old" "$t/mix.new"
  touch "$t/run.dead/.lock" "$t/run.live/.lock"
  touch -d '1 hour ago' "$t/run.dead" "$t/run.live"
  touch -d '2 days ago' "$t/mix.old"
  flock "$t/run.live/.lock" sleep 5 & # a run that is still going holds its lock
  sleep 0.3
  SUIT_NET=open suit "$P" >/dev/null
  [[ ! -e $t/run.dead ]] || fail "a dead run folder was kept"
  [[ -d $t/run.live ]] || fail "a live run folder was removed"
  [[ -d $t/run.young ]] || fail "a young run folder was removed"
  [[ ! -e $t/mix.old ]] || fail "an old mix folder was kept"
  [[ -d $t/mix.new ]] || fail "a new mix folder was removed"
  kill %1 2>/dev/null || true
  wait
}
