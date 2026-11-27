# shellcheck disable=SC2154  # OUT and RC are set by run() in lib.sh, which sources this file
# Building images: rebuild, --fresh, mixes, labels and the reasons an image is stale.

# own_lib   copies suit's lib folder into the temp home and points SUIT_LIB at it, so a test
# can edit Dockerfiles without touching the repo
own_lib() {
  cp -r "$SUIT_LIB" "$HOME/lib"
  export SUIT_LIB="$HOME/lib"
}

# builds   prints the tags built so far, in order
builds() { grep '^build ' "$FAKE_DIR/calls" | grep -oE -- '-t [^ ]+' | cut -c4-; }

test_rebuild_builds_base_proxy_and_every_agent() {
  build_images
  assert_eq "localhost/suit-base
localhost/suit-proxy
localhost/suit-claude
localhost/suit-opencode" "$(builds)" "built images"
}

test_every_image_gets_its_inputs_label() {
  build_images
  assert_contains "$(calls)" "--label suit.inputs.base="
  assert_contains "$(calls)" "--label suit.inputs.proxy="
  assert_contains "$(calls)" "--label suit.inputs.runner="
}

test_fresh_skips_the_cache_pulls_only_the_base_and_prunes() {
  suit rebuild --fresh >/dev/null 2>&1
  local base others
  base="$(grep '^build .*-t localhost/suit-base ' "$FAKE_DIR/calls")"
  others="$(grep '^build ' "$FAKE_DIR/calls" | grep -v -- '-t localhost/suit-base ')"
  assert_contains "$base" "--no-cache"
  assert_contains "$base" "--pull=always"
  assert_contains "$others" "--no-cache"
  assert_not_contains "$others" "--pull"
  assert_contains "$(calls)" "image prune -f"
}

test_rebuild_without_fresh_uses_the_cache() {
  build_images
  assert_not_contains "$(calls)" "--no-cache"
  assert_not_contains "$(calls)" "image prune"
}

test_rebuild_rejects_bad_arguments() {
  run suit rebuild --bogus
  assert_rc 2
  run suit rebuild base proxy
  assert_rc 2
  run suit rebuild nosuch
  assert_rc 64
  assert_contains "$OUT" "unknown target 'nosuch'"
}

test_mix_builds_the_mix_and_the_agent_on_top() {
  build_images
  suit mix pdf node >/dev/null 2>&1
  assert_contains "$(builds)" "localhost/suit-mix-node-pdf"
  assert_contains "$(builds)" "localhost/suit-opencode-node-pdf"
  assert_contains "$(calls)" "--build-arg BASE=localhost/suit-mix-node-pdf"
}

test_mix_refuses_unknown_and_badly_named_capabilities() {
  build_images
  run suit mix nosuch
  assert_rc 1
  assert_contains "$OUT" "unknown capability 'nosuch'"
  run suit mix Bad-Name
  assert_rc 2
}

test_remove_deletes_the_mix() {
  build_images
  suit mix pdf >/dev/null 2>&1
  run suit remove pdf
  assert_rc 0
  assert_contains "$OUT" "removed localhost/suit-opencode-pdf"
  run suit remove pdf
  assert_rc 1
}

# ---------------------------------------------------------------- stale

test_nothing_is_stale_after_a_build() {
  build_images
  suit mix pdf >/dev/null 2>&1
  run suit list
  assert_not_contains "$OUT" "stale"
}

test_changed_capability_makes_its_mix_stale() {
  build_images
  suit mix pdf >/dev/null 2>&1
  suit mix node >/dev/null 2>&1
  mkdir -p "$XDG_CONFIG_HOME/suit/capabilities"
  cp -r "$SUIT_LIB/capabilities/pdf" "$XDG_CONFIG_HOME/suit/capabilities/" # your own copy wins
  echo "RUN true" >>"$XDG_CONFIG_HOME/suit/capabilities/pdf/Dockerfile"
  run suit list
  assert_contains "$OUT" "opencode + pdf                     1GB  (stale: capabilities changed)"
  assert_not_contains "$(grep 'opencode + node' <<<"$OUT")" "stale" "the node mix"
}

