# rebuild.sh: build images into suit's own store.
#   suit rebuild            base, then every agent
#   suit rebuild base
#   suit rebuild opencode   one agent, on top of the base

suit_rebuild() {
  local target="${1:-all}" r
  suit_engine_env
  case "$target" in
    all)
      suit_rebuild base
      for r in $(suit_runners); do suit_rebuild "$r"; done
      ;;
    base)
      engine build -t "$SUIT_IMAGE_PREFIX-base" \
        -f "$SUIT_LIB/base/Dockerfile" "$SUIT_LIB/base"
      ;;
    *)
      if [[ -f "$SUIT_LIB/runners/$target/Dockerfile" ]]; then
        engine build --build-arg "BASE=$SUIT_IMAGE_PREFIX-base" \
          -t "$SUIT_IMAGE_PREFIX-$target" \
          -f "$SUIT_LIB/runners/$target/Dockerfile" "$SUIT_LIB/runners/$target"
      else
        echo "suit rebuild: unknown target '$target'. Try: base, $(suit_runners | paste -sd' ' | sed 's/ /, /g')" >&2
        return 64
      fi
      ;;
  esac
}
