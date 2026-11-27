# rebuild.sh: build images into suit's own store.
#   suit rebuild [--fresh] [target]
#   targets: all (default: base, the proxy, every agent, then the stale mixes)
#            base | proxy | mixes | <agent>
#   --fresh  ignore the build cache so packages really update, fetch a newer archlinux image,
#            rebuild every mix (not only the stale ones), then delete the old image layers.

# suit_inputs DIR   prints the files an image built from DIR/Dockerfile is made of: the
# Dockerfile and whatever it COPYs or ADDs. Files the image does not contain (runner.sh,
# models.md, description) are left out, so editing them does not make an image stale.
suit_inputs() {
  local dir="$1" src
  printf '%s\n' "$dir/Dockerfile"
  while read -r src; do
    if [[ -d $dir/$src ]]; then
      find "$dir/$src" -type f | sort
    elif [[ -f $dir/$src ]]; then
      printf '%s\n' "$dir/$src"
    fi
  done < <(awk 'toupper($1) == "COPY" || toupper($1) == "ADD" {
                  for (i = 2; i < NF; i++) if ($i !~ /^--/) print $i   # sources; the last word is the target
                }' "$dir/Dockerfile")
}

# suit_inputs_hash DIR   prints the sha256 of the contents of those files
suit_inputs_hash() {
  local -a files=()
  mapfile -t files < <(suit_inputs "$1")
  cat -- "${files[@]}" | sha256sum | cut -d' ' -f1
}

# suit_build KIND TAG DIR [flags...]   builds DIR/Dockerfile as TAG. Every image suit builds
# goes through here. It labels the image suit.inputs.KIND=<hash of its inputs> (KIND: base,
# proxy, runner, mix), so a changed Dockerfile shows the image as stale. Labels are inherited
# through FROM: an agent+capabilities image carries both suit.inputs.mix and suit.inputs.runner.
# With --fresh, adds --no-cache.
suit_build() {
  local kind="$1" tag="$2" dir="$3"
  local -a fresh=()
  shift 3
  if ((${SUIT_FRESH:-0})); then fresh=(--no-cache); fi
  engine build "${fresh[@]}" "$@" --label "suit.inputs.$kind=$(suit_inputs_hash "$dir")" \
    -t "$tag" -f "$dir/Dockerfile" "$dir"
}

suit_rebuild() {
  local target="" a
  for a in "$@"; do
    case "$a" in
      --fresh) SUIT_FRESH=1 ;; # global: suit_build and suit_rebuild_mixes read it
      -*)
        echo "usage: suit rebuild [--fresh] [all|base|proxy|mixes|<agent>]" >&2
        return 2
        ;;
      *)
        [[ -z $target ]] || {
          echo "usage: suit rebuild [--fresh] [all|base|proxy|mixes|<agent>]" >&2
          return 2
        }
        target="$a"
        ;;
    esac
  done
  suit_engine_env
  suit_rebuild_target "${target:-all}"

  if ((${SUIT_FRESH:-0})); then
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
      if ((${SUIT_FRESH:-0})); then pull=(--pull=always); fi
      suit_build base "$SUIT_IMAGE_PREFIX-base" "$SUIT_LIB/base" "${pull[@]}"
      ;;
    proxy)
      suit_build proxy "$SUIT_IMAGE_PREFIX-proxy" "$SUIT_LIB/proxy" \
        --label "suit.base=$(suit_base_id)" --build-arg "BASE=$SUIT_IMAGE_PREFIX-base"
      ;;
    mixes)
      suit_rebuild_mixes
      ;;
    *)
      if [[ -f "$SUIT_LIB/runners/$target/Dockerfile" ]]; then
        suit_build runner "$SUIT_IMAGE_PREFIX-$target" "$SUIT_LIB/runners/$target" \
          --label "suit.base=$(suit_base_id)" --build-arg "BASE=$SUIT_IMAGE_PREFIX-base"
      else
        echo "suit rebuild: unknown target '$target'. Try: all, base, proxy, mixes, $(suit_runners | paste -sd' ' | sed 's/ /, /g')" >&2
        return 64
      fi
      ;;
  esac
}
