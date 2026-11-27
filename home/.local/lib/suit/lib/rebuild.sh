# rebuild.sh: build images into suit's own store.
#   suit rebuild [--fresh] [target]
#   targets: all (default: base, the proxy, every agent, then the stale mixes)
#            base | proxy | mixes | <agent>
#   --fresh  ignore the build cache so packages really update, fetch a newer archlinux image,
#            rebuild every mix (not only the stale ones), then delete the old image layers.

# suit_build TAG DIR [flags...]   builds DIR/Dockerfile as TAG. With --fresh, adds --no-cache.
# Every image suit builds goes through here.
suit_build() {
  local tag="$1" dir="$2"
  local -a fresh=()
  shift 2
  if (( ${SUIT_FRESH:-0} )); then fresh=(--no-cache); fi
  engine build "${fresh[@]}" "$@" -t "$tag" -f "$dir/Dockerfile" "$dir"
}

suit_rebuild() {
  local target="" a
  for a in "$@"; do
    case "$a" in
      --fresh) SUIT_FRESH=1 ;;         # global: suit_build and suit_rebuild_mixes read it
      -*) echo "usage: suit rebuild [--fresh] [all|base|proxy|mixes|<agent>]" >&2; return 2 ;;
      *)
        [[ -z $target ]] || { echo "usage: suit rebuild [--fresh] [all|base|proxy|mixes|<agent>]" >&2; return 2; }
        target="$a" ;;
    esac
  done
  suit_engine_env
  suit_rebuild_target "${target:-all}"

  if (( ${SUIT_FRESH:-0} )); then
    # The images just replaced are left untagged ("dangling"). In suit's own store only.
    echo "deleting old image layers..."
    engine image prune -f >/dev/null
  fi
}

# suit_rebuild_target TARGET   builds one target (all calls this for each part)
suit_rebuild_target() {
  local target="$1" r
  local -a pull=()
  case "$target" in
    all)
      suit_rebuild_target base
      suit_rebuild_target proxy
      for r in $(suit_runners); do suit_rebuild_target "$r"; done
      suit_rebuild_mixes
      ;;
    base)
      # Only the base comes from a registry; the other images build on localhost/suit-base.
      if (( ${SUIT_FRESH:-0} )); then pull=(--pull=always); fi
      suit_build "$SUIT_IMAGE_PREFIX-base" "$SUIT_LIB/base" "${pull[@]}"
      ;;
    proxy)
      suit_build "$SUIT_IMAGE_PREFIX-proxy" "$SUIT_LIB/proxy" \
        --label "suit.base=$(suit_base_id)" --build-arg "BASE=$SUIT_IMAGE_PREFIX-base"
      ;;
    mixes)
      suit_rebuild_mixes
      ;;
    *)
      if [[ -f "$SUIT_LIB/runners/$target/Dockerfile" ]]; then
        suit_build "$SUIT_IMAGE_PREFIX-$target" "$SUIT_LIB/runners/$target" \
          --label "suit.base=$(suit_base_id)" --build-arg "BASE=$SUIT_IMAGE_PREFIX-base"
      else
        echo "suit rebuild: unknown target '$target'. Try: all, base, proxy, mixes, $(suit_runners | paste -sd' ' | sed 's/ /, /g')" >&2
        return 64
      fi
      ;;
  esac
}
