# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# suit plan run: what may run, how it runs, how it ends, and stopping and reconciling runs.

# setup_project   a project with images built; sets P (folder) and PL (its plans folder)
setup_project() {
  P="$(project p)"
  PL="$(plans_of "$P")"
  build_images
}

# ---------------------------------------------------------------- a normal run

test_queued_read_only_plan_runs_and_ends_done() {
  setup_project
  mkplan "$PL" 2026-01-01-count
  run suit plan -C "$P" run count
  assert_rc 0
  assert_contains "$OUT" "2026-01-01-count: starting (opencode, ro, network model)"
  assert_contains "$OUT" "finished, exit 0, status done"
  assert_eq done "$(status_of "$PL/2026-01-01-count.md")" "status"
  assert_file_has "$(dirname "$PL")/logs/2026-01-01-count.log" "finished, exit 0, status done"
}

test_plan_run_command_line() {
  setup_project
  mkplan "$PL" a
  suit plan -C "$P" run a >/dev/null
  local call
  call="$(agent_call)"
  assert_contains "$call" "--name suit-plan-a"
  assert_contains "$call" "opencode run --auto --format json Execute the plan in /plans/a.md"
  assert_contains "$call" "-v $P:/workspace:ro"
  assert_contains "$call" "--network suit-internal" # plans default to model, whatever SUIT_NET says
}

test_plan_agent_model_effort_and_network() {
  setup_project
  mkplan "$PL" a agent=claude model=sonnet effort=low network=none
  SUIT_NET=open suit plan -C "$P" run a >/dev/null
  local call
  call="$(agent_call)"
  assert_contains "$call" "claude -p --model sonnet --effort low --dangerously-skip-permissions --output-format stream-json --verbose"
  assert_contains "$call" "--network=none"
}

test_approved_writable_plan_runs_rw() {
  setup_project
  mkplan "$PL" a mode=rw
  suit plan -C "$P" approve a >/dev/null
  run suit plan -C "$P" run a
  assert_rc 0
  assert_contains "$(agent_call)" "-v $P:/workspace:rw"
}

test_project_subfolder_is_the_workspace_but_plans_stay_the_projects() {
  setup_project
  mkdir -p "$P/sub"
  mkplan "$PL" a project=sub
  suit plan -C "$P" run a >/dev/null
  assert_contains "$(agent_call)" "-v $P/sub:/workspace:ro"
  assert_contains "$(agent_call)" "-v $PL:/plans "
}

# ---------------------------------------------------------------- how a run ends

test_agent_that_sets_no_status_means_failed() {
  setup_project
  mkplan "$PL" a
  run env FAKE_AGENT=none "$SUIT" plan -C "$P" run a
  assert_contains "$OUT" "status failed (the agent did not set a status)"
  assert_eq failed "$(status_of "$PL/a.md")" "status"
}

test_agent_result_is_kept() {
  setup_project
  mkplan "$PL" a
  FAKE_AGENT=blocked suit plan -C "$P" run a >/dev/null
  assert_eq blocked "$(status_of "$PL/a.md")" "status"
}

# ---------------------------------------------------------------- not now: nothing changes

test_queued_plan_that_needs_approval_does_not_run() {
  setup_project
  mkplan "$PL" a mode=rw
  mkplan "$PL" b network=open
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "needs your approval first"
  run suit plan -C "$P" run b
  assert_rc 1
  assert_eq queued "$(status_of "$PL/a.md")" "a"
  assert_eq queued "$(status_of "$PL/b.md")" "b"
}

test_draft_and_running_plans_do_not_run() {
  setup_project
  mkplan "$PL" a status=draft
  mkplan "$PL" b status=in-progress
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "only queued or approved plans run"
  run suit plan -C "$P" run b
  assert_rc 1
  assert_contains "$OUT" "is already running"
}

test_plan_waits_for_its_dependencies() {
  setup_project
  mkplan "$PL" first
  mkplan "$PL" second "depends_on=[first]"
  run suit plan -C "$P" run second
  assert_rc 1
  assert_contains "$OUT" "waits on first (queued)"
  suit plan -C "$P" run first >/dev/null
  run suit plan -C "$P" run second
  assert_rc 0
}

test_plan_changed_after_approval_goes_back_to_draft() {
  setup_project
  mkplan "$PL" a mode=rw
  suit plan -C "$P" approve a >/dev/null
  echo "one more step" >>"$PL/a.md"
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "reset to draft"
  assert_eq draft "$(status_of "$PL/a.md")" "status"
}

# ---------------------------------------------------------------- cannot run as written: blocked

test_invalid_plan_is_blocked() {
  setup_project
  mkplan "$PL" a mode=rx
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "blocked: invalid header"
  assert_eq blocked "$(status_of "$PL/a.md")" "status"
}