test_changed_runner_dockerfile_makes_its_images_stale() {
  own_lib
  build_images
  echo "# changed" >>"$SUIT_LIB/runners/claude/Dockerfile"
  run suit list
  assert_contains "$(grep 'claude (no capabilities)' <<<"$OUT")" "(stale: claude changed)"
  assert_not_contains "$(grep 'opencode (no capabilities)' <<<"$OUT")" "stale" "opencode"
}

test_files_not_in_the_image_do_not_make_it_stale() {
  own_lib
  build_images
  echo "# note" >>"$SUIT_LIB/runners/claude/runner.sh"
  echo "- note" >>"$SUIT_LIB/runners/claude/models.md"
  run suit list
  assert_not_contains "$OUT" "stale"
}

test_copied_proxy_config_counts_as_a_build_file() {
  own_lib
  build_images
  echo "# changed" >>"$SUIT_LIB/proxy/tinyproxy.conf"
  run suit list
  assert_contains "$OUT" "Stale shared images: proxy (build files changed)"
}

test_new_base_makes_everything_on_it_stale() {
  build_images
  suit rebuild base >/dev/null 2>&1
  run suit list
  assert_contains "$(grep 'claude (no capabilities)' <<<"$OUT")" "(stale: base changed)"
  assert_contains "$OUT" "proxy (base changed)"
}

test_rebuild_mixes_rebuilds_only_stale_ones() {
  build_images
  suit mix pdf >/dev/null 2>&1
  suit mix node >/dev/null 2>&1
  mkdir -p "$XDG_CONFIG_HOME/suit/capabilities"
  cp -r "$SUIT_LIB/capabilities/pdf" "$XDG_CONFIG_HOME/suit/capabilities/"
  echo "RUN true" >>"$XDG_CONFIG_HOME/suit/capabilities/pdf/Dockerfile"
  : >"$FAKE_DIR/calls"
  run suit rebuild mixes
  assert_contains "$OUT" "rebuilding: opencode + pdf"
  assert_not_contains "$OUT" "node"
  run suit list
  assert_not_contains "$OUT" "stale"
}

test_run_notes_a_stale_image() {
  local p
  p="$(project p)"
  build_images
  suit rebuild base >/dev/null 2>&1
  run env SUIT_NET=open "$SUIT" "$p"
  assert_contains "$OUT" "note: image localhost/suit-opencode is stale (base changed)"
}

# ---------------------------------------------------------------- shipped capabilities

test_every_shipped_capability_is_well_formed() {
  local d name
  for d in "$SUIT_LIB"/capabilities/*/; do
    name="$(basename "$d")"
    [[ $name =~ ^[a-z0-9_]+$ ]] || fail "$name: names use a-z, 0-9 and _ only"
    [[ -s $d/capability.md ]] || fail "$name: no capability.md"
    [[ -s $d/Dockerfile ]] || fail "$name: no Dockerfile"
    ! grep -q '^FROM' "$d/Dockerfile" || fail "$name: a fragment has no FROM line"
    [[ "$(grep -v '^[[:space:]]*$' "$d/Dockerfile" | tail -n 1)" == "USER 1000:1000" ]] ||
      fail "$name: the fragment must end as the normal user (USER 1000:1000)"
  done
}

test_java17_and_libre_are_listed_and_mix() {
  build_images
  run suit list
  assert_contains "$OUT" "java17"
  assert_contains "$OUT" "Java 17 (OpenJDK)"
  assert_contains "$OUT" "LibreOffice (headless)"
  suit mix java17 libre >/dev/null 2>&1
  assert_contains "$(builds)" "localhost/suit-opencode-java17-libre"
  local p
  p="$(project p)"
  SUIT_NET=open suit java17 libre "$p" >/dev/null
  assert_file_has "$FAKE_DIR/instructions" "## java17"
  assert_file_has "$FAKE_DIR/instructions" "soffice --headless --convert-to pdf"
}
