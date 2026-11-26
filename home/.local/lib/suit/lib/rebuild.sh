# rebuild.sh: build images into suit's own store.

suit_rebuild() {
  local target="${1:-base}"
  suit_engine_env
  case "$target" in
    base)
      engine build -t "$SUIT_IMAGE_PREFIX-base" \
        -f "$SUIT_LIB/base/Dockerfile" "$SUIT_LIB/base"
      ;;
    *)
      echo "suit rebuild: '$target' is not implemented yet (only 'base')." >&2
      return 64
      ;;
  esac
}
