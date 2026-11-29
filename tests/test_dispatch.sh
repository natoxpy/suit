# shellcheck disable=SC2154  # OUT, RC and DISPATCH_RC are set by helpers in lib.sh, which sources this file
# suit dispatch: what it starts and when, its limits, stopping, pausing and its controls.
# The dispatcher looks every second here (fast_dispatch) and runs in its own process group.

# setup_project   a project with images built and a fast dispatcher; sets P and PL
setup_project() {
  P="$(project p)"
  PL="$(plans_of "$P")"
  build_images
  fast_dispatch
}

# ---------------------------------------------------------------- what starts

test_runs_queued_plans_in_dependency_order() {
  setup_project
  mkplan "$PL" b "depends_on=[a]"
  mkplan "$PL" a
  mkplan "$PL" idea status=draft
  start_dispatcher
  wait_until 15 has_status "$PL/b.md" "done"
  stop_dispatcher
  assert_eq done "$(status_of "$PL/a.md")" "a"
  assert_eq draft "$(status_of "$PL/idea.md")" "the draft"
  local log
  log="$(dispatch_log)"
  [[ $log == *"a: starting"*"b: starting"* ]] || fail "a should start before b:"$'\n'"$log"
}

test_writable_plan_waits_for_approval_then_runs() {
  setup_project
  mkplan "$PL" w mode=rw
  start_dispatcher
  sleep 2.5
  assert_eq queued "$(status_of "$PL/w.md")" "before approval"
  suit plan -C "$P" approve w >/dev/null
  wait_until 10 has_status "$PL/w.md" "done"
  stop_dispatcher
}

test_changed_approved_plan_is_reset_to_draft() {
  setup_project
  mkplan "$PL" w mode=rw
  suit plan -C "$P" approve w >/dev/null
  echo "sneaky extra step" >>"$PL/w.md"
  start_dispatcher
  wait_until 10 has_status "$PL/w.md" "draft"
  stop_dispatcher
  assert_contains "$(dispatch_log)" "w: changed after it was approved"
}

# ---------------------------------------------------------------- limits

test_daily_limit_stops_new_starts() {
  setup_project
  echo "SUIT_DISPATCH_DAILY=1" >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkplan "$PL" a
  mkplan "$PL" b
  start_dispatcher
  wait_until 10 grep -q "daily limit of 1 starts reached" "$T/dispatch.out"
  stop_dispatcher
  local done_count
  done_count="$(grep -l '^status: done' "$PL"/*.md | wc -l)"
  assert_eq 1 "$done_count" "plans run"
}

