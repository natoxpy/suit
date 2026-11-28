# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# suit plan log: a plan's agent events (JSON lines) shown readably. The fixtures are trimmed
# real outputs: tests/fixtures/claude-plan.jsonl and opencode-plan.jsonl.

FIX="$TESTS/fixtures"

# setup_project   a project with images built; sets P and PL
setup_project() {
  P="$(project p)"
  PL="$(plans_of "$P")"
  build_images
}

test_claude_plan_log_is_readable() {
  setup_project
  mkplan "$PL" 2026-01-01-look agent=claude
  FAKE_EVENTS="$FIX/claude-plan.jsonl" suit plan -C "$P" run look >/dev/null
  run suit plan -C "$P" log look
  assert_rc 0
  assert_contains "$OUT" ": starting (claude" "suit's own lines pass through"
  assert_contains "$OUT" "· claude started (model"
  assert_contains "$OUT" "$ ls -la /workspace"
  assert_contains "$OUT" "… (3 more lines)"
  assert_contains "$OUT" "read /workspace/README.md"
  assert_contains "$OUT" "! error:"
  assert_contains "$OUT" "> I couldn't read \`README.md\`"
  assert_contains "$OUT" "= success, 3 turns"
  assert_not_contains "$OUT" '{"type"' "raw JSON"
}

test_opencode_plan_log_is_readable() {
  setup_project
  mkplan "$PL" o
  FAKE_EVENTS="$FIX/opencode-plan.jsonl" suit plan -C "$P" run o >/dev/null
  run suit plan -C "$P" log o
  assert_rc 0
  assert_contains "$OUT" "read /workspace"
  assert_contains "$OUT" "    hello.txt"
  assert_contains "$OUT" "> Files in /workspace"
  assert_contains "$OUT" "= done, tokens in 35 out 52"
  assert_not_contains "$OUT" '{"type"' "raw JSON"
}

test_full_shows_whole_tool_output() {
  setup_project
  mkplan "$PL" c agent=claude
  FAKE_EVENTS="$FIX/claude-plan.jsonl" suit plan -C "$P" run c >/dev/null
  run suit plan -C "$P" log c --full
  assert_contains "$OUT" "world.txt"
  assert_not_contains "$OUT" "more lines)"
}

test_log_of_an_archived_plan() {
  setup_project
  mkplan "$PL" 2026-01-01-old agent=claude
  FAKE_EVENTS="$FIX/claude-plan.jsonl" suit plan -C "$P" run old >/dev/null
  suit plan -C "$P" archive 0 >/dev/null
  [[ -f "$(dirname "$PL")/logs/archive/2026-01-01-old.log" ]] || fail "the log did not move with the plan"
  run suit plan -C "$P" log 2026-01-01-old
  assert_rc 0
  assert_contains "$OUT" "$ ls -la /workspace"
}

test_log_before_the_plan_ran_and_of_an_unknown_plan() {
  setup_project
  mkplan "$PL" a
  run suit plan -C "$P" log a
  assert_rc 1
  assert_contains "$OUT" "has not run"
  run suit plan -C "$P" log nosuch
  assert_rc 1
  assert_contains "$OUT" "no plan matches"
}

test_without_jq_the_raw_log_is_shown() {
  load_suit
  setup_project
  mkplan "$PL" c agent=claude
  FAKE_EVENTS="$FIX/claude-plan.jsonl" suit plan -C "$P" run c >/dev/null
  suit_have_jq() { return 1; }
  run suit_plan_log "$PL" c
  assert_rc 0
  assert_contains "$OUT" "install jq"
  assert_contains "$OUT" '{"type":"system"'
}

test_last_lines_only_with_n() {
  setup_project
  mkplan "$PL" c agent=claude
  FAKE_EVENTS="$FIX/claude-plan.jsonl" suit plan -C "$P" run c >/dev/null
  local all
  all="$(suit plan -C "$P" log c)"
  run suit plan -C "$P" log c -n 2
  assert_rc 0
  assert_eq "$(tail -n 2 <<<"$all")" "$OUT" "the last 2 readable lines"
  assert_contains "$OUT" "finished, exit 0"
  run suit plan -C "$P" log c -n many
  assert_rc 2
  assert_contains "$OUT" "-n needs a number"
}

test_follow_shows_new_lines_once() {
  setup_project
  mkplan "$PL" c agent=claude
  FAKE_EVENTS="$FIX/claude-plan.jsonl" suit plan -C "$P" run c >/dev/null
  local log
  log="$(dirname "$PL")/logs/c.log"
  # Output to a file, not a pipe: timeout ends it (see CLAUDE.md).
  timeout 4 "$SUIT" plan -C "$P" log c -f -n 1 >"$T/follow.out" 2>&1 &
  wait_until 3 grep -q "finished, exit 0" "$T/follow.out"
  echo "2026-01-01 00:00:00 c: a new line while following" >>"$log"
  wait_until 3 grep -q "a new line while following" "$T/follow.out"
  wait || true
  assert_eq 1 "$(grep -c "finished, exit 0" "$T/follow.out")" "the old last line shown once"
  assert_eq 1 "$(grep -c "a new line while following" "$T/follow.out")" "the new line shown once"
}

test_opencode_lines_have_times_paths_and_durations() {
  setup_project
  mkplan "$PL" o
  FAKE_EVENTS="$FIX/opencode-tools-plan.jsonl" suit plan -C "$P" run o >/dev/null
  run env TZ=UTC "$SUIT" plan -C "$P" log o
  assert_rc 0
  assert_contains "$OUT" "$(TZ=UTC date -d @1795837904 +%H:%M:%S) \$ ls /workspace" "shell shown like bash, with its time"
  assert_not_contains "$OUT" "ls /workspace (" "a 2 s call has no duration"
  assert_contains "$OUT" "$(TZ=UTC date -d @1795838311 +%H:%M:%S) write /workspace/src/part.scad (6m45s)" "write's path: and how long it took"
  assert_contains "$OUT" "$(TZ=UTC date -d @1795838320 +%H:%M:%S) > Wrote the part."
  assert_not_contains "$OUT" "write null"
}

test_log_of_a_running_plan_says_how_long_it_has_been_quiet() {
  setup_project
  mkplan "$PL" r status=in-progress
  mkdir -p "$(dirname "$PL")/logs"
  echo "2026-01-01 00:00:00 r: starting (opencode, ro, network model)." >"$(dirname "$PL")/logs/r.log"
  touch -d '3 minutes ago' "$(dirname "$PL")/logs/r.log"
  run suit plan -C "$P" log r -n 5
  assert_contains "$OUT" "… still running: the log last changed 3m ago"
  mkplan "$PL" d status=done
  cp "$(dirname "$PL")/logs/r.log" "$(dirname "$PL")/logs/d.log"
  run suit plan -C "$P" log d
  assert_not_contains "$OUT" "still running" "a finished plan"
}
