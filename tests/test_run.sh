# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# suit run: from arguments to the podman command, the instructions, the network and cleanup.
# Network mode is 'open' unless a test is about the network, to keep the calls simple.

# ---------------------------------------------------------------- mounts and mode

test_project_is_read_only_by_default_and_rw_with_w() {
  local p
  p="$(project p)"
  build_images
  SUIT_NET=open suit "$p" >/dev/null
  assert_contains "$(agent_call)" "-v $p:/workspace:ro"
  SUIT_NET=open suit -w "$p" >/dev/null
  assert_contains "$(agent_call)" "-v $p:/workspace:rw"
}

test_sub_paths_ro_and_rw() {
  local p
  p="$(project p)"
  mkdir -p "$p/src" "$p/docs"
  build_images
  SUIT_NET=open suit -w -R docs "$p" >/dev/null
  assert_contains "$(agent_call)" "-v $p/docs:/workspace/docs:ro"
  SUIT_NET=open suit -W src "$p" >/dev/null
  assert_contains "$(agent_call)" "-v $p/src:/workspace/src:rw"
}

test_sub_path_must_be_inside_the_project() {
  local p
  p="$(project p)"
  project other >/dev/null
  build_images
  run env SUIT_NET=open "$SUIT" -W "$HOME/other" "$p"
  assert_rc 1
  assert_contains "$OUT" "is not inside"
}

test_scratch_plans_and_tools_are_mounted() {
  local p call
  p="$(project p)"
  build_images
  SUIT_NET=open suit "$p" >/dev/null
  call="$(agent_call)"
  assert_contains "$call" ":/scratch "
  assert_contains "$call" ":/plans "
  assert_contains "$call" ":/plans/_template.md:ro"
  assert_contains "$call" ":/usr/local/bin/plan-wait:ro"
  assert_contains "$call" ":/usr/local/bin/plan-new:ro"
}

test_hardening_flags_are_always_there() {
  local p call
  p="$(project p)"
  build_images
  SUIT_NET=open suit "$p" >/dev/null
  call="$(agent_call)"
  assert_contains "$call" "--cap-drop ALL"
  assert_contains "$call" "--security-opt no-new-privileges"
  assert_contains "$call" "--userns=keep-id"
}

# ---------------------------------------------------------------- what runs

test_x_runs_a_command_or_bash() {
  local p
  p="$(project p)"
  build_images
  SUIT_NET=open suit -x "$p" -- echo hi >/dev/null
  assert_contains "$(agent_call)" "localhost/suit-opencode echo hi"
  SUIT_NET=open suit -x "$p" >/dev/null
  [[ "$(agent_call)" == *"localhost/suit-opencode bash" ]] || fail "bare -x should run bash: $(agent_call)"
}

test_headless_runs_the_headless_command_and_needs_a_task() {
  local p
  p="$(project p)"
  build_images
  SUIT_NET=open SUIT_HEADLESS=1 suit -a claude "$p" "say hi" >/dev/null
  assert_contains "$(agent_call)" "localhost/suit-claude claude -p say hi"
  run env SUIT_NET=open SUIT_HEADLESS=1 "$SUIT" -a claude "$p"
  assert_rc 2
  assert_contains "$OUT" "headless mode needs a task"
}

test_container_name_from_suit_name() {
  local p
  p="$(project p)"
  build_images
  SUIT_NET=open SUIT_NAME=my-box suit "$p" >/dev/null
  assert_contains "$(agent_call)" "--name my-box"
}

test_unknown_agent_and_missing_image() {
  local p
  p="$(project p)"
  run env SUIT_NET=open "$SUIT" -a nosuch "$p"
  assert_rc 1
  assert_contains "$OUT" "unknown agent 'nosuch'"
  run env SUIT_NET=open "$SUIT" "$p" # nothing built yet
  assert_rc 1
  assert_contains "$OUT" "Run: suit rebuild opencode"
}

# ---------------------------------------------------------------- model and effort

