# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# plan-new and plan-wait, the two tools agents get in /usr/local/bin. They run here directly,
# pointed at a temp plans folder with PLAN_NEW_DIR / PLAN_WAIT_DIR.

PLAN_NEW="$SUIT_LIB/tools/plan-new"
PLAN_WAIT="$SUIT_LIB/tools/plan-wait"

# setup_plans   a plans folder with the template, as a session sees it; sets PL and TODAY
setup_plans() {
  PL="$HOME/plans"
  mkdir -p "$PL"
  cp "$SUIT_LIB/plans-template/_template.md" "$PL/"
  export PLAN_NEW_DIR="$PL" PLAN_WAIT_DIR="$PL"
  TODAY="$(date +%F)"
}

# ---------------------------------------------------------------- plan-new

test_plan_new_creates_a_draft_from_the_template() {
  setup_plans
  run "$PLAN_NEW" fix-readme
  assert_rc 0
  assert_eq "$PL/$TODAY-fix-readme.md" "$OUT" "printed path"
  assert_file_has "$OUT" "id: $TODAY-fix-readme"
  assert_eq draft "$(status_of "$OUT")" "status"
}

test_plan_new_never_overwrites() {
  setup_plans
  "$PLAN_NEW" fix >/dev/null
  echo "KEEP ME" >>"$PL/$TODAY-fix.md"
  assert_eq "$PL/$TODAY-fix-2.md" "$("$PLAN_NEW" fix)" "second plan"
  assert_eq "$PL/$TODAY-fix-3.md" "$("$PLAN_NEW" fix)" "third plan"
  assert_file_has "$PL/$TODAY-fix.md" "KEEP ME"
  assert_file_has "$PL/$TODAY-fix-2.md" "id: $TODAY-fix-2"
}

test_plan_new_treats_archived_names_as_taken() {
  setup_plans
  mkdir -p "$PL/archive"
  echo "old" >"$PL/archive/$TODAY-fix.md"
  assert_eq "$PL/$TODAY-fix-2.md" "$("$PLAN_NEW" fix)" "path"
}

test_plan_new_is_safe_when_agents_race() {
  setup_plans
  local i
  for i in $(seq 10); do "$PLAN_NEW" race >/dev/null & done
  wait
  assert_eq 10 "$(find "$PL" -maxdepth 1 -name "$TODAY-race*.md" | wc -l)" "plans created"
}

test_plan_new_refuses_bad_names_and_a_missing_template() {
  setup_plans
  run "$PLAN_NEW" "Fix Readme"
  assert_rc 1
  run "$PLAN_NEW" ../escape
  assert_rc 1
  run "$PLAN_NEW"
  assert_rc 1
  rm "$PL/_template.md"
  run "$PLAN_NEW" ok
  assert_rc 1
  assert_contains "$OUT" "no template"
}

# ---------------------------------------------------------------- plan-wait

test_plan_wait_returns_when_all_finished() {
  setup_plans
  mkplan "$PL" a status=done
  mkplan "$PL" b status=failed
  mkplan "$PL" c status=blocked
  run "$PLAN_WAIT" a b c
  assert_rc 0
  assert_contains "$OUT" "All finished"
  assert_contains "$OUT" "b: failed"
}

test_plan_wait_times_out_and_says_why() {
  setup_plans
  mkplan "$PL" w mode=rw
  mkplan "$PL" d status=draft
  mkplan "$PL" q
  run "$PLAN_WAIT" w d q --timeout 0
  assert_rc 2
  assert_contains "$OUT" "STILL WAITING"
  assert_contains "$OUT" "w: queued, waiting for the user's approval"
  assert_contains "$OUT" "d: draft: not queued, so it will not run"
  assert_contains "$OUT" "q: queued"
}

test_plan_wait_notices_a_plan_finishing() {
  setup_plans
  mkplan "$PL" a
  (
    sleep 1
    sed -i 's/^status: queued/status: done/' "$PL/a.md"
  ) &
  run "$PLAN_WAIT" a --timeout 20
  wait
  assert_rc 0
  assert_contains "$OUT" "a: done"
}

test_plan_wait_reads_only_the_header_and_sees_the_archive() {
  setup_plans
  mkplan "$PL" a
  echo "status: done" >>"$PL/a.md" # in the text: must not count
  mkdir -p "$PL/archive"
  mkplan "$PL/archive" old status=done
  run "$PLAN_WAIT" a --timeout 0
  assert_rc 2
  run "$PLAN_WAIT" old
  assert_rc 0
}

test_plan_wait_refuses_bad_arguments() {
  setup_plans
  run "$PLAN_WAIT"
  assert_rc 1
  run "$PLAN_WAIT" nosuch
  assert_rc 1
  assert_contains "$OUT" "no such plan"
  mkplan "$PL" a
  run "$PLAN_WAIT" a --timeout soon
  assert_rc 1
}
