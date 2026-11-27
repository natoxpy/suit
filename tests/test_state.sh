# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# Agent state in plan runs: overlays instead of the real folders, and the login copy-back.

# setup_project   a project with images built; sets P, PL and the agent state folders
setup_project() {
  P="$(project p)"
  PL="$(plans_of "$P")"
  build_images
  CLAUDE_CFG="$XDG_DATA_HOME/suit/agents/claude/config"
  OC_SHARE="$XDG_DATA_HOME/suit/agents/opencode/share"
  mkdir -p "$CLAUDE_CFG" "$OC_SHARE/opencode"
  echo "your token" >"$CLAUDE_CFG/.credentials.json"
  echo "your opencode key" >"$OC_SHARE/opencode/auth.json"
}

test_sessions_mount_state_as_it_is() {
  setup_project
  SUIT_NET=open suit -a claude "$P" >/dev/null
  assert_contains "$(agent_call)" "-v $CLAUDE_CFG:/home/node/.claude "
  assert_not_contains "$(agent_call)" ":O,upperdir="
}

test_plan_runs_mount_state_as_overlays() {
  setup_project
  mkplan "$PL" c agent=claude
  mkplan "$PL" o
  suit plan -C "$P" run c >/dev/null
  assert_contains "$(agent_call)" "-v $CLAUDE_CFG:/home/node/.claude:O,upperdir="
  suit plan -C "$P" run o >/dev/null
  local call n
  call="$(agent_call)"
  n="$(grep -o ':O,upperdir=' <<<"$call" | wc -l)"
  assert_eq 5 "$n" "opencode overlays (share, state, cache, dot-opencode, config)"
  assert_contains "$call" "-v $OC_SHARE:/home/node/.local/share:O,upperdir="
}

test_what_a_plan_writes_is_thrown_away() {
  setup_project
  mkplan "$PL" c agent=claude
  FAKE_STATE_WRITE=1 suit plan -C "$P" run c >/dev/null
  [[ ! -e $CLAUDE_CFG/transcript.jsonl ]] || fail "the plan's write reached your state folder"
  assert_eq "your token" "$(cat "$CLAUDE_CFG/.credentials.json")" "your login"
  assert_eq "" "$(ls -A "$XDG_DATA_HOME/suit/tmp")" "left in suit's tmp (overlay layers)"
}

test_a_refreshed_login_is_saved() {
  setup_project
  mkplan "$PL" c agent=claude
  run env FAKE_REFRESH=.credentials.json "$SUIT" plan -C "$P" run c
  assert_eq "token refreshed by the plan" "$(cat "$CLAUDE_CFG/.credentials.json")" "your login"
  assert_file_has "$(dirname "$PL")/logs/c.log" "the plan refreshed the login .credentials.json; saved it"
  assert_eq 600 "$(stat -c %a "$CLAUDE_CFG/.credentials.json")" "login file mode"
}

test_your_newer_login_wins() {
  setup_project
  mkplan "$PL" c agent=claude
  FAKE_REFRESH=.credentials.json FAKE_ALSO_MASTER=1 suit plan -C "$P" run c >/dev/null
  assert_eq "token refreshed by you" "$(cat "$CLAUDE_CFG/.credentials.json")" "your login"
  assert_file_has "$(dirname "$PL")/logs/c.log" "changed during the plan too; kept yours"
}

test_opencode_login_is_saved_too() {
  setup_project
  mkplan "$PL" o
  FAKE_REFRESH=opencode/auth.json suit plan -C "$P" run o >/dev/null
  assert_eq "token refreshed by the plan" "$(cat "$OC_SHARE/opencode/auth.json")" "opencode login"
}

test_no_refresh_leaves_your_login_alone() {
  setup_project
  mkplan "$PL" c agent=claude
  touch -d '1 hour ago' "$CLAUDE_CFG/.credentials.json"
  local before
  before="$(stat -c %Y "$CLAUDE_CFG/.credentials.json")"
  suit plan -C "$P" run c >/dev/null
  assert_eq "$before" "$(stat -c %Y "$CLAUDE_CFG/.credentials.json")" "login file time"
  assert_not_contains "$(cat "$(dirname "$PL")/logs/c.log")" "login"
}
