# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# Plan files: reading, checking, finding, approving, listing and archiving.

# ---------------------------------------------------------------- reading and checking

test_read_takes_only_the_header() {
  load_suit
  local plans
  plans="$(plans_of "$(project p)")"
  mkplan "$plans" a
  echo "status: done" >>"$plans/a.md" # a status: line in the text, not the header
  suit_plan_read "$plans/a.md"
  assert_eq queued "$PLAN_status" "status"
}

test_read_drops_comments_but_keeps_hash_in_values() {
  load_suit
  local plans
  plans="$(plans_of "$(project p)")"
  mkplan "$plans" a "mode=rw   # writable" "model=local/x#high"
  suit_plan_read "$plans/a.md"
  assert_eq rw "$PLAN_mode" "mode"
  assert_eq "local/x#high" "$PLAN_model" "model"
}

test_check_reports_bad_mode_and_network() {
  load_suit
  local plans
  plans="$(plans_of "$(project p)")"
  mkplan "$plans" good mode=ro network=model
  mkplan "$plans" bad mode=rx network=web
  mkplan "$plans" offline network=none
  assert_eq "" "$(suit_plan_check "$plans/good.md")" "problems of a good plan"
  run suit_plan_check "$plans/bad.md"
  assert_contains "$OUT" "mode: must be ro or rw"
  assert_contains "$OUT" "network: must be model or open"
  run suit_plan_check "$plans/offline.md"
  assert_contains "$OUT" "network: none leaves the agent without its model"
}

test_needs_approval_for_rw_or_open_only() {
  load_suit
  local plans
  plans="$(plans_of "$(project p)")"
  mkplan "$plans" ro
  mkplan "$plans" rw mode=rw
  mkplan "$plans" web network=open
  suit_plan_read "$plans/ro.md"
  if suit_plan_needs_approval; then fail "read-only plan should not need approval"; fi
  suit_plan_read "$plans/rw.md"
  suit_plan_needs_approval || fail "rw plan should need approval"
  suit_plan_read "$plans/web.md"
  suit_plan_needs_approval || fail "network: open plan should need approval"
}

# ---------------------------------------------------------------- finding plans

test_resolve_exact_partial_ambiguous_missing() {
  load_suit
  local plans
  plans="$(plans_of "$(project p)")"
  mkplan "$plans" 2026-01-01-fix-readme
  mkplan "$plans" 2026-01-01-fix-tests
  assert_eq "$plans/2026-01-01-fix-readme.md" "$(suit_plan_resolve "$plans" readme)" "partial id"
  assert_eq "$plans/2026-01-01-fix-tests.md" "$(suit_plan_resolve "$plans" 2026-01-01-fix-tests)" "exact id"
  run suit_plan_resolve "$plans" fix
  assert_rc 1
  assert_contains "$OUT" "matches 2 plans"
  run suit_plan_resolve "$plans" nothing
  assert_rc 1
  assert_contains "$OUT" "no plan matches"
}

test_symlinks_and_underscore_files_are_not_plans() {
  load_suit
  local plans
  plans="$(plans_of "$(project p)")"
  echo "secret" >"$HOME/secret.md"
  ln -s "$HOME/secret.md" "$plans/evil.md"
  mkplan "$plans" _template
  run suit_plan_resolve "$plans" evil
  assert_rc 1
  run suit_plan_resolve "$plans" _template
  assert_rc 1
}

# ---------------------------------------------------------------- changing the status

test_set_status_changes_only_the_header() {
  load_suit
  local plans
  plans="$(plans_of "$(project p)")"
  mkplan "$plans" a
  echo "status: keep me" >>"$plans/a.md"
  suit_plan_set_status "$plans/a.md" done
  assert_eq done "$(status_of "$plans/a.md")" "header status"
  assert_file_has "$plans/a.md" "status: keep me"
}

test_set_status_refuses_unknown_status_and_symlinks() {
  load_suit
  local plans
  plans="$(plans_of "$(project p)")"
  mkplan "$plans" a
  run suit_plan_set_status "$plans/a.md" finished
  assert_rc 2
  echo x >"$HOME/target"
  ln -s "$HOME/target" "$plans/link.md"
  run suit_plan_set_status "$plans/link.md" done
  assert_rc 1
  assert_eq x "$(cat "$HOME/target")" "the symlink's target"
}

# ---------------------------------------------------------------- approvals

test_approve_stores_hash_and_sets_approved() {
  local p plans
  p="$(project p)"
  plans="$(plans_of "$p")"
  mkplan "$plans" 2026-01-01-write mode=rw
  run suit plan -C "$p" approve write
  assert_rc 0
  assert_eq approved "$(status_of "$plans/2026-01-01-write.md")" "status"
  [[ -s "$XDG_DATA_HOME/suit/guard/approvals/$(basename "$(dirname "$plans")")/2026-01-01-write" ]] ||
    fail "no approval file"
}

