# util.sh: small helpers.

# suit_render TEMPLATE OUT VAR...   replaces every @VAR@ with that variable's value.
suit_render() {
  local tpl="$1" out="$2" v val
  local -a args=()
  shift 2
  for v in "$@"; do
    val="${!v}"
    val="$(printf '%s' "$val" | sed -e 's/[\\&|]/\\&/g')"   # escape sed specials
    args+=(-e "s|@${v}@|${val}|g")
  done
  sed "${args[@]}" "$tpl" > "$out"
}

# suit_json_escape STRING   prints STRING escaped for use inside a JSON string.
suit_json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# suit_project_key DIR   ->  <folder-name>-<6 hex of the path hash>  (same scheme as the old plans folders)
suit_project_key() {
  local p
  p="$(realpath -e -- "$1")"
  printf '%s-%s' "$(basename "$p")" "$(printf '%s' "$p" | sha1sum | cut -c1-6)"
}
