# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# Roles (roles.sh): prepared agents. `suit --as <role>` and `as:` in plans add the role's text to
# the instructions and use its header as defaults. In plans a role never sets mode or network.

ROLES="$XDG_CONFIG_HOME/suit/roles"

# setup_project   a project with images built; sets P and PL
setup_project() {
  P="$(project p)"
  PL="$(plans_of "$P")"
  build_images
}

# myrole NAME [key=value...] -- TEXT LINES...   writes your role NAME
myrole() {
  local name="$1" kv
  shift
  mkdir -p "$ROLES"
  {
    echo "---"
    while (($#)) && [[ $1 != -- ]]; do
      kv="$1"
      printf '%s: %s\n' "${kv%%=*}" "${kv#*=}"
      shift
    done
    echo "---"
    shift || true
    printf '%s\n' "$@"
  } >"$ROLES/$name.md"
}

# a tester role for claude with every default set
tester_role() {
  myrole tester agent=claude model=opus effort=high mode=rw network=none capabilities=pdf -- \
    "Tests things for the tests." "Second line of the role's text."
}

# ---------------------------------------------------------------- role files

test_shipped_roles_are_valid_and_listed() {
  load_suit
  assert_eq "" "$(suit_role_check planner)" "planner has no problems"
  assert_eq "" "$(suit_role_check reviewer)" "reviewer has no problems"
  assert_eq "" "$(suit_role_check fanout)" "fanout has no problems"
  run suit list
  assert_contains "$OUT" "Roles (suit --as <role>, or as: in a plan)"
  assert_contains "$OUT" "planner      shipped  Plans work for other agents"
  assert_contains "$OUT" "reviewer     shipped  Checks finished work"
  assert_contains "$OUT" "fanout       shipped  A planner that splits work"
}

test_your_role_wins_and_a_role_needs_no_header() {
  load_suit
  mkdir -p "$ROLES"
  printf 'My own planner.\nDo it my way.\n' >"$ROLES/planner.md"
  assert_eq "$ROLES/planner.md" "$(suit_role_file planner)" "your file"
  assert_eq "My own planner." "$(suit_role_desc planner)" "description"
  assert_eq "My own planner."$'\n'"Do it my way." "$(suit_role_body planner)" "a file without header is all text"
  run suit list
  assert_contains "$OUT" "planner      yours    My own planner."
}

test_broken_and_unknown_roles_are_refused() {
  setup_project
  run suit --as nosuch "$P"
  assert_rc 2
  assert_contains "$OUT" "role 'nosuch': no role 'nosuch'. Roles: fanout planner reviewer"
  myrole bad mode=maybe colour=red capabilities=nosuch -- "Bad."
  run suit --as bad "$P"
  assert_rc 2
  assert_contains "$OUT" "unknown header field 'colour'"
  assert_contains "$OUT" "mode: must be ro or rw, not 'maybe'"
  assert_contains "$OUT" "unknown capability 'nosuch'"
  run suit doctor
  assert_contains "$OUT" "warn role bad ("
}

# ---------------------------------------------------------------- suit run --as

test_as_adds_the_roles_text_last() {
  setup_project
  suit --as planner "$P" >/dev/null 2>&1
  local ins
  ins="$(cat "$FAKE_DIR/instructions")"
  assert_contains "$ins" "# Your role: planner"
  assert_contains "$ins" "You are the planner."
  [[ $ins == *"# Roles for plans"*"# Your role: planner"* ]] || fail "the role should come after everything else"
  assert_not_contains "${ins#*# Your role: planner}" "mode: ro" "the role's header is not part of its text"
  suit "$P" >/dev/null 2>&1
  assert_not_contains "$(cat "$FAKE_DIR/instructions")" "# Your role:" "no role without --as"
}

test_instructions_list_the_roles_for_plans() {
  setup_project
  myrole tester -- "Tests things for the tests."
  suit "$P" >/dev/null 2>&1
  assert_file_has "$FAKE_DIR/instructions" "# Roles for plans"
  assert_file_has "$FAKE_DIR/instructions" "- planner: Plans work for other agents"
  assert_file_has "$FAKE_DIR/instructions" "- tester: Tests things for the tests."
  assert_file_has "$FAKE_DIR/instructions" "A role does not change a plan's mode or network"
}

test_role_header_gives_defaults_and_your_flags_win() {
  setup_project
  tester_role
  suit mix -a claude pdf >/dev/null 2>&1
  run suit --as tester "$P"
  assert_rc 0
  local call
  call="$(agent_call)"
  assert_contains "$call" "localhost/suit-claude-pdf" "the role's agent and capabilities"
  assert_contains "$call" "--model opus --effort high"
  assert_contains "$call" "-v $P:/workspace:rw" "the role's mode"
  assert_contains "$call" "--network=none" "the role's network"
  run suit --as tester -r -n open -m sonnet "$P"
  call="$(agent_call)"
  assert_contains "$call" "--model sonnet --effort high"
  assert_contains "$call" "-v $P:/workspace:ro"
  assert_not_contains "$call" "--network=none"
}

test_role_capabilities_add_to_yours() {
  setup_project
  tester_role
  suit mix -a claude openscad pdf >/dev/null 2>&1
  run suit --as tester openscad "$P"
  assert_rc 0
  assert_contains "$(agent_call)" "localhost/suit-claude-openscad-pdf"
}

test_role_model_is_dropped_for_another_agent() {
  setup_project
  tester_role
  suit mix -a opencode pdf >/dev/null 2>&1
  run suit --as tester -a opencode "$P"
  assert_rc 0
  assert_contains "$OUT" "role tester's model opus and effort high are for claude; opencode uses its own default"
  assert_contains "$(agent_call)" "localhost/suit-opencode-pdf"
}

# ---------------------------------------------------------------- roles in plans

test_plan_as_takes_the_roles_agent_model_and_capabilities() {
  setup_project
  tester_role
  mkplan "$PL" a as=tester
  run suit plan -C "$P" run a
  assert_rc 0
  assert_contains "$OUT" "a: starting (claude opus, as tester, ro, network model)"
  local call
  call="$(agent_call)"
  assert_contains "$call" "localhost/suit-claude-pdf" "built for the plan, with the role's capabilities"
  assert_contains "$call" "--model opus --effort high"
  assert_file_has "$FAKE_DIR/instructions" "# Your role: tester"
  # The plan's own fields win.
  mkplan "$PL" b as=tester model=sonnet capabilities=openscad
  run suit plan -C "$P" run b
  call="$(agent_call)"
  assert_contains "$call" "--model sonnet --effort high"
  assert_contains "$call" "localhost/suit-claude-openscad-pdf" "capabilities add up"
}

test_plan_never_takes_mode_or_network_from_its_role() {
  setup_project
  myrole wide mode=rw network=open -- "Wants everything."
  mkplan "$PL" a as=wide
  run suit plan -C "$P" run a
  assert_rc 0 # read-only by its own header: runs without approval
  local call
  call="$(agent_call)"
  assert_contains "$call" "-v $P:/workspace:ro"
  assert_contains "$call" "--network suit-internal"
}

test_plan_with_a_missing_role_is_blocked() {
  setup_project
  mkplan "$PL" a as=nosuch
  run suit doctor
  assert_contains "$OUT" "1 plan(s) whose as: names a missing or broken role"
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "blocked: role 'nosuch': no role 'nosuch'"
  assert_eq blocked "$(status_of "$PL/a.md")" "status"
  mkplan "$PL" b "as=Not A Name"
  run suit plan -C "$P" run b
  assert_contains "$OUT" "as: must be a role name"
}

test_the_roles_agent_shows_in_ls_and_holds_its_plans() {
  setup_project
  myrole clauder agent=claude -- "Uses claude."
  mkplan "$PL" a as=clauder
  run suit plan -C "$P" ls
  assert_contains "$OUT" "claude"
  mkdir -p "$XDG_DATA_HOME/suit/guard/dispatch/hold"
  printf 'key=claude\nkind=limit\nuntil=4102444800\nminutes=30\nreason=usage limit\nplans=\n' \
    >"$XDG_DATA_HOME/suit/guard/dispatch/hold/claude"
  run suit plan -C "$P" run a
  assert_rc 1
  assert_contains "$OUT" "claude is held"
}
