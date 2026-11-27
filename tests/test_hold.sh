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
  assert_eq "rejected five_hour 222"$'\n'"rejected seven_day 333" "$(grep '^rejected' <<<"$out")" \
    "refusals (overageStatus, other events and windows below 1 are not)"
  assert_eq "window five_hour 0.63 1"$'\n'"window five_hour 0.5 1"$'\n'"window seven_day 1.0 333" \
    "$(grep '^window' <<<"$out")" "windows"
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

# ---------------------------------------------------------------- holding before the wall

# windows_file FILE NAME UTIL RESET [NAME UTIL RESET]   writes a claude event file with those windows
windows_file() {
  local f="$1" w=""
  shift
  while (($# >= 3)); do
    w="${w:+$w,}\"$1\":{\"utilization\":$2,\"resetsAt\":$3,\"status\":\"allowed\"}"
    shift 3
  done
  printf '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{%s}}}\n' "$w" >"$f"
}

# near_run ID [EVENTS]   runs claude plan ID (it ends done) with these events (default: 92%)
near_run() { run env FAKE_EVENTS="${2:-$FIX/claude-near-limit-plan.jsonl}" "$SUIT" plan -C "$P" run "$1"; }

test_utilization_becomes_whole_percents() {
  load_suit
  assert_eq 63 "$(suit_hold_percent 0.63)" "0.63"
  assert_eq 92 "$(suit_hold_percent 0.925)" "0.925"
  assert_eq 8 "$(suit_hold_percent 0.08)" "0.08 (not octal)"
  assert_eq 100 "$(suit_hold_percent 1)" "1"
  assert_eq 100 "$(suit_hold_percent 1.0)" "1.0"
  suit_hold_percent abc >/dev/null && fail "abc should not be a number"
  suit_hold_percent .5 >/dev/null && fail ".5 should not be a number"
  return 0
}

test_window_at_92_percent_holds_claude_until_it_resets() {
  setup_project
  mkplan "$PL" a agent=claude
  near_run a
  assert_rc 0
  assert_contains "$OUT" "status done" "the plan itself ends normally"
  assert_contains "$OUT" "claude is held until"
  assert_contains "$OUT" "five_hour at 92% (SUIT_LIMIT_PAUSE_AT: 90%)" "the last report counts (85% came first)"
  assert_file_has "$H/claude" "kind=near-limit"
  assert_file_has "$H/claude" "until=4102444800"
  mkplan "$PL" b agent=claude
  run suit plan -C "$P" run b
  assert_rc 1
  assert_contains "$OUT" "five_hour at 92%, pause at 90%"
}

test_below_the_threshold_nothing_is_held_and_status_shows_usage() {
  setup_project
  mkplan "$PL" a agent=claude
  windows_file "$T/ev" five_hour 0.63 4102444800 seven_day 0.26 4103049600
  near_run a "$T/ev"
  [[ ! -e $H/claude ]] || fail "63% must not hold claude"
  run suit dispatch status
  assert_contains "$OUT" "usage:      claude  five_hour 63% (resets"
  assert_contains "$OUT" "seven_day 26% (resets"
  assert_contains "$OUT" "[after plan a, "
}

test_both_windows_over_hold_until_the_later_reset() {
  setup_project
  mkplan "$PL" a agent=claude
  windows_file "$T/ev" five_hour 0.95 4102444800 seven_day 0.91 4103049600
  near_run a "$T/ev"
  assert_file_has "$H/claude" "until=4103049600"
  assert_file_has "$H/claude" "five_hour at 95%, seven_day at 91%"
}

test_a_window_that_already_reset_holds_nothing() {
  setup_project
  mkplan "$PL" a agent=claude
  windows_file "$T/ev" five_hour 0.95 1
  near_run a "$T/ev"
  [[ ! -e $H/claude ]] || fail "a window whose reset is past must not hold"
  run suit dispatch status
  assert_contains "$OUT" "five_hour 95% (reset since)"
}

test_per_agent_threshold_wins_and_1_turns_it_off() {
  setup_project
  echo "SUIT_LIMIT_PAUSE_AT=0.5" >>"$XDG_CONFIG_HOME/suit/suit.env"
  echo "SUIT_LIMIT_PAUSE_AT_claude=0.95" >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkplan "$PL" a agent=claude
  near_run a
  [[ ! -e $H/claude ]] || fail "92% is below claude's own 95%"
  echo "SUIT_LIMIT_PAUSE_AT_claude=1" >>"$XDG_CONFIG_HOME/suit/suit.env"
  windows_file "$T/ev" five_hour 0.99 4102444800
  mkplan "$PL" b agent=claude
  near_run b "$T/ev"
  [[ ! -e $H/claude ]] || fail "1 = hold only when refused"
}

test_bad_threshold_falls_back_to_90_percent_with_a_warning() {
  setup_project
  echo "SUIT_LIMIT_PAUSE_AT=lots" >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkplan "$PL" a agent=claude
  near_run a
  assert_contains "$OUT" "SUIT_LIMIT_PAUSE_AT must be a number above 0 and at most 1"
  assert_file_has "$(dirname "$PL")/logs/a.log" "SUIT_LIMIT_PAUSE_AT must be"
  assert_file_has "$H/claude" "kind=near-limit"
  run suit doctor
  assert_contains "$OUT" "warn suit.env: SUIT_LIMIT_PAUSE_AT must be"
}

test_a_refusal_is_not_turned_into_a_near_limit_hold() {
  setup_project
  mkplan "$PL" a agent=claude
  limit_run a
  assert_file_has "$H/claude" "kind=limit"
  assert_not_contains "$OUT" "SUIT_LIMIT_PAUSE_AT"
  run suit dispatch status
  assert_contains "$OUT" "usage:      claude  five_hour 100%" "a refused run still records its usage"
}

# ---------------------------------------------------------------- spending and budgets

# cost_file FILE COST...   writes opencode events: one step_finish per COST
cost_file() {
  local f="$1" c
  shift
  : >"$f"
  for c in "$@"; do
    printf '{"type":"step_finish","sessionID":"s1","part":{"type":"step-finish","reason":"stop","cost":%s,"tokens":{"input":1,"output":1}}}\n' "$c" >>"$f"
  done
}

# spend_log   prints spend.log
spend_log() { cat "$XDG_DATA_HOME/suit/logs/spend.log" 2>/dev/null; }

test_runners_report_costs() {
  load_suit
  suit_load_runner claude
  assert_eq "cost 0.1142866" "$(grep '^cost' < <(runner_usage <"$FIX/claude-plan.jsonl"))" "claude"
  suit_load_runner opencode
  assert_eq "cost 0"$'\n'"cost 0" "$(runner_usage <"$FIX/opencode-plan.jsonl")" "opencode's real (local) run"
  cost_file "$T/ev" 0.25 1.5e-01
  assert_eq "cost 0.25"$'\n'"cost 1.5e-01" "$(runner_usage <"$T/ev")" "opencode, exponent too"
}

test_every_run_goes_to_the_spend_log() {
  setup_project
  mkplan "$PL" a agent=claude
  FAKE_EVENTS="$FIX/claude-plan.jsonl" suit plan -C "$P" run a >/dev/null
  mkplan "$PL" b model=local/q
  FAKE_EVENTS="$FIX/opencode-plan.jsonl" suit plan -C "$P" run b >/dev/null
  local key
  key="$(basename "$(dirname "$PL")")"
  assert_contains "$(spend_log)" " claude $key/a 0.1143"
  assert_contains "$(spend_log)" " opencode/local $key/b 0.0000"
  run suit dispatch status
  assert_contains "$OUT" 'spend:      today (as the agents report it): claude $0.11, opencode/local $0.00'
}

test_spend_log_is_trimmed() {
  load_suit
  SUIT_SPEND_KEEP=5
  local i
  for i in 1 2 3 4 5 6 7; do suit_hold_spend claude "k/p$i" "cost 0.01" >/dev/null; done
  assert_eq 5 "$(spend_log | wc -l)" "lines kept"
  assert_contains "$(spend_log | tail -n 1)" "k/p7"
}

test_provider_budget_holds_that_provider_until_midnight() {
  setup_project
  echo "SUIT_DAILY_BUDGET_opencode_paid=0.30" >>"$XDG_CONFIG_HOME/suit/suit.env"
  cost_file "$T/ev" 0.125 0.125
  mkplan "$PL" a model=paid/m
  mkplan "$PL" b model=paid/m
  mkplan "$PL" c model=paid/m
  mkplan "$PL" local model=local/q
  FAKE_EVENTS="$T/ev" suit plan -C "$P" run a >/dev/null
  [[ ! -e $H/opencode+paid ]] || fail "\$0.25 is below the \$0.30 budget"
  run env FAKE_EVENTS="$T/ev" "$SUIT" plan -C "$P" run b
  assert_contains "$OUT" 'opencode/paid is held until midnight: spent $0.5000 today, its budget is $0.30 (SUIT_DAILY_BUDGET_opencode_paid)'
  assert_file_has "$H/opencode+paid" "kind=budget"
  assert_file_has "$H/opencode+paid" "until=$(date -d 'tomorrow 00:00' +%s)"
  run suit plan -C "$P" run c
  assert_rc 1
  run env FAKE_EVENTS="$T/ev" "$SUIT" plan -C "$P" run local
  assert_rc 0
  run suit dispatch status
  assert_contains "$OUT" 'opencode/paid $0.50 of $0.30'
}

test_agent_budget_counts_every_provider() {
  setup_project
  echo "SUIT_DAILY_BUDGET_opencode=0.40" >>"$XDG_CONFIG_HOME/suit/suit.env"
  cost_file "$T/ev" 0.25
  mkplan "$PL" a model=one/m
  mkplan "$PL" b model=two/m
  mkplan "$PL" c model=three/m
  FAKE_EVENTS="$T/ev" suit plan -C "$P" run a >/dev/null
  run env FAKE_EVENTS="$T/ev" "$SUIT" plan -C "$P" run b
  assert_contains "$OUT" 'opencode is held until midnight: spent $0.5000 today'
  run suit plan -C "$P" run c
  assert_rc 1
  assert_contains "$OUT" "opencode is held"
  run suit dispatch status
  assert_contains "$OUT" 'opencode (all) $0.50 of $0.40'
}

test_yesterdays_spending_does_not_count() {
  setup_project
  echo "SUIT_DAILY_BUDGET_claude=1" >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkdir -p "$XDG_DATA_HOME/suit/logs"
  echo "$(date -d yesterday +%F) 12:00:00 claude k/old 5.0000" >"$XDG_DATA_HOME/suit/logs/spend.log"
  mkplan "$PL" a agent=claude
  FAKE_EVENTS="$FIX/claude-plan.jsonl" suit plan -C "$P" run a >/dev/null
  [[ ! -e $H/claude ]] || fail "yesterday's \$5 must not count today"
}

test_budget_field_reaches_claude() {
  setup_project
  mkplan "$PL" a agent=claude budget=0.50
  run suit plan -C "$P" run a
  assert_rc 0
  assert_contains "$(agent_call)" "--max-budget-usd 0.50"
  mkplan "$PL" b agent=claude
  suit plan -C "$P" run b >/dev/null
  assert_not_contains "$(agent_call)" "--max-budget-usd" "a plan without budget:"
}

test_budget_field_is_blocked_for_opencode_and_checked() {
  setup_project
  mkplan "$PL" a budget=1
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "blocked: agent 'opencode' cannot cap a plan's cost (budget:)"
  assert_eq blocked "$(status_of "$PL/a.md")" "opencode with budget:"
  mkplan "$PL" b agent=claude budget=lots
  run suit plan -C "$P" run b
  assert_contains "$OUT" "budget: must be dollars like 0.50 or 2, not 'lots'"
  assert_eq blocked "$(status_of "$PL/b.md")" "invalid budget:"
}

test_plan_stopped_by_its_budget_fails_without_counting_as_a_failure() {
  setup_project
  echo "SUIT_FAIL_HOLD_AFTER=1" >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkplan "$PL" a agent=claude budget=0.10
  run env FAKE_AGENT=none FAKE_EVENTS="$FIX/claude-plan.jsonl" "$SUIT" plan -C "$P" run a
  assert_contains "$OUT" 'status failed (plan budget of $0.10 used up: it cost $0.1143)'
  [[ ! -e $H/claude ]] || fail "a plan stopped by its own budget must not hold claude"
}

test_doctor_warns_about_a_bad_budget() {
  setup_project
  echo "SUIT_DAILY_BUDGET_claude=lots" >>"$XDG_CONFIG_HOME/suit/suit.env"
  run suit doctor
  assert_contains "$OUT" "warn suit.env: SUIT_DAILY_BUDGET_claude must be dollars like 2.00, not 'lots' (ignored)"
  mkplan "$PL" a agent=claude
  run env FAKE_EVENTS="$FIX/claude-plan.jsonl" "$SUIT" plan -C "$P" run a
  assert_contains "$OUT" "SUIT_DAILY_BUDGET_claude must be dollars like 2.00, not 'lots'; ignored"
}
