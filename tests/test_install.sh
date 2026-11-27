# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# The install/uninstall round-trip, against the throwaway home: links, the dispatcher unit,
# data and settings left alone or purged, and the refusals. Uses your real GNU Stow if it is
# installed, else the stand-in in tests/fake-stow; systemctl is always the fake one.

if ! command -v stow >/dev/null 2>&1; then PATH="$TESTS/fake-stow:$PATH"; fi

DATA="$XDG_DATA_HOME/suit"
CONF="$XDG_CONFIG_HOME/suit"

# links_into_repo   prints every symlink in the home that points into this repo
links_into_repo() { find "$HOME" -type l -lname "$REPO/*" 2>/dev/null; }

# make_data   gives suit some data and settings, as after using it for a while
make_data() {
  mkdir -p "$DATA/projects/p-123456/plans" "$DATA/guard/approvals" "$DATA/containers/storage" "$XDG_RUNTIME_DIR/suit-containers"
  echo "a plan" >"$DATA/projects/p-123456/plans/a.md"
  echo "SUIT_NET=open" >"$CONF/suit.env"
}

test_install_links_suit_and_the_unit() {
  run "$REPO/install.sh"
  assert_rc 0
  [[ -L $HOME/.local/bin/suit ]] || fail "no ~/.local/bin/suit link"
  [[ -L $HOME/.local/lib/suit/lib/run.sh ]] || fail "lib files are not linked"
  [[ -L $HOME/.config/systemd/user/suit-dispatch.service ]] || fail "the dispatcher unit is not linked"
  [[ ! -e $HOME/.local/lib/suit/base/.gitkeep ]] || fail ".gitkeep files should not be linked"
  [[ -d $CONF ]] || fail "~/.config/suit was not created"
  assert_contains "$(calls)" "systemctl --user daemon-reload"
  assert_not_contains "$(calls)" "enable" "the service must never be enabled by install"
}

test_install_mentions_a_missing_path_entry() {
  run "$REPO/install.sh"
  assert_contains "$OUT" "~/.local/bin is not on your PATH"
  run env PATH="$HOME/.local/bin:$PATH" "$REPO/uninstall.sh" --yes
  run env PATH="$HOME/.local/bin:$PATH" "$REPO/install.sh"
  assert_not_contains "$OUT" "not on your PATH"
}

test_installed_suit_runs_through_its_link() {
  "$REPO/install.sh" >/dev/null
  run "$HOME/.local/bin/suit" help
  assert_rc 0
  assert_contains "$OUT" "compose capabilities into containers"
}

test_uninstall_removes_links_and_keeps_data_and_settings() {
  "$REPO/install.sh" >/dev/null
  make_data
  run "$REPO/install.sh" --uninstall --yes # install.sh passes --uninstall on to uninstall.sh
  assert_rc 0
  assert_contains "$OUT" "your data and settings are left alone"
  assert_eq "" "$(links_into_repo)" "links left in the home"
  assert_file_has "$DATA/projects/p-123456/plans/a.md" "a plan"
  assert_file_has "$CONF/suit.env" "SUIT_NET=open"
}

test_uninstall_stops_and_disables_an_enabled_service() {
  "$REPO/install.sh" >/dev/null
  systemctl --user enable --now suit-dispatch
  run "$REPO/uninstall.sh" --yes
  assert_rc 0
  assert_contains "$OUT" "stop and disable the dispatcher service"
  assert_contains "$(calls)" "systemctl --user disable --now suit-dispatch"
  [[ ! -e $HOME/.config/systemd/user/default.target.wants/suit-dispatch.service ]] ||
    fail "the service's enable link is still there"
}

test_reinstall_finds_the_old_data() {
  "$REPO/install.sh" >/dev/null
  make_data
  "$REPO/uninstall.sh" --yes >/dev/null
  run "$REPO/install.sh"
  assert_rc 0
  run "$HOME/.local/bin/suit" plan -C "$(project p2)" ls
  assert_rc 0
  assert_file_has "$DATA/projects/p-123456/plans/a.md" "a plan"
}

test_purge_data_deletes_data_and_runroot() {
  "$REPO/install.sh" >/dev/null
  make_data
  run "$REPO/uninstall.sh" --purge-data --yes
  assert_rc 0
  assert_contains "$OUT" "data deleted."
  [[ ! -e $DATA ]] || fail "the data folder is still there"
  [[ ! -e $XDG_RUNTIME_DIR/suit-containers ]] || fail "the runroot is still there"
  assert_contains "$(calls)" "unshare rm -rf -- $DATA" # image layers need podman unshare
  assert_file_has "$CONF/suit.env" "SUIT_NET=open"  # settings were not asked for
}

test_purge_config_deletes_settings_only() {
  "$REPO/install.sh" >/dev/null
  make_data
  run "$REPO/uninstall.sh" --purge-config --yes
  assert_rc 0
  [[ ! -e $CONF ]] || fail "the settings folder is still there"
  assert_file_has "$DATA/projects/p-123456/plans/a.md" "a plan"
}

test_purge_refuses_a_folder_that_is_not_suits() {
  "$REPO/install.sh" >/dev/null
  mkdir -p "$HOME/precious"
  echo "keep me" >"$HOME/precious/file"
  echo "SUIT_DATA=$HOME/precious" >"$CONF/suit.env"
  run "$REPO/uninstall.sh" --purge-data --yes
  assert_rc 1
  assert_contains "$OUT" "does not look like suit's data folder"
  assert_file_has "$HOME/precious/file" "keep me"
  [[ -L $HOME/.local/bin/suit ]] || fail "the links were removed although uninstall refused"
}

test_purge_refuses_while_containers_run() {
  "$REPO/install.sh" >/dev/null
  make_data
  mkdir -p "$FAKE_DIR/alive"
  touch "$FAKE_DIR/alive/suit-plan-a" # a plan run is going
  run "$REPO/uninstall.sh" --purge-data --yes
  assert_rc 1
  assert_contains "$OUT" "suit containers are still running"
  [[ -d $DATA ]] || fail "data deleted while a container runs"
}

test_purge_config_refuses_a_missing_folder() {
  "$REPO/install.sh" >/dev/null
  rm -rf "$CONF"
  run "$REPO/uninstall.sh" --purge-config --yes
  assert_rc 1
  assert_contains "$OUT" "not found or unsafe"
}

test_uninstall_asks_first_and_no_cancels() {
  "$REPO/install.sh" >/dev/null
  make_data
  run bash -c "echo no | '$REPO/uninstall.sh' --purge-data"
  assert_rc 1
  assert_contains "$OUT" "Cancelled."
  [[ -L $HOME/.local/bin/suit ]] || fail "links removed after answering no"
  [[ -d $DATA ]] || fail "data deleted after answering no"
}

test_uninstall_rejects_unknown_options() {
  run "$REPO/uninstall.sh" --purge-everything
  assert_rc 2
  assert_contains "$OUT" "unknown option"
}
