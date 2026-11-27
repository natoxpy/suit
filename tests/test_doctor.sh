# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# suit doctor: the host checks for plans and the dispatcher. (--deep starts real containers and
# is not tested here.)

# plan_checks   runs suit doctor and keeps only its "plans and dispatcher" section in OUT
plan_checks() {
  run suit doctor
  OUT="$(sed -n '/^plans and dispatcher/,/^$/p' <<<"$OUT")"
}

test_clean_setup_has_no_warnings() {
  build_images
  mkplan "$(plans_of "$(project p)")" a
  plan_checks
  assert_contains "$OUT" "ok   guard folder is private (mode 700)"
  assert_contains "$OUT" "ok   proxy image built"
  assert_contains "$OUT" "ok   projects and plans look consistent"
  assert_contains "$OUT" "ok   dispatcher not running"
  assert_not_contains "$OUT" "FAIL"
}

test_missing_proxy_image_fails() {
  plan_checks
  assert_contains "$OUT" "FAIL proxy image not built"
  run suit doctor
  assert_rc 1
}

test_guard_folder_is_made_private_again() {
  build_images
  mkdir -p "$XDG_DATA_HOME/suit/guard"
  chmod 755 "$XDG_DATA_HOME/suit/guard"
  plan_checks
  assert_contains "$OUT" "guard folder is private (mode 700)"
}

test_reports_every_kind_of_plan_problem() {
  local p pl key
  build_images
  p="$(project p)"
  pl="$(plans_of "$p")"
  key="$(basename "$(dirname "$pl")")"
  plans_of "$(project gone)" >/dev/null
  rmdir "$HOME/gone"                               # a project folder that no longer exists
  mkplan "$pl" bad mode=rx                         # invalid header
  mkplan "$pl" stuck status=in-progress            # running, but no container
  touch -d '5 minutes ago' "$pl/stuck.md"
  ln -s /etc/hostname "$pl/evil.md"                # a planted symlink
  mkdir -p "$XDG_DATA_HOME/suit/guard/approvals/$key"
  echo h >"$XDG_DATA_HOME/suit/guard/approvals/$key/vanished" # approval without its plan
  suit dispatch pause >/dev/null
  plan_checks
  assert_contains "$OUT" "1 project folder(s) no longer exist"
  assert_contains "$OUT" "1 plan(s) with an invalid header"
  assert_contains "$OUT" "1 plan(s) in-progress with no container"
  assert_contains "$OUT" "1 symlink(s) in plans folders"
  assert_contains "$OUT" "approvals/$key/vanished"
  assert_contains "$OUT" "dispatcher is paused"
  assert_not_contains "$OUT" "look consistent"
}

test_reports_a_running_dispatcher() {
  build_images
  fast_dispatch
  start_dispatcher
  plan_checks
  assert_contains "$OUT" "ok   dispatcher running (pid"
  stop_dispatcher
}