test_claude_model_and_effort() {
  local p
  p="$(project p)"
  build_images
  SUIT_NET=open suit -a claude -m sonnet -e low "$p" >/dev/null
  assert_contains "$(agent_call)" "claude --model sonnet --effort low"
}

test_opencode_model_and_effort_headless() {
  local p
  p="$(project p)"
  build_images
  SUIT_NET=open SUIT_HEADLESS=1 suit -a opencode -m local/qwen -e high "$p" "do it" >/dev/null
  assert_contains "$(agent_call)" "opencode run --model local/qwen#high do it"
}

test_opencode_interactive_ignores_model_with_a_note() {
  local p
  p="$(project p)"
  build_images
  run env SUIT_NET=open "$SUIT" -a opencode -m local/qwen "$p"
  assert_rc 0
  assert_contains "$OUT" "interactive opencode has no model flag"
  assert_not_contains "$(agent_call)" "--model"
}

test_opencode_effort_needs_a_model_with_a_provider() {
  local p
  p="$(project p)"
  build_images
  run env SUIT_NET=open SUIT_HEADLESS=1 "$SUIT" -a opencode -e high "$p" "x"
  assert_rc 1
  assert_contains "$OUT" "needs -m provider/model"
  run env SUIT_NET=open SUIT_HEADLESS=1 "$SUIT" -a opencode -m qwen "$p" "x"
  assert_rc 1
  assert_contains "$OUT" "written provider/model, e.g. local/qwen"
}

# ---------------------------------------------------------------- capabilities

test_capability_words_pick_the_mix_image() {
  local p
  p="$(project p)"
  build_images
  run env SUIT_NET=open "$SUIT" pdf "$p"
  assert_rc 1
  assert_contains "$OUT" "Run: suit mix -a opencode pdf"
  suit mix pdf >/dev/null 2>&1
  SUIT_NET=open suit pdf "$p" >/dev/null
  assert_contains "$(agent_call)" "localhost/suit-opencode-pdf"
}

# ---------------------------------------------------------------- instructions

test_instructions_say_mode_mounts_network_and_plans() {
  local p
  p="$(project p)"
  build_images
  SUIT_NET=open suit "$p" >/dev/null
  assert_file_has "$FAKE_DIR/instructions" "mounted READ-ONLY this session"
  assert_file_has "$FAKE_DIR/instructions" "Internet works."
  assert_file_has "$FAKE_DIR/instructions" "# Plans"
  assert_file_has "$FAKE_DIR/instructions" "# Agents and models for plans"
  SUIT_NET=open suit -w "$p" >/dev/null
  assert_file_has "$FAKE_DIR/instructions" "mounted WRITABLE this session"
}

test_instructions_list_capabilities() {
  local p
  p="$(project p)"
  build_images
  suit mix pdf >/dev/null 2>&1
  SUIT_NET=open suit pdf "$p" >/dev/null
  assert_file_has "$FAKE_DIR/instructions" "# Capabilities this session"
  assert_file_has "$FAKE_DIR/instructions" "## pdf"
}

test_instructions_list_every_capability_for_plans() {
  local p
  p="$(project p)"
  build_images
  mkdir -p "$XDG_CONFIG_HOME/suit/capabilities/mytool"
  echo "USER 1000:1000" >"$XDG_CONFIG_HOME/suit/capabilities/mytool/Dockerfile"
  printf 'My own tool for tests\nMore text that is not listed.\n' >"$XDG_CONFIG_HOME/suit/capabilities/mytool/capability.md"
  SUIT_NET=open suit "$p" >/dev/null # a session without capabilities still learns them all
  assert_file_has "$FAKE_DIR/instructions" "# Capabilities for plans"
  assert_file_has "$FAKE_DIR/instructions" "- pdf: $(head -n 1 "$SUIT_LIB/capabilities/pdf/capability.md")"
  assert_file_has "$FAKE_DIR/instructions" "- mytool: My own tool for tests"
  assert_file_has "$FAKE_DIR/instructions" 'Pick capabilities: from "Capabilities for plans"'
  local n
  n="$(grep -c '^- ' <(sed -n '/^# Capabilities for plans/,/^#/p' "$FAKE_DIR/instructions"))"
  assert_eq "$(($(ls -d "$SUIT_LIB"/capabilities/*/ | wc -l) + 1))" "$n" "one line per capability, shipped and yours"
}

