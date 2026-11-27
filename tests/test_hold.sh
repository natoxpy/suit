# shellcheck disable=SC2154  # OUT, RC and DISPATCH_RC are set by helpers in lib.sh, which sources this file
# Holds (hold.sh): an agent refused by a usage limit, or failing plan after plan, is held so the
# dispatcher stops starting its plans. tests/fixtures/claude-limit-plan.jsonl is hand-made (no
# real limit hit was logged yet): claude refused, its 5-hour window resetting in the year 2100.

FIX="$TESTS/fixtures"

# setup_project   a project with images built; sets P, PL and H (the hold folder)
setup_project() {
  P="$(project p)"
  PL="$(plans_of "$P")"
  H="$XDG_DATA_HOME/suit/guard/dispatch/hold"
  build_images
}

# limit_run ID   runs plan ID while claude is refused by its usage limit (sets OUT and RC)
limit_run() { run env FAKE_AGENT=none FAKE_EVENTS="$FIX/claude-limit-plan.jsonl" "$SUIT" plan -C "$P" run "$1"; }

# fail_run ID   runs plan ID with an agent that ends without setting a status
fail_run() { run env FAKE_AGENT=none "$SUIT" plan -C "$P" run "$1"; }

# ---------------------------------------------------------------- claude's log

test_claude_runner_finds_refusals_in_its_log() {
  load_suit
  suit_load_runner claude
  local out
  out="$(runner_usage <<'EOF'
{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1,"overageStatus":"rejected","unifiedWindows":{"five_hour":{"utilization":0.63,"resetsAt":1,"status":"allowed"}}}}
{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}
{"type":"assistant","message":{"content":[{"type":"text","text":"\"status\":\"rejected\""}]}}
{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":222,"rateLimitType":"five_hour"}}
{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":0.5,"resetsAt":1},"seven_day":{"utilization":1.0,"resetsAt":333}}}}
EOF
)"
  assert_eq "rejected five_hour 222"$'\n'"rejected seven_day 333" "$out" "refusals (overageStatus, other events and windows below 1 are not)"
}

# ---------------------------------------------------------------- usage limits

test_limit_puts_a_read_only_plan_back_and_holds_claude() {
  setup_project
  mkplan "$PL" a agent=claude
  limit_run a
  assert_contains "$OUT" "status queued (usage limit: back in line)"
  assert_contains "$OUT" "claude is held until"
  assert_eq queued "$(status_of "$PL/a.md")" "status"
  assert_file_has "$H/claude" "until=4102444800"
  assert_file_has "$H/claude" "kind=limit"
  # Held: the plan does not start, and nothing changes.
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "claude is held until"
  assert_contains "$OUT" "suit dispatch release claude"
  assert_eq queued "$(status_of "$PL/a.md")" "status while held"
  # Other agents are not held.
  mkplan "$PL" o
  run suit plan -C "$P" run o
  assert_rc 0
}

test_limit_fails_a_writable_plan_and_requeue_brings_it_back_approved() {
  setup_project
  mkplan "$PL" w agent=claude mode=rw
  suit plan -C "$P" approve w >/dev/null
  limit_run w
  assert_contains "$OUT" "failed (usage limit; it may have left half-done changes"
  assert_eq failed "$(status_of "$PL/w.md")" "status"
  assert_file_has "$H/claude" "plans=$PL/w.md"
  run suit dispatch release claude --requeue
  assert_rc 0
  assert_contains "$OUT" "requeued w.md"
  assert_eq approved "$(status_of "$PL/w.md")" "status after --requeue (approval still holds)"
  [[ ! -e $H/claude ]] || fail "the hold file should be gone"
}

test_third_limit_hit_fails_the_plan() {
  setup_project
  mkplan "$PL" a agent=claude
  limit_run a
  suit dispatch release claude >/dev/null
  limit_run a
  assert_eq queued "$(status_of "$PL/a.md")" "after two hits"
  suit dispatch release claude >/dev/null
  limit_run a
  assert_contains "$OUT" "failed (usage limit a third time)"
  assert_eq failed "$(status_of "$PL/a.md")" "after three hits"
}

test_unrecognized_ending_fails_and_keeps_the_last_event() {
  setup_project
  mkplan "$PL" a agent=claude
  run env FAKE_AGENT=none FAKE_EVENTS="$FIX/claude-plan.jsonl" "$SUIT" plan -C "$P" run a
  assert_contains "$OUT" "status failed (the agent did not set a status)"
  assert_contains "$OUT" 'the agent'"'"'s last event: {"type":"result"'
  [[ ! -e $H/claude ]] || fail "one failure must not hold claude"
}

