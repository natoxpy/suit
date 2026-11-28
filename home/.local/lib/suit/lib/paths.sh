# paths.sh: every host path and engine setting lives here, and only here.
# Sourced by bin/suit. Do not run directly.

SUIT_CONFIG="${SUIT_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/suit}"

# User settings (engine, URLs, caps, keys). Plain file, never in the repo.
# shellcheck disable=SC1091
if [[ -f "$SUIT_CONFIG/suit.env" ]]; then
  source "$SUIT_CONFIG/suit.env" || echo "suit: warning: problem reading $SUIT_CONFIG/suit.env, using defaults" >&2
fi

SUIT_DATA="${SUIT_DATA:-${XDG_DATA_HOME:-$HOME/.local/share}/suit}"
SUIT_ENGINE="${SUIT_ENGINE:-podman}"
SUIT_PODMAN_QUIET="${SUIT_PODMAN_QUIET:-1}" # 1: containers' output and podman's events stay out of the journal (0: podman's defaults)
SUIT_IMAGE_PREFIX="${SUIT_IMAGE_PREFIX:-localhost/suit}" # images: <prefix>-base, <prefix>-<agent>
SUIT_RUNNER="${SUIT_RUNNER:-opencode}"                   # default agent
SUIT_DEFAULT_DIR="${SUIT_DEFAULT_DIR:-}"                 # empty = current directory
SUIT_SCREENSHOTS="${SUIT_SCREENSHOTS:-}"                 # optional, mounted read-only at /screenshots
SUIT_NET="${SUIT_NET:-model}"                            # network: model (allowed hosts only) | open | none
SUIT_NET_ALLOW="${SUIT_NET_ALLOW:-}"                     # extra hosts for 'model', space-separated
SUIT_DISPATCH_MAX="${SUIT_DISPATCH_MAX:-1}"              # dispatcher: plans running at once
SUIT_DISPATCH_DAILY="${SUIT_DISPATCH_DAILY:-250}"        # dispatcher: plan starts per day, all projects
SUIT_DISPATCH_INTERVAL="${SUIT_DISPATCH_INTERVAL:-10}"   # dispatcher: seconds between looks
SUIT_FAIL_HOLD_AFTER="${SUIT_FAIL_HOLD_AFTER:-3}"        # plans of one agent ending without a status in a row before it is held (0 = never)
SUIT_FAIL_HOLD_MINUTES="${SUIT_FAIL_HOLD_MINUTES:-30}"   # that hold's length; doubles while it keeps failing (up to 8 h)
SUIT_PLAN_WRITERS="${SUIT_PLAN_WRITERS:-1}"              # writable plans at once in one project; more than 1 is UNSAFE (they can overwrite each other)
SUIT_PLAN_BUILD="${SUIT_PLAN_BUILD:-1}"                  # 1: a plan whose capabilities were never mixed for its agent builds that image first; 0: it is blocked
SUIT_LIMIT_PAUSE_AT="${SUIT_LIMIT_PAUSE_AT:-0.9}"        # hold an agent when a usage window is this full (SUIT_LIMIT_PAUSE_AT_<agent> for one)

# Everything suit creates at runtime sits under $SUIT_DATA.
SUIT_PROJECTS="$SUIT_DATA/projects" # per project: plans/ scratch/ state/
SUIT_AGENTS="$SUIT_DATA/agents"     # per runner data, never shared between runners
SUIT_GUARD="$SUIT_DATA/guard"       # approvals, usage log; never mounted into containers
SUIT_TMP="$SUIT_DATA/tmp"           # per-run and per-mix temp folders (deleted on exit)
SUIT_STORE="$SUIT_DATA/containers/storage"
SUIT_STORE_CONF="$SUIT_DATA/containers/storage.conf"
SUIT_RUNROOT="${XDG_RUNTIME_DIR:-/tmp}/suit-containers"

# Capabilities are searched in your config first, then in the shipped set.
# shellcheck disable=SC2034  # used by capabilities.sh
SUIT_CAP_DIRS=("$SUIT_CONFIG/capabilities" "$SUIT_LIB/capabilities")
# Roles (roles.sh) too: yours first.
# shellcheck disable=SC2034  # used by roles.sh
SUIT_ROLE_DIRS=("$SUIT_CONFIG/roles" "$SUIT_LIB/roles")

suit_make_dirs() {
  mkdir -p "$SUIT_CONFIG" "$SUIT_PROJECTS" "$SUIT_AGENTS" "$SUIT_GUARD" \
    "$SUIT_TMP" "$(dirname "$SUIT_STORE")" "$SUIT_RUNROOT"
  chmod 700 "$SUIT_GUARD" # approvals: private to you
}

# Podman: keep images and containers in our own store, not the global one.
suit_engine_env() {
  [[ "$SUIT_ENGINE" == podman ]] || return 0
  suit_make_dirs
  local want
  want="$(printf '[storage]\ndriver = "overlay"\ngraphroot = "%s"\nrunroot = "%s"\n' \
    "$SUIT_STORE" "$SUIT_RUNROOT")"
  if [[ "$(cat "$SUIT_STORE_CONF" 2>/dev/null)" != "$want" ]]; then
    printf '%s\n' "$want" >"$SUIT_STORE_CONF"
  fi
  export CONTAINERS_STORAGE_CONF="$SUIT_STORE_CONF"
}

# Always call the engine through this, never the bare command name.
# SUIT_PODMAN_QUIET=1: podman's own events (container died, removed: one long journal line each,
# with every image label) are not recorded. suit never reads them.
engine() {
  if [[ $SUIT_PODMAN_QUIET == 1 && ${SUIT_ENGINE##*/} == podman ]]; then
    "$SUIT_ENGINE" --events-backend none "$@"
  else
    "$SUIT_ENGINE" "$@"
  fi
}