test_instructions_say_not_to_work_around_refusals_and_opencode_plan_mode() {
  local p
  p="$(project p)"
  build_images
  suit "$p" >/dev/null 2>&1 # opencode, the default agent
  assert_file_has "$FAKE_DIR/instructions" "## When something refuses"
  assert_file_has "$FAKE_DIR/instructions" "do not get the same result another way"
  assert_file_has "$FAKE_DIR/instructions" "have nothing to do with opencode's own Plan mode"
  suit -a claude "$p" >/dev/null 2>&1
  assert_file_has "$FAKE_DIR/instructions" "## When something refuses"
  assert_not_contains "$(cat "$FAKE_DIR/instructions")" "opencode's own Plan mode" "claude's instructions"
}

test_instructions_name_the_workspace_folder_but_not_its_path() {
  local p
  p="$(project myproject)"
  build_images
  suit "$p" >/dev/null 2>&1
  assert_file_has "$FAKE_DIR/instructions" '/workspace: the project (read-only). On the host this folder is named "myproject".'
  assert_not_contains "$(cat "$FAKE_DIR/instructions")" "$HOME" "the host path"
}

test_your_notes_replace_the_shipped_ones() {
  local p
  p="$(project p)"
  build_images
  mkdir -p "$XDG_CONFIG_HOME/suit/notes"
  echo "MY OWN BASE NOTES" >"$XDG_CONFIG_HOME/suit/notes/base.md"
  SUIT_NET=open suit "$p" >/dev/null
  assert_file_has "$FAKE_DIR/instructions" "MY OWN BASE NOTES"
}

# ---------------------------------------------------------------- network

test_network_none() {
  local p
  p="$(project p)"
  build_images
  run env SUIT_NET=none "$SUIT" "$p"
  assert_contains "$OUT" "the agent cannot reach its model"
  assert_contains "$(agent_call)" "--network=none"
  assert_file_has "$FAKE_DIR/instructions" "No network at all."
}

test_network_open_starts_no_proxy() {
  local p
  p="$(project p)"
  build_images
  SUIT_NET=open suit "$p" >/dev/null
  assert_not_contains "$(grep '^run ' "$FAKE_DIR/calls")" " -d " "podman runs"
  assert_not_contains "$(agent_call)" "--network"
}

test_network_model_uses_a_proxy_and_removes_it() {
  local p call
  p="$(project p)"
  build_images
  SUIT_NET_ALLOW="docs.python.org" suit -a claude "$p" >/dev/null
  call="$(agent_call)"
  assert_contains "$call" "--network suit-internal"
  assert_contains "$call" "HTTPS_PROXY=http://10.89.0.5:8888"
  assert_contains "$call" "https_proxy=http://10.89.0.5:8888"
  assert_contains "$(calls)" "network create --internal suit-internal"
  assert_contains "$(calls)" "--network suit-egress --network suit-internal"
  assert_contains "$(calls)" "rm -f -t 0 suit-proxy-"
  assert_file_has "$FAKE_DIR/instructions" "- api.anthropic.com"
  assert_file_has "$FAKE_DIR/instructions" "- docs.python.org"
}

test_hosts_allowed_for_one_agent_only() {
  local p
  p="$(project p)"
  build_images
  {
    echo 'SUIT_NET_ALLOW="all.example.com"'
    echo 'SUIT_NET_ALLOW_claude="claude.example.com *.claude.example.org"'
  } >>"$XDG_CONFIG_HOME/suit/suit.env"
  suit -a claude "$p" >/dev/null 2>&1
  assert_file_has "$FAKE_DIR/instructions" "- all.example.com"
  assert_file_has "$FAKE_DIR/instructions" "- claude.example.com"
  assert_file_has "$FAKE_DIR/instructions" "- *.claude.example.org"
  suit -a opencode "$p" >/dev/null 2>&1
  assert_file_has "$FAKE_DIR/instructions" "- all.example.com"
  assert_not_contains "$(cat "$FAKE_DIR/instructions")" "claude.example.com" "opencode does not get claude's hosts"
}