test_approval_survives_status_change_but_not_an_edit() {
  load_suit
  local p plans
  p="$(project p)"
  plans="$(plans_of "$p")"
  mkplan "$plans" a mode=rw
  suit plan -C "$p" approve a >/dev/null
  suit_plan_set_status "$plans/a.md" in-progress
  suit_plan_approved "$plans" "$plans/a.md" || fail "a status change broke the approval"
  echo "rm -rf ~" >>"$plans/a.md"
  if suit_plan_approved "$plans" "$plans/a.md"; then fail "an edited plan still counts as approved"; fi
}

test_approve_refuses_done_inprogress_and_invalid() {
  local p plans
  p="$(project p)"
  plans="$(plans_of "$p")"
  mkplan "$plans" finished status=done
  mkplan "$plans" running status=in-progress
  mkplan "$plans" broken mode=rx
  run suit plan -C "$p" approve finished
  assert_rc 1
  run suit plan -C "$p" approve running
  assert_rc 1
  run suit plan -C "$p" approve broken
  assert_rc 1
  assert_contains "$OUT" "mode: must be ro or rw"
}

test_approve_all_asks_once() {
  local p plans
  p="$(project p)"
  plans="$(plans_of "$p")"
  mkplan "$plans" a mode=rw
  mkplan "$plans" b
  mkplan "$plans" c status=draft
  run bash -c "echo n | '$SUIT' plan -C '$p' approve all" # read -p shows no prompt without a terminal
  assert_rc 1
  assert_eq queued "$(status_of "$plans/a.md")" "a after answering n"
  run bash -c "echo y | '$SUIT' plan -C '$p' approve all"
  assert_rc 0
  assert_eq approved "$(status_of "$plans/a.md")" "a"
  assert_eq approved "$(status_of "$plans/b.md")" "b"
  assert_eq draft "$(status_of "$plans/c.md")" "c (draft, not queued)"
}

test_review_approves_what_you_read() {
  local p plans
  p="$(project p)"
  plans="$(plans_of "$p")"
  mkplan "$plans" a mode=rw
  run bash -c "echo y | '$SUIT' plan -C '$p' review a"
  assert_rc 0
  assert_eq approved "$(status_of "$plans/a.md")" "after review"
}

test_review_refuses_a_plan_changed_while_reading() {
  local p plans
  p="$(project p)"
  plans="$(plans_of "$p")"
  mkplan "$plans" a mode=rw
  run bash -c "echo y | FAKE_PAGER_EDIT=1 '$SUIT' plan -C '$p' review a"
  assert_rc 1
  assert_contains "$OUT" "changed while you were reading it"
  assert_eq queued "$(status_of "$plans/a.md")" "status"
}

# ---------------------------------------------------------------- suit plan ls

test_ls_notes() {
  local p plans
  p="$(project p)"
  plans="$(plans_of "$p")"
  mkplan "$plans" 2026-01-01-auto
  mkplan "$plans" 2026-01-01-write mode=rw
  mkplan "$plans" 2026-01-01-broken mode=rx
  mkplan "$plans" 2026-01-01-after "depends_on=[2026-01-01-auto]"
  mkplan "$plans" 2026-01-01-idea status=draft
  mkplan "$plans" 2026-01-01-old status=done
  run suit plan -C "$p" ls
  assert_rc 0
  assert_contains "$OUT" "NEEDS APPROVAL: suit plan approve write"
  assert_contains "$OUT" "INVALID: mode: must be ro or rw"
  assert_contains "$OUT" "waiting on auto"
  assert_contains "$OUT" "(hidden: 1 draft, 1 done"
  assert_not_contains "$OUT" "idea" "default listing"
}

test_ls_flags_a_plan_changed_after_approval() {
  local p plans
  p="$(project p)"
  plans="$(plans_of "$p")"
  mkplan "$plans" a mode=rw
  suit plan -C "$p" approve a >/dev/null
  echo "more steps" >>"$plans/a.md"
  run suit plan -C "$p" ls
  assert_contains "$OUT" "CHANGED AFTER APPROVAL"
}

test_ls_without_plans_shows_the_folder_and_remembers_the_project() {
  local p
  p="$(project p)"
  run suit plan -C "$p" ls
  assert_rc 0
  assert_contains "$OUT" "no plans (folder: "
  assert_eq "$p" "$(cat "$(dirname "$(plans_of "$p")")/root")" "projects/<key>/root"
}

# ---------------------------------------------------------------- archive