# ---------------------------------------------------------------- failures in a row

test_three_failures_in_a_row_hold_that_provider_only() {
  setup_project
  mkplan "$PL" a model=paid/m
  mkplan "$PL" b model=paid/m
  mkplan "$PL" c model=paid/m
  mkplan "$PL" d model=paid/m
  mkplan "$PL" local model=local/q
  fail_run a
  fail_run b
  [[ ! -e $H/opencode+paid ]] || fail "two failures must not hold yet"
  fail_run c
  assert_contains "$OUT" "opencode/paid: 3 plans in a row ended without a status; held until"
  assert_file_has "$H/opencode+paid" "plans=$PL/a.md $PL/b.md $PL/c.md"
  assert_file_has "$H/opencode+paid" "minutes=30"
  run suit plan -C "$P" run d
  assert_rc 1
  assert_contains "$OUT" "opencode/paid is held"
  run suit plan -C "$P" run local
  assert_rc 0
}

test_a_good_run_resets_the_count() {
  setup_project
  mkplan "$PL" a
  mkplan "$PL" b
  mkplan "$PL" c
  mkplan "$PL" d
  fail_run a
  fail_run b
  suit plan -C "$P" run c >/dev/null
  fail_run d
  [[ ! -e $H/opencode ]] || fail "a done plan in between should reset the count"
}

test_failure_holds_can_be_turned_off() {
  setup_project
  echo "SUIT_FAIL_HOLD_AFTER=0" >>"$XDG_CONFIG_HOME/suit/suit.env"
  local i
  for i in 1 2 3 4; do
    mkplan "$PL" "p$i"
    fail_run "p$i"
  done
  [[ ! -e $H/opencode ]] || fail "SUIT_FAIL_HOLD_AFTER=0 should never hold"
}

test_failing_after_an_expired_hold_holds_again_twice_as_long() {
  setup_project
  mkdir -p "$H"
  printf 'key=opencode\nkind=failures\nuntil=%s\nminutes=30\nreason=3 plans failed in a row\nplans=%s\n' \
    $(($(date +%s) - 5)) "$PL/x.md" >"$H/opencode"
  mkplan "$PL" a
  fail_run a
  assert_contains "$OUT" "opencode failed again after its hold"
  assert_file_has "$H/opencode" "minutes=60"
  assert_file_has "$H/opencode" "plans=$PL/x.md $PL/a.md"
}

test_hold_doubles_up_to_eight_hours() {
  setup_project
  mkdir -p "$H"
  printf 'key=opencode\nkind=failures\nuntil=1\nminutes=300\nreason=r\nplans=\n' >"$H/opencode"
  mkplan "$PL" a
  fail_run a
  assert_file_has "$H/opencode" "minutes=480"
}

test_a_good_run_after_an_expired_hold_removes_it() {
  setup_project
  mkdir -p "$H"
  printf 'key=opencode\nkind=failures\nuntil=1\nminutes=30\nreason=r\nplans=\n' >"$H/opencode"
  mkplan "$PL" a
  run suit plan -C "$P" run a
  assert_rc 0
  [[ ! -e $H/opencode ]] || fail "the expired hold should be removed after a good run"
}

# ---------------------------------------------------------------- dispatcher, status, release

test_dispatcher_skips_a_held_agent_but_runs_others() {
  setup_project
  fast_dispatch
  mkdir -p "$H"
  printf 'key=claude\nkind=limit\nuntil=4102444800\nminutes=30\nreason=usage limit (five_hour)\nplans=\n' >"$H/claude"
  mkplan "$PL" c agent=claude
  mkplan "$PL" o
  start_dispatcher
  wait_until 10 has_status "$PL/o.md" "done"
  sleep 1.5
  stop_dispatcher
  assert_eq queued "$(status_of "$PL/c.md")" "the held agent's plan"
}

test_status_shows_holds_and_release_requeues() {
  setup_project
  mkplan "$PL" a
  mkplan "$PL" b
  mkplan "$PL" c
  fail_run a
  fail_run b
  fail_run c
  run suit dispatch status
  assert_contains "$OUT" "held:       opencode until"
  assert_contains "$OUT" "failed because of it: a b c"
  run suit doctor
  assert_contains "$OUT" "opencode is held until"
  run suit dispatch release opencode --requeue
  assert_rc 0
  assert_contains "$OUT" "3 plan(s) back to queued"
  assert_eq queued "$(status_of "$PL/b.md")" "status after --requeue"
  run suit dispatch release opencode
  assert_rc 1
  assert_contains "$OUT" "opencode is not held"
  run suit dispatch release
  assert_rc 2
}