test_model_outside_the_allowlist_is_blocked() {
  setup_project
  echo 'SUIT_MODELS_claude="sonnet"' >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkplan "$PL" ok agent=claude model=sonnet
  mkplan "$PL" bad agent=claude model=opus
  mkplan "$PL" default agent=claude # the agent's default model is always allowed
  run suit plan -C "$P" run bad
  assert_contains "$OUT" "model 'opus' is not in SUIT_MODELS_claude"
  assert_eq blocked "$(status_of "$PL/bad.md")" "bad"
  run suit plan -C "$P" run ok
  assert_rc 0
  run suit plan -C "$P" run default
  assert_rc 0
}

test_unknown_capability_is_blocked() {
  setup_project
  mkplan "$PL" a capabilities=nosuch
  run suit plan -C "$P" run a
  assert_contains "$OUT" "unknown capability 'nosuch'"
  assert_eq blocked "$(status_of "$PL/a.md")" "status"
}

test_project_outside_or_absolute_is_blocked() {
  setup_project
  mkplan "$PL" up project=..
  mkplan "$PL" abs project=/etc
  run suit plan -C "$P" run up
  assert_contains "$OUT" "is outside"
  run suit plan -C "$P" run abs
  assert_contains "$OUT" "project: must be relative"
  assert_eq blocked "$(status_of "$PL/up.md")" "up"
  assert_eq blocked "$(status_of "$PL/abs.md")" "abs"
}

# ---------------------------------------------------------------- locks, stop, reconcile

test_one_writable_plan_per_project() {
  setup_project
  mkplan "$PL" a mode=rw
  suit plan -C "$P" approve a >/dev/null
  local lock
  lock="$XDG_DATA_HOME/suit/guard/locks/$(basename "$(dirname "$PL")").lock"
  mkdir -p "${lock%/*}"
  flock "$lock" sleep 3 & # someone else's writable run holds the lock
  sleep 0.3
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "another writable plan is running on this project"
  assert_eq approved "$(status_of "$PL/a.md")" "status"
  wait
}

test_stop_ends_a_running_plan_as_stopped_by_user() {
  setup_project
  mkplan "$PL" a
  FAKE_AGENT=slow:10 "$SUIT" plan -C "$P" run a >"$HOME/run.out" 2>&1 &
  wait_until 5 test -e "$FAKE_DIR/alive/suit-plan-a"
  run suit plan -C "$P" stop a
  assert_rc 0
  wait
  assert_eq failed "$(status_of "$PL/a.md")" "status"
  assert_file_has "$HOME/run.out" "status failed (stopped by user)"
}

test_stop_refuses_a_plan_that_is_not_running() {
  setup_project
  mkplan "$PL" a
  run suit plan -C "$P" stop a
  assert_rc 1
  assert_contains "$OUT" "is not running"
}

test_reconcile_fails_dead_runs_only() {
  load_suit
  setup_project
  mkplan "$PL" dead status=in-progress
  mkplan "$PL" fresh status=in-progress
  mkplan "$PL" alive status=in-progress
  touch -d '5 minutes ago' "$PL/dead.md" "$PL/alive.md"
  touch "$FAKE_DIR/alive/suit-plan-alive"
  suit_plan_reconcile "$PL" 60 >/dev/null
  assert_eq failed "$(status_of "$PL/dead.md")" "dead"
  assert_eq in-progress "$(status_of "$PL/fresh.md")" "fresh (younger than a minute)"
  assert_eq in-progress "$(status_of "$PL/alive.md")" "alive (container exists)"
}

test_bad_effort_unknown_agent_and_missing_model_are_blocked_before_starting() {
  setup_project
  mkplan "$PL" eff agent=claude effort=none
  mkplan "$PL" who agent=nosuch
  mkplan "$PL" var effort=high # opencode needs model: for an effort
  run suit plan -C "$P" run eff
  assert_rc 1
  assert_contains "$OUT" "blocked: claude's effort is low, medium, high, xhigh or max, not 'none'"
  run suit plan -C "$P" run who
  assert_contains "$OUT" "blocked: unknown agent 'nosuch'"
  run suit plan -C "$P" run var
  assert_contains "$OUT" "blocked: opencode needs -m provider/model"
  assert_eq blocked "$(status_of "$PL/eff.md")" "eff"
  assert_eq blocked "$(status_of "$PL/who.md")" "who"
  assert_eq blocked "$(status_of "$PL/var.md")" "var"
  assert_not_contains "$(calls)" "Execute the plan" "an agent was started"
}

test_good_model_and_effort_still_run() {
  setup_project
  mkplan "$PL" ok agent=claude model=sonnet effort=high
  run suit plan -C "$P" run ok
  assert_rc 0
  assert_eq done "$(status_of "$PL/ok.md")" "status"
}
