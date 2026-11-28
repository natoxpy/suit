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
  mkplan "$PL" a agent=claude model=sonnet effort=low network=open
  suit plan -C "$P" approve a >/dev/null
  suit plan -C "$P" run a >/dev/null
  local call
  call="$(agent_call)"
  assert_contains "$call" "claude -p --model sonnet --effort low --dangerously-skip-permissions --output-format stream-json --verbose"
  assert_not_contains "$call" "--network suit-internal" "network open: podman's default network"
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
  assert_file_has "$FAKE_DIR/instructions" 'On the host this folder is "sub" inside the plan'"'"'s project folder "p".'
  # Deeper: every folder in between is shown.
  mkdir -p "$P/c/sub"
  mkplan "$PL" b project=c/sub
  suit plan -C "$P" run b >/dev/null
  assert_file_has "$FAKE_DIR/instructions" 'On the host this folder is "c/sub" inside the plan'"'"'s project folder "p".'
  mkplan "$PL" c
  suit plan -C "$P" run c >/dev/null
  assert_file_has "$FAKE_DIR/instructions" 'On the host this folder is named "p".'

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
  assert_contains "$OUT" "1 writable plan(s) already running on this project (SUIT_PLAN_WRITERS=1)"
  assert_eq approved "$(status_of "$PL/a.md")" "status"
  wait
}

test_more_writers_take_the_next_free_slot() {
  setup_project
  echo "SUIT_PLAN_WRITERS=2" >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkplan "$PL" a mode=rw
  mkplan "$PL" b mode=rw
  suit plan -C "$P" approve a >/dev/null
  suit plan -C "$P" approve b >/dev/null
  local lock
  lock="$XDG_DATA_HOME/suit/guard/locks/$(basename "$(dirname "$PL")")"
  mkdir -p "${lock%/*}"
  flock "$lock.lock" sleep 3 & # one writer runs already: slot 2 is free
  sleep 0.3
  run suit plan -C "$P" run a
  assert_rc 0
  assert_eq done "$(status_of "$PL/a.md")" "a ran in the second slot"
  flock "$lock.2.lock" sleep 3 & # now both slots are taken
  sleep 0.3
  run suit plan -C "$P" run b
  assert_rc 1
  assert_contains "$OUT" "2 writable plan(s) already running on this project (SUIT_PLAN_WRITERS=2)"
  wait
}