test_archive_moves_old_done_plans_and_forgets_approvals() {
  local p plans ad
  p="$(project p)"
  plans="$(plans_of "$p")"
  ad="$XDG_DATA_HOME/suit/guard/approvals/$(basename "$(dirname "$plans")")"
  mkplan "$plans" old status=done
  mkplan "$plans" new status=done
  mkplan "$plans" stuck status=failed
  touch -d '30 days ago' "$plans/old.md" "$plans/stuck.md"
  mkdir -p "$ad"
  echo h >"$ad/old"
  mkdir -p "$(dirname "$plans")/logs"
  echo "run" >"$(dirname "$plans")/logs/old.log"
  echo "build" >"$(dirname "$plans")/logs/old.build.log"
  run suit plan -C "$p" archive
  assert_rc 0
  [[ -f $plans/archive/old.md && ! -e $plans/old.md ]] || fail "old done plan not archived"
  [[ -f "$(dirname "$plans")/logs/archive/old.log" && -f "$(dirname "$plans")/logs/archive/old.build.log" ]] ||
    fail "its log and build log should move to logs/archive/"
  [[ -f $plans/new.md ]] || fail "a recent done plan was archived"
  [[ -f $plans/stuck.md ]] || fail "a failed plan was archived"
  [[ ! -e $ad/old ]] || fail "the approval of an archived plan is still there"
}

test_archived_plan_still_counts_as_done_for_dependencies() {
  load_suit
  local p plans
  p="$(project p)"
  plans="$(plans_of "$p")"
  mkplan "$plans" first status=done
  mkplan "$plans" second "depends_on=[first]"
  suit plan -C "$p" archive 0 >/dev/null
  assert_eq "" "$(suit_plan_wait_reason "$plans" "$plans/second.md")" "wait reason"
}

test_archive_refuses_a_symlinked_archive_folder() {
  local p plans
  p="$(project p)"
  plans="$(plans_of "$p")"
  mkplan "$plans" a status=done
  mkdir "$HOME/elsewhere"
  ln -s "$HOME/elsewhere" "$plans/archive"
  run suit plan -C "$p" archive 0
  assert_rc 1
  assert_contains "$OUT" "not a plain folder"
  [[ -f $plans/a.md ]] || fail "the plan was moved anyway"
}

# ---------------------------------------------------------------- auto-approve

test_auto_approve_switch_on_off_and_for() {
  local P PL
  P="$(project p)"
  PL="$(plans_of "$P")"
  run suit plan -C "$P" auto-approve
  assert_contains "$OUT" "auto-approve: off"
  run suit plan -C "$P" auto-approve on --for 2h
  assert_rc 0
  assert_contains "$OUT" "auto-approve: on until"
  mkplan "$PL" a
  run suit plan -C "$P" ls all
  assert_contains "$OUT" "auto-approve: on until"
  run suit doctor
  assert_contains "$OUT" "auto-approve is on until"
  run suit plan -C "$P" auto-approve on --for soon
  assert_rc 2
  assert_contains "$OUT" "--for needs a duration like 30m, 8h or 2d"
  run suit plan -C "$P" auto-approve on
  assert_contains "$OUT" "auto-approve: on (no end)"
  run suit plan -C "$P" auto-approve off
  assert_contains "$OUT" "auto-approve: off"
  run suit plan -C "$P" auto-approve
  assert_contains "$OUT" "auto-approve: off"
}

test_auto_approve_that_ended_is_off() {
  local P PL f
  P="$(project p)"
  PL="$(plans_of "$P")"
  load_suit
  f="$(suit_plan_auto_file "$PL")"
  mkdir -p "${f%/*}"
  printf 'since=1\nuntil=%s\n' "$(($(date +%s) - 5))" >"$f"
  assert_eq off "$(suit_plan_auto_state "$PL")"
  mkplan "$PL" w mode=rw
  suit_plan_auto_try "$PL" "$PL/w.md"
  assert_eq queued "$(status_of "$PL/w.md")" "not approved after the end"
}

test_auto_approve_takes_only_writable_plans_without_internet() {
  local P PL
  P="$(project p)"
  PL="$(plans_of "$P")"
  mkplan "$PL" w mode=rw
  mkplan "$PL" net mode=rw network=open
  mkplan "$PL" netro network=open
  mkplan "$PL" bad mode=rw effort=x budget=lots
  mkplan "$PL" d mode=rw status=draft
  load_suit
  suit_plan_auto_try "$PL" "$PL/w.md" # off: nothing happens
  assert_eq queued "$(status_of "$PL/w.md")" "off"
  suit plan -C "$P" auto-approve on >/dev/null
  for id in w net netro bad d; do suit_plan_auto_try "$PL" "$PL/$id.md" >/dev/null; done
  assert_eq approved "$(status_of "$PL/w.md")" "rw, network model"
  assert_eq queued "$(status_of "$PL/net.md")" "network open waits for you"
  assert_eq queued "$(status_of "$PL/netro.md")" "read-only internet waits for you"
  assert_eq queued "$(status_of "$PL/bad.md")" "an invalid plan waits"
  assert_eq draft "$(status_of "$PL/d.md")" "a draft is not requested"
  suit_plan_approved "$PL" "$PL/w.md" || fail "the approval covers the file as it is"
  assert_file_has "$(dirname "$PL")/logs/w.log" "w: auto-approved (auto-approve on since"
  echo "one more line" >>"$PL/w.md" # edited after approval: reset to draft as usual
  assert_contains "$(suit_plan_wait_reason "$PL" "$PL/w.md")" "reset to draft"
}