test_network_model_needs_the_proxy_image() {
  local p
  p="$(project p)"
  build_images
  rm -rf "$FAKE_DIR/images/localhost_suit-proxy"
  run "$SUIT" "$p"
  assert_rc 1
  assert_contains "$OUT" "Run: suit rebuild proxy"
}

test_unknown_network_mode() {
  local p
  p="$(project p)"
  run "$SUIT" -n web "$p"
  assert_rc 2
  assert_contains "$OUT" "unknown network mode 'web'"
}

# ---------------------------------------------------------------- cleanup

test_temp_folders_are_removed() {
  local p
  p="$(project p)"
  build_images
  suit "$p" >/dev/null
  assert_eq "" "$(ls -A "$XDG_DATA_HOME/suit/tmp")" "left in suit's tmp"
}

test_temp_folders_are_removed_after_a_failure_too() {
  local p
  p="$(project p)"
  build_images
  run env SUIT_HEADLESS=1 "$SUIT" -a opencode -e high "$p" "x" # fails in runner_model_args
  assert_rc 1
  assert_eq "" "$(ls -A "$XDG_DATA_HOME/suit/tmp")" "left in suit's tmp"
}

test_claude_rejects_an_unknown_effort() {
  local p
  p="$(project p)"
  build_images
  run env SUIT_NET=open "$SUIT" -a claude -e none "$p"
  assert_rc 1
  assert_contains "$OUT" "claude's effort is low, medium, high, xhigh or max, not 'none'"
  assert_not_contains "$(calls)" "claude --effort" "a container started anyway"
}

test_screenshots_folder_is_mounted_with_a_note() {
  local p
  p="$(project p)"
  mkdir -p "$HOME/shots"
  build_images
  SUIT_NET=open SUIT_SCREENSHOTS="$HOME/shots" suit "$p" >/dev/null
  assert_contains "$(agent_call)" "-v $HOME/shots:/screenshots:ro"
  assert_file_has "$FAKE_DIR/instructions" "latest.png, if there, is the newest"
}

# ---------------------------------------------------------------- the journal

test_containers_and_podman_events_stay_out_of_the_journal() {
  local p
  p="$(project p)"
  build_images
  suit "$p" >/dev/null 2>&1
  assert_contains "$(agent_call)" "--log-driver none" "the agent's output"
  assert_contains "$(grep -- ' -d ' "$FAKE_DIR/calls" | tail -n 1)" "--log-driver none" "the proxy"
  assert_file_has "$FAKE_DIR/globals" "--events-backend none"
  rm -f "$FAKE_DIR/globals"
  SUIT_PODMAN_QUIET=0 suit "$p" >/dev/null 2>&1
  assert_not_contains "$(agent_call)" "--log-driver" "SUIT_PODMAN_QUIET=0"
  [[ ! -s $FAKE_DIR/globals ]] || fail "SUIT_PODMAN_QUIET=0 should pass no --events-backend"
}

test_instructions_say_when_auto_approve_is_on() {
  local P
  P="$(project p)"
  build_images
  suit "$P" >/dev/null 2>&1
  assert_not_contains "$(cat "$FAKE_DIR/instructions")" "Auto-approve" "off: not mentioned"
  suit plan -C "$P" auto-approve on --for 2h >/dev/null
  suit "$P" >/dev/null 2>&1
  assert_file_has "$FAKE_DIR/instructions" "## Auto-approve is on"
  assert_file_has "$FAKE_DIR/instructions" "for this project, until "
  assert_file_has "$FAKE_DIR/instructions" "Plans with network: open still wait for the user's approval."
  suit plan -C "$P" auto-approve on >/dev/null
  suit "$P" >/dev/null 2>&1
  assert_file_has "$FAKE_DIR/instructions" "for this project, with no end set:"
}
