# roles.sh: prepared agents. A role is a markdown file whose text is added to the agent's
# instructions (`suit run --as <role>`, or `as: <role>` in a plan). An optional header gives
# defaults:
#   ---
#   agent: claude        model: and effort: count only when this agent runs (see suit_role_defaults)
#   model: ...
#   effort: ...
#   mode: ro             suit run only: a role never sets a plan's mode or network
#   network: model       (agents choose roles for plans; plans' access stays in their own header)
#   capabilities: ...    added to the ones you name
#   ---
#   First line of the text: the role's description (suit list, "Roles for plans").
# Yours (~/.config/suit/roles/<name>.md) win over the shipped ones (lib/suit/roles/).

SUIT_ROLE_FIELDS=(agent model effort mode network capabilities)

# suit_role_file NAME   prints the role's file (yours first); fails for an unknown or bad name
suit_role_file() {
  local d
  [[ $1 =~ ^[a-z0-9_-]+$ ]] || return 1
  for d in "${SUIT_ROLE_DIRS[@]}"; do
    if [[ -f $d/$1.md ]]; then
      printf '%s\n' "$d/$1.md"
      return 0
    fi
  done
  return 1
}

# suit_role_names   prints every role name once, sorted
suit_role_names() {
  local d f
  local -a names=()
  for d in "${SUIT_ROLE_DIRS[@]}"; do
    for f in "$d"/*.md; do
      [[ -f $f ]] || continue
      f="${f##*/}"
      f="${f%.md}"
      [[ $f =~ ^[a-z0-9_-]+$ ]] && names+=("$f")
    done
  done
  ((${#names[@]})) || return 0
  printf '%s\n' "${names[@]}" | sort -u
}

# suit_role_read NAME   reads the role's header into ROLE_<field> (and SUIT_HEADER_OTHER)
suit_role_read() {
  local f
  f="$(suit_role_file "$1")" || return 1
  suit_header_read "$f" ROLE_ "${SUIT_ROLE_FIELDS[@]}"
}

# suit_role_check NAME   prints what is wrong with a role, one problem per line (nothing if fine)
suit_role_check() {
  local cap k
  if ! suit_role_read "$1"; then
    echo "no role '$1'. Roles: $(suit_role_names | paste -sd' ')"
    return 0
  fi
  for k in "${SUIT_HEADER_OTHER[@]}"; do echo "unknown header field '$k' (allowed: ${SUIT_ROLE_FIELDS[*]})"; done
  case "${ROLE_mode:-ro}" in ro | rw) ;; *) echo "mode: must be ro or rw, not '$ROLE_mode'" ;; esac
  case "${ROLE_network:-model}" in model | open | none) ;; *) echo "network: must be model, open or none, not '$ROLE_network'" ;; esac
  if [[ -n $ROLE_agent && ! -f $SUIT_LIB/runners/$ROLE_agent/runner.sh ]]; then
    echo "unknown agent '$ROLE_agent'"
  fi
  for cap in $ROLE_capabilities; do
    if [[ ! $cap =~ ^[a-z0-9_]+$ ]] || ! suit_cap_dir "$cap" >/dev/null; then
      echo "unknown capability '$cap'"
    fi
  done
  return 0
}

# suit_role_body NAME   prints the role's text (everything after the header)
suit_role_body() {
  local f
  f="$(suit_role_file "$1")" || return 1
  awk 'NR == 1 && $0 != "---" { body = 1 }   # no header: all of it is text
       body { print; next }
       /^---$/ && ++h == 2 { body = 1 }' "$f"
}

# suit_role_desc NAME   prints the first non-empty line of the role's text
suit_role_desc() {
  suit_role_body "$1" | awk 'NF { print; exit }'
}

# suit_role_defaults NAME AGENT   reads the role and works out what it adds when AGENT runs
# (AGENT: the one you picked, empty if none): ROLE_EFF_agent (yours, else the role's, else the
# default agent), and ROLE_EFF_model/ROLE_EFF_effort: the role's, but only if that is the
# role's own agent (or it names none). Otherwise they are dropped and ROLE_EFF_note says so:
# a model written for claude would make opencode refuse to start.
suit_role_defaults() {
  local name="$1" agent="$2"
  ROLE_EFF_agent="" ROLE_EFF_model="" ROLE_EFF_effort="" ROLE_EFF_note=""
  suit_role_read "$name" || return 1
  ROLE_EFF_agent="${agent:-${ROLE_agent:-$SUIT_RUNNER}}"
  if [[ -z $ROLE_agent || $ROLE_agent == "$ROLE_EFF_agent" ]]; then
    ROLE_EFF_model="$ROLE_model" ROLE_EFF_effort="$ROLE_effort"
  elif [[ -n $ROLE_model || -n $ROLE_effort ]]; then
    ROLE_EFF_note="role $name's${ROLE_model:+ model $ROLE_model}${ROLE_model:+${ROLE_effort:+ and}}${ROLE_effort:+ effort $ROLE_effort} are for $ROLE_agent; $ROLE_EFF_agent uses its own default"
  fi
  return 0
}

# suit_roles_notes   prints every role a plan may ask for (as:), for the agent's instructions
suit_roles_notes() {
  local n
  local -a names=()
  mapfile -t names < <(suit_role_names)
  ((${#names[@]})) || return 0
  printf '\n# Roles for plans\n'
  printf 'A plan may set as: (one name from this list). Its agent then gets that role'"'"'s instructions, and the role'"'"'s agent, model and capabilities unless the plan sets its own. A role does not change a plan'"'"'s mode or network: the plan'"'"'s header decides those.\n'
  for n in "${names[@]}"; do
    printf -- '- %s: %s\n' "$n" "$(suit_role_desc "$n")"
  done
  return 0
}

# suit_list_roles   the "Roles" part of suit list
suit_list_roles() {
  local name src
  local -a names=()
  mapfile -t names < <(suit_role_names)
  ((${#names[@]})) || return 0
  echo
  echo "Roles (suit --as <role>, or as: in a plan)"
  for name in "${names[@]}"; do
    src=shipped
    if [[ "$(suit_role_file "$name")" == "$SUIT_CONFIG"/* ]]; then src=yours; fi
    printf '  %s%-12s%s %-8s %s\n' "$C_C" "$name" "$C_R" "$src" "$(suit_role_desc "$name")"
  done
}
