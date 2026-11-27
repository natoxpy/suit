# rebuild.sh: build images into suit's own store.
#   suit rebuild            base, then every agent, then any mix whose base changed
#   suit rebuild base
#   suit rebuild opencode   one agent, on top of the base
#   suit rebuild mixes      only the stale mixes

suit_rebuild() {
  local target="${1:-all}" r
  suit_engine_env
  case "$target" in
    all)
      suit_rebuild base
      for r in $(suit_runners); do suit_rebuild "$r"; done
      suit_rebuild_mixes
      ;;
    base)
      engine build -t "$SUIT_IMAGE_PREFIX-base" \
        -f "$SUIT_LIB/base/Dockerfile" "$SUIT_LIB/base"
      ;;
    mixes)
      suit_rebuild_mixes
      ;;
    *)
      if [[ -f "$SUIT_LIB/runners/$target/Dockerfile" ]]; then
        engine build --label "suit.base=$(suit_base_id)" \
          --build-arg "BASE=$SUIT_IMAGE_PREFIX-base" \
          -t "$SUIT_IMAGE_PREFIX-$target" \
          -f "$SUIT_LIB/runners/$target/Dockerfile" "$SUIT_LIB/runners/$target"
      else
        echo "suit rebuild: unknown target '$target'. Try: all, base, mixes, $(suit_runners | paste -sd' ' | sed 's/ /, /g')" >&2
        return 64
      fi
      ;;
  esac
}
