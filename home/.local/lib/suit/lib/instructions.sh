# instructions.sh: builds the instructions file the agent reads at startup
# (mounted at the runner's RUNNER_INSTRUCTIONS path: AGENTS.md, CLAUDE.md, ...).

# suit_instructions <ro|rw> [rel|STATE ...]
# Reads SUIT_MOUNT_NOTES (array), caps (array), net, nethosts (array) and RUNNER_DIR from the
# caller. Prints to stdout.
# shellcheck disable=SC2154  # net, nethosts, caps and role are locals of the caller (suit_run)
suit_instructions() {
  local mode="$1" n base
  shift

  if [[ $mode == ro ]]; then
    printf '# Session mode\nThe project at /workspace is mounted READ-ONLY this session.\nDo not try to edit or create files there. If the task needs file changes, stop and ask the user to relaunch with `suit -w`, then wait. Do not attempt workarounds. You may still read files and write scratch output to /scratch.\n\n'
  else
    printf '# Session mode\nThe project at /workspace is mounted WRITABLE this session. You may edit files there.\n\n'
  fi

  if (($#)); then
    printf 'Exceptions to the mode above:\n'
    for n in "$@"; do
      printf -- '- `/workspace/%s` is %s\n' "${n%%|*}" "${n#*|}"
    done
    printf '\n'
  fi

  printf '# Mounts this session\n'
  for n in "${SUIT_MOUNT_NOTES[@]}"; do printf -- '- %s\n' "$n"; done
  printf '\n'

  printf '# Network this session\n'
  case "$net" in
    open) printf 'Internet works. Host services are at host.containers.internal.\n\n' ;;
    none) printf 'No network at all. Do not try to download anything or reach any host; say so if the task needs it.\n\n' ;;
    model)
      printf 'No direct internet. Only these hosts are reachable, through the proxy in HTTP_PROXY/HTTPS_PROXY (most tools use it on their own):\n'
      if ((${#nethosts[@]})); then
        for n in "${nethosts[@]}"; do printf -- '- %s\n' "$n"; done
      else
        printf -- '- (none)\n'
      fi
      printf 'Everything else is blocked. If the task needs another site, say so: the user can relaunch with `suit -n open`.\n\n'
      ;;
  esac

  base="$SUIT_CONFIG/notes/base.md" # your copy wins over the shipped one
  [[ -f $base ]] || base="$SUIT_LIB/base/base.md"
  [[ -f $base ]] && cat "$base"

  if ((${#caps[@]})); then
    printf '\n# Capabilities this session\nThese tools are installed in this container, in addition to the base tools.\n'
    for n in $(printf '%s\n' "${caps[@]}" | sort -u); do
      printf '\n## %s\n' "$n"
      cat "$(suit_cap_dir "$n")/capability.md"
    done
  fi

  base="$SUIT_CONFIG/notes/plans.md" # the plan rules; your copy wins
  [[ -f $base ]] || base="$SUIT_LIB/base/plans.md"
  if [[ -f $base ]]; then
    printf '\n'
    cat "$base"
  fi
  suit_auto_notes
  suit_models_notes
  suit_caps_notes
  suit_roles_notes

  if [[ -f "$RUNNER_DIR/notes.md" ]]; then
    printf '\n'
    cat "$RUNNER_DIR/notes.md"
  fi

  # The role last: the most specific thing the agent reads.
  if [[ -n ${role:-} ]]; then
    printf '\n# Your role: %s\n' "$role"
    suit_role_body "$role"
  fi
}

# suit_auto_notes   says so when this project's auto-approve is on (suit plan auto-approve).
# Reads plans (the project's plans folder) from the caller, suit_run. Written at session start:
# the switch may change later, which the text says.
# shellcheck disable=SC2154  # plans is a local of the caller (suit_run)
suit_auto_notes() {
  local until when
  until="$(suit_plan_auto_until "$plans")" || return 0
  if ((until == 0)); then when="with no end set"; else when="until $(suit_hold_time "$until") (the user's local time)"; fi
  printf '\n## Auto-approve is on\n'
  printf 'When this session started, the user had turned on auto-approve for this project, %s:\n' "$when"
  printf 'queued plans with mode: rw and network: model are approved without the user, so do not ask them to review those. '
  printf "Plans with network: open still wait for the user's approval. "
  printf 'The user checks the results afterwards instead of the plan beforehand, so keep each plan small, its steps limited to its goal, and its "Done when" checks concrete. '
  printf 'The user may turn it off at any time: `plan-wait` and the status: lines of the plans show what really happens.\n'
}

# suit_caps_notes   prints every capability a plan may ask for, one line each (the first line
# of its capability.md), whether or not this session has it. Yours are included.
suit_caps_notes() {
  local n
  local -a names=()
  mapfile -t names < <(suit_cap_names)
  ((${#names[@]})) || return 0
  printf '\n# Capabilities for plans\n'
  printf 'A plan may set capabilities: (space-separated names from this list). The agent that runs it gets exactly those tools, whether or not this session has them. Ask only for what the task needs: each one makes the container bigger, and a new combination is built before the plan starts (minutes).\n'
  for n in "${names[@]}"; do
    printf -- '- %s: %s\n' "$n" "$(suit_cap_desc "$n")"
  done
  return 0
}

# suit_models_notes   prints, for every agent, which models and efforts plans may ask for.
# Your ~/.config/suit/runners/<agent>/models.md wins over the shipped one.
suit_models_notes() {
  local r f mark
  printf '\n# Agents and models for plans\n'
  printf 'A plan may set agent:, model: and effort:. Leave them empty for the defaults, and pick the cheapest choice that can do the task.\n'
  for r in $(suit_runners); do
    f="$SUIT_CONFIG/runners/$r/models.md"
    [[ -f $f ]] || f="$SUIT_LIB/runners/$r/models.md"
    [[ -f $f ]] || continue
    mark=""
    if [[ $r == "$SUIT_RUNNER" ]]; then mark=" (default agent)"; fi
    printf '\n## %s%s\n' "$r" "$mark"
    cat "$f"
  done
  return 0
}