test_bad_writers_value_means_one() {
  load_suit
  SUIT_PLAN_WRITERS=lots
  assert_eq 1 "$(suit_plan_writers)"
  SUIT_PLAN_WRITERS=0
  assert_eq 1 "$(suit_plan_writers)"
  SUIT_PLAN_WRITERS=3
  assert_eq 3 "$(suit_plan_writers)"
  echo "SUIT_PLAN_WRITERS=lots" >>"$XDG_CONFIG_HOME/suit/suit.env"
  run suit doctor
  assert_contains "$OUT" "SUIT_PLAN_WRITERS must be a whole number"
  echo "SUIT_PLAN_WRITERS=2" >>"$XDG_CONFIG_HOME/suit/suit.env"
  run suit doctor
  assert_contains "$OUT" "can overwrite each other's changes"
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

# ---------------------------------------------------------------- the plan's image

test_missing_capability_image_is_built_before_the_plan_starts() {
  setup_project
  mkplan "$PL" a agent=claude capabilities="pdf openscad"
  run suit plan -C "$P" run a
  assert_rc 0
  assert_contains "$OUT" "a: building image localhost/suit-claude-openscad-pdf (first plan with these capabilities"
  assert_contains "$OUT" "a: built localhost/suit-claude-openscad-pdf"
  assert_contains "$OUT" "status done"
  assert_contains "$(agent_call)" "localhost/suit-claude-openscad-pdf"
  [[ -f "$(dirname "$PL")/logs/a.build.log" ]] || fail "the build output should be in a.build.log"
  [[ ! -e "$(dirname "$PL")/logs/a.building" ]] || fail "the building marker should be gone"
  # The build came before in-progress: the order of the plan's log says so.
  local log
  log="$(cat "$(dirname "$PL")/logs/a.log")"
  [[ $log == *"built localhost"*"a: starting"* ]] || fail "build before start:"$'\n'"$log"
  # The second plan with the same capabilities finds the image.
  mkplan "$PL" b agent=claude capabilities="openscad pdf"
  run suit plan -C "$P" run b
  assert_not_contains "$OUT" "building image"
}

test_failed_image_build_blocks_and_is_not_an_agent_failure() {
  setup_project
  echo "SUIT_FAIL_HOLD_AFTER=1" >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkplan "$PL" a capabilities=pdf
  run env FAKE_BUILD_FAIL=suit-mix-pdf "$SUIT" plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "blocked: building its image failed (see "
  assert_eq blocked "$(status_of "$PL/a.md")" "status"
  [[ ! -e $XDG_DATA_HOME/suit/guard/dispatch/hold/opencode ]] || fail "a failed build must not hold the agent"
}

test_plan_build_off_blocks_with_the_mix_command() {
  setup_project
  echo "SUIT_PLAN_BUILD=0" >>"$XDG_CONFIG_HOME/suit/suit.env"
  mkplan "$PL" a agent=claude capabilities=pdf
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "blocked: needs image localhost/suit-claude-pdf: run suit mix -a claude pdf"
  assert_not_contains "$(calls)" "suit-mix-pdf" "the mix is not built"
}

test_missing_base_or_agent_image_blocks() {
  P="$(project p)"
  PL="$(plans_of "$P")"
  mkplan "$PL" a
  run suit plan -C "$P" run a
  assert_contains "$OUT" "blocked: agent image localhost/suit-opencode not built: run suit rebuild opencode"
  mkplan "$PL" b capabilities=pdf
  run suit plan -C "$P" run b
  assert_contains "$OUT" "blocked: base image not built: run suit rebuild base"
}

test_status_shows_a_plan_building_its_image() {
  setup_project
  mkplan "$PL" a capabilities=pdf
  local logs lockfd
  logs="$(dirname "$PL")/logs"
  mkdir -p "$logs" "$XDG_DATA_HOME/suit/guard/locks"
  echo "localhost/suit-opencode-pdf" >"$logs/a.building"
  run suit dispatch status
  assert_not_contains "$OUT" "building:" "a marker nobody holds the lock for is left over"
  exec {lockfd}>"$XDG_DATA_HOME/suit/guard/locks/build-suit-opencode-pdf.lock"
  flock "$lockfd"
  run suit dispatch status
  assert_contains "$OUT" "building:   1 plan(s) building their image first"
  assert_contains "$OUT" "localhost/suit-opencode-pdf ("
  assert_contains "$OUT" "waiting:    0 plan(s)" "a building plan is not counted as waiting"
}

test_second_plan_waits_for_the_same_build_and_skips_it() {
  setup_project
  local lockfd
  mkdir -p "$XDG_DATA_HOME/suit/guard/locks"
  # Hold the build lock as if another plan were building; build the image, then let go.
  exec {lockfd}>"$XDG_DATA_HOME/suit/guard/locks/build-suit-opencode-pdf.lock"
  flock "$lockfd"
  mkplan "$PL" a capabilities=pdf
  suit plan -C "$P" run a >"$T/out" 2>&1 {lockfd}>&- & # {lockfd}>&-: it must not inherit our lock
  local runner=$!
  sleep 1
  has_status "$PL/a.md" queued || fail "the plan should wait for the build lock, still queued"
  suit mix pdf >/dev/null 2>&1
  exec {lockfd}>&-
  wait "$runner"
  assert_not_contains "$(cat "$T/out")" "building image"
  assert_contains "$(cat "$T/out")" "status done"
}

# ---------------------------------------------------------------- suit's note in the plan

test_suit_says_in_the_plan_why_it_ended_it() {
  setup_project
  mkplan "$PL" a
  FAKE_AGENT=none FAKE_EVENTS="$TESTS/fixtures/opencode-plan.jsonl" suit plan -C "$P" run a >/dev/null 2>&1
  assert_file_has "$PL/a.md" "- suit, "
  assert_file_has "$PL/a.md" "failed: the agent ended without setting a status. Its last event: \`{\"type\":"
  assert_file_has "$PL/a.md" "See: suit plan log a"
  assert_eq failed "$(status_of "$PL/a.md")" "the header still works"
  assert_eq "- suit," "$(tail -n 1 "$PL/a.md" | cut -c 1-7)" "at the end of the plan"
}

test_network_none_blocks_a_plan_and_says_why_in_it() {
  setup_project
  mkplan "$PL" a network=none
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "blocked: invalid header: network: none leaves the agent without its model"
  assert_file_has "$PL/a.md" "blocked: invalid header: network: none leaves the agent without its model"
  assert_not_contains "$(calls)" "run " "no container started"
}

test_an_approved_plan_stays_approved_after_suits_note() {
  setup_project
  mkplan "$PL" w mode=rw
  suit plan -C "$P" approve w >/dev/null
  FAKE_AGENT=none suit plan -C "$P" run w >/dev/null 2>&1
  assert_file_has "$PL/w.md" "- suit, "
  sed -i 's/^status: failed$/status: approved/' "$PL/w.md" # as release --requeue would
  run suit plan -C "$P" run w
  assert_rc 0
  assert_not_contains "$OUT" "reset to draft"
  # Someone else's edit is still not approved.
  sed -i 's/^status: done$/status: approved/' "$PL/w.md"
  echo "sneaky extra step" >>"$PL/w.md"
  run suit plan -C "$P" run w
  assert_contains "$OUT" "reset to draft"
}