# running_count_is N   succeeds if N plans are in-progress. A function, so wait_until counts
# again on every try ("$(...)" in its arguments would be counted once, before it starts).
running_count_is() { (($(grep -l '^status: in-progress' "$PL"/*.md | wc -l) == $1)); }

test_two_at_once_but_one_writer_per_project() {
  setup_project
  echo "SUIT_DISPATCH_MAX=2" >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkplan "$PL" r1
  mkplan "$PL" w1 mode=rw
  mkplan "$PL" w2 mode=rw
  suit plan -C "$P" approve w1 >/dev/null
  suit plan -C "$P" approve w2 >/dev/null
  export FAKE_AGENT=slow:3
  start_dispatcher
  wait_until 10 has_status "$PL/r1.md" "in-progress"
  # Two run at once: the read-only plan and one writer; the other writer waits.
  wait_until 5 running_count_is 2
  if has_status "$PL/w1.md" in-progress && has_status "$PL/w2.md" in-progress; then
    fail "two writable plans ran at once on one project"
  fi
  wait_until 20 has_status "$PL/w2.md" "done"
  wait_until 20 has_status "$PL/w1.md" "done"
  stop_dispatcher
}

test_writers_setting_lets_writable_plans_run_side_by_side() {
  setup_project
  printf 'SUIT_DISPATCH_MAX=3\nSUIT_PLAN_WRITERS=2\n' >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkplan "$PL" w1 mode=rw
  mkplan "$PL" w2 mode=rw
  mkplan "$PL" w3 mode=rw
  suit plan -C "$P" approve w1 >/dev/null
  suit plan -C "$P" approve w2 >/dev/null
  suit plan -C "$P" approve w3 >/dev/null
  export FAKE_AGENT=slow:3
  start_dispatcher
  wait_until 10 running_count_is 2
  sleep 1
  running_count_is 2 || fail "two writers at once, not three"
  run suit plan -C "$P" ls
  assert_contains "$OUT" "writes to this project (SUIT_PLAN_WRITERS)"
  run suit dispatch status
  assert_contains "$OUT" "writers:    2 writable plans at once per project"
  assert_contains "$(cat "$T/dispatch.out")" "writable plans per project now: 2"
  wait_until 20 has_status "$PL/w1.md" "done"
  wait_until 20 has_status "$PL/w2.md" "done"
  wait_until 20 has_status "$PL/w3.md" "done"
  stop_dispatcher
}

test_limits_are_reread_from_suit_env() {
  setup_project
  start_dispatcher
  echo "SUIT_DISPATCH_MAX=3" >>"$XDG_CONFIG_HOME/suit/suit.env"
  wait_until 5 grep -q "limits now: 3 at a time" "$T/dispatch.out"
  echo "SUIT_DISPATCH_MAX=lots" >>"$XDG_CONFIG_HOME/suit/suit.env"
  wait_until 5 grep -q "must be whole numbers; keeping 3" "$T/dispatch.out"
  sleep 2
  assert_eq 1 "$(grep -c "must be whole numbers" "$T/dispatch.out")" "times the bad value was logged"
  stop_dispatcher
}

# ---------------------------------------------------------------- stopping

test_sigterm_drains_running_plans_then_exits() {
  setup_project
  mkplan "$PL" a
  mkplan "$PL" b
  export FAKE_AGENT=slow:2
  start_dispatcher
  wait_until 10 has_status "$PL/a.md" "in-progress"
  stop_dispatcher
  assert_eq 0 "$DISPATCH_RC" "dispatcher exit code"
  assert_eq done "$(status_of "$PL/a.md")" "the running plan"
  assert_eq queued "$(status_of "$PL/b.md")" "the plan not started yet"
  assert_contains "$(dispatch_log)" "stopping: no new plans start"
  [[ ! -e $XDG_DATA_HOME/suit/guard/dispatch/pid ]] || fail "pid file left behind"
}

test_only_one_dispatcher() {
  setup_project
  start_dispatcher
  run suit dispatch
  assert_rc 75
  assert_contains "$OUT" "a dispatcher is already running"
  stop_dispatcher
}

test_stop_now_also_stops_running_plans() {
  setup_project
  mkplan "$PL" a
  export FAKE_AGENT=slow:20
  start_dispatcher
  wait_until 10 test -e "$FAKE_DIR/alive/suit-plan-a"
  run suit dispatch stop --now
  assert_contains "$OUT" "stopped plan a"
  wait "$DISPATCHER" || true
  DISPATCHER=""
  assert_eq failed "$(status_of "$PL/a.md")" "status"
  assert_contains "$(dispatch_log)" "status failed (stopped by user)"
}

test_reconciles_dead_runs_at_startup() {
  setup_project
  mkplan "$PL" dead status=in-progress
  touch -d '5 minutes ago' "$PL/dead.md"
  start_dispatcher
  wait_until 5 has_status "$PL/dead.md" "failed"
  stop_dispatcher
  assert_contains "$(dispatch_log)" "dead: interrupted (no container found)"
}

# ---------------------------------------------------------------- pause and status

test_pause_and_resume() {
  setup_project
  suit dispatch pause >/dev/null
  mkplan "$PL" a
  start_dispatcher
  sleep 2.5
  assert_eq queued "$(status_of "$PL/a.md")" "while paused"
  assert_contains "$(suit dispatch status)" "dispatcher: paused"
  suit dispatch resume >/dev/null
  wait_until 10 has_status "$PL/a.md" "done"
  stop_dispatcher
}

test_status_lists_running_and_approval_plans() {
  setup_project
  mkplan "$PL" slow
  mkplan "$PL" w mode=rw
  export FAKE_AGENT=slow:10
  start_dispatcher
  wait_until 10 test -e "$FAKE_DIR/alive/suit-plan-slow"
  run suit dispatch status
  assert_contains "$OUT" "dispatcher: running"
  assert_contains "$OUT" "running:    1"
  assert_contains "$OUT" "slow"
  assert_contains "$OUT" "approval:   1 plan(s) need you"
  assert_contains "$OUT" "review w"
  suit dispatch stop --now >/dev/null
  wait "$DISPATCHER" || true
  DISPATCHER=""
}

test_status_when_not_running() {
  run suit dispatch status
  assert_rc 0
  assert_contains "$OUT" "dispatcher: not running"
  assert_contains "$OUT" "limits:     1 at a time, 250 starts per day"
}

test_dispatcher_auto_approves_and_runs_writable_plans() {
  setup_project
  mkplan "$PL" w mode=rw
  mkplan "$PL" o mode=rw network=open
  suit plan -C "$P" auto-approve on --for 1h >/dev/null
  start_dispatcher
  wait_until 20 has_status "$PL/w.md" "done"
  assert_eq queued "$(status_of "$PL/o.md")" "network open still waits for you"
  assert_contains "$(cat "$T/dispatch.out")" "w: auto-approved"
  run suit dispatch status
  assert_contains "$OUT" "auto-approve: p (until"
  stop_dispatcher
}
