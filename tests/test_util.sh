# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# Project keys, and the folders `suit run` refuses to mount.

test_project_key_is_name_and_six_hex() {
  load_suit
  local p
  p="$(project my-proj)"
  run suit_project_key "$p"
  assert_rc 0
  [[ $OUT =~ ^my-proj-[0-9a-f]{6}$ ]] || fail "unexpected key: $OUT"
}

test_project_key_follows_symlinks() {
  load_suit
  local p
  p="$(project real)"
  ln -s "$p" "$HOME/link"
  assert_eq "$(suit_project_key "$p")" "$(suit_project_key "$HOME/link")" "key through a symlink"
}

test_refuses_root() {
  run suit /
  assert_rc 1
  assert_contains "$OUT" "it is the root folder"
}

test_refuses_home_and_its_parents() {
  run suit "$HOME"
  assert_rc 1
  assert_contains "$OUT" "your home folder or contains it"
  run suit "$(dirname "$HOME")"
  assert_rc 1
  assert_contains "$OUT" "your home folder or contains it"
}

test_refuses_suit_data_and_config() {
  mkdir -p "$XDG_DATA_HOME/suit/projects"
  run suit "$XDG_DATA_HOME/suit/projects"
  assert_rc 1
  assert_contains "$OUT" "suit's own settings or data"
  run suit "$XDG_CONFIG_HOME/suit"
  assert_rc 1
  assert_contains "$OUT" "suit's own settings or data"
  run suit "$HOME/.local" # contains the data folder
  assert_rc 1
  assert_contains "$OUT" "suit's own settings or data"
}

test_refuses_suit_folders_through_a_symlink() {
  local p
  p="$(project proj)"
  ln -s "$XDG_CONFIG_HOME/suit" "$p/cfg"
  run suit "$p/cfg"
  assert_rc 1
  assert_contains "$OUT" "suit's own settings or data"
}

test_refuses_a_file_and_a_missing_path() {
  touch "$HOME/file.txt"
  run suit "$HOME/file.txt"
  assert_rc 1
  assert_contains "$OUT" "is not a directory"
  run suit "$HOME/nope"
  assert_rc 1
  assert_contains "$OUT" "does not exist"
}

test_accepts_a_project_folder() {
  local p
  p="$(project proj)"
  run suit "$p" # passes the folder checks, then stops: no image is built in the fake podman
  assert_rc 1
  assert_not_contains "$OUT" "refusing"
  assert_contains "$OUT" "not built"
}
