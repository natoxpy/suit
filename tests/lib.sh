# tests/lib.sh: runs ONE test in a fresh, throwaway environment. Used by tests/run:
#   bash tests/lib.sh FILE TEST
# It gives the test a temp HOME (so suit's data and config live there), puts the fake podman
# first in PATH, sources the test file, runs the test function and deletes everything after.
set -euo pipefail

TESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(dirname "$TESTS")"
SUIT="$REPO/home/.local/bin/suit"
export SUIT_LIB="$REPO/home/.local/lib/suit"

# Forget every SUIT_* setting from the shell that started the tests.
while read -r v; do
  [[ $v == SUIT_LIB ]] || unset "$v"
done < <(compgen -v SUIT_)
unset INVOCATION_ID # set under systemd; the dispatcher would think it runs as a service

T="$(mktemp -d "${TMPDIR:-/tmp}/suit-test.XXXXXX")"
DISPATCHER="" # pid of a dispatcher started by start_dispatcher (its own process group)
trap '[[ -n $DISPATCHER ]] && kill -KILL -- "-$DISPATCHER" 2>/dev/null; chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
export HOME="$T/home"
export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share" XDG_RUNTIME_DIR="$T/run"
export NO_COLOR=1
export FAKE_DIR="$T/fake" # the fake podman keeps its state here
export PATH="$TESTS/fake:$PATH"
mkdir -p "$HOME" "$XDG_CONFIG_HOME/suit" "$XDG_RUNTIME_DIR" "$FAKE_DIR"

# Safety net: never run a test against a real home.
[[ $HOME == "$T"/* && $XDG_DATA_HOME == "$T"/* ]] || { echo "lib.sh: unsafe HOME, refusing" >&2; exit 99; }

# ---------------------------------------------------------------- helpers for tests

# suit ARGS...   runs the real suit command (a separate process, like you would)
suit() { "$SUIT" "$@"; }

# run CMD...   runs CMD without stopping the test; sets OUT (stdout + stderr) and RC (exit code)
run() {
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}

# load_suit   sources suit's libraries into this shell, to test single functions
load_suit() {
  local f
  for f in paths util help instructions capabilities roles mix state net run rebuild doctor plan dispatch hold; do
    # shellcheck source=/dev/null
    source "$SUIT_LIB/lib/$f.sh"
  done
}

# project NAME   creates a project folder in the temp home and prints its path
project() {
  mkdir -p "$HOME/$1"
  printf '%s\n' "$HOME/$1"
}

# plans_of DIR   prints (and creates) the plans folder of the project DIR. Like suit does when
# you use a project, it records the project's folder in projects/<key>/root, which is how the
# dispatcher finds it.
plans_of() {
  local real key
  real="$(realpath -e "$1")"
  key="$(basename "$real")-$(printf '%s' "$real" | sha1sum | cut -c1-6)"
  mkdir -p "$XDG_DATA_HOME/suit/projects/$key/plans"
  printf '%s\n' "$real" >"$XDG_DATA_HOME/suit/projects/$key/root"
  printf '%s\n' "$XDG_DATA_HOME/suit/projects/$key/plans"
}

# mkplan PLANS ID [key=value...]   writes a plan with those header fields (status: queued
# unless one is given)
mkplan() {
  local plans="$1" id="$2" kv status=queued
  shift 2
  for kv in "$@"; do
    if [[ $kv == status=* ]]; then status="${kv#status=}"; fi
  done
  {
    echo "---"
    echo "status: $status"
    for kv in "$@"; do
      if [[ $kv != status=* ]]; then printf '%s: %s\n' "${kv%%=*}" "${kv#*=}"; fi
    done
    echo "---"
    echo "# Goal"
    echo "test plan $id"
    echo "# Results"
  } >"$plans/$id.md"
}

# build_images   builds base, proxy and both agents in the fake podman (suit rebuild)
build_images() { suit rebuild >/dev/null 2>&1 || fail "suit rebuild failed in the fake podman"; }

# agent_call   prints the last `podman run` that started an agent (not the proxy)
agent_call() { grep '^run ' "$FAKE_DIR/calls" | grep -v -- ' -d ' | tail -n 1; }

# calls   prints every podman call so far
calls() { cat "$FAKE_DIR/calls" 2>/dev/null; }

# wait_until SECONDS CMD...   runs CMD every 0.2 s until it succeeds; fails the test after SECONDS
wait_until() {
  local limit="$1" i
  shift
  for ((i = 0; i < limit * 5; i++)); do
    if "$@"; then return 0; fi
    sleep 0.2
  done
  fail "timed out after ${limit}s waiting for: $*"
}

# has_status FILE STATUS   succeeds if the plan's header says STATUS (for wait_until)
has_status() { [[ "$(status_of "$1")" == "$2" ]]; }

# fast_dispatch   makes the dispatcher look every second (written to suit.env)
fast_dispatch() { echo "SUIT_DISPATCH_INTERVAL=1" >>"$XDG_CONFIG_HOME/suit/suit.env"; }

# start_dispatcher [args]   starts `suit dispatch` in the background, output in $T/dispatch.out.
# setsid gives it its own process group, so the test can always kill it and its plan runs.
start_dispatcher() {
  setsid "$SUIT" dispatch "$@" >"$T/dispatch.out" 2>&1 &
  DISPATCHER=$!
  wait_until 5 test -f "$XDG_DATA_HOME/suit/guard/dispatch/pid"
}

# stop_dispatcher   asks it to drain (SIGTERM) and waits; its exit code goes to DISPATCH_RC
stop_dispatcher() {
  kill -TERM "$DISPATCHER" 2>/dev/null || true
  DISPATCH_RC=0
  wait "$DISPATCHER" || DISPATCH_RC=$?
  DISPATCHER=""
}

# dispatch_log   prints what the dispatcher wrote so far
dispatch_log() { cat "$T/dispatch.out" 2>/dev/null; }

# status_of FILE   prints the status: line of a plan's header
status_of() { awk '/^---$/ { if (++h == 2) exit; next } h == 1 && /^status:/ { print $2; exit }' "$1"; }

# ---------------------------------------------------------------- assertions (fail = exit 1)

fail() {
  echo "$*" >&2
  exit 1
}

# assert_eq EXPECTED ACTUAL [what]
assert_eq() {
  [[ $1 == "$2" ]] || fail "${3:-value}: expected [$1], got [$2]"
}

# assert_contains TEXT PART [what]   / assert_not_contains TEXT PART [what]
assert_contains() {
  [[ $1 == *"$2"* ]] || fail "${3:-output} should contain [$2]; it was:"$'\n'"$1"
}
assert_not_contains() {
  [[ $1 != *"$2"* ]] || fail "${3:-output} should not contain [$2]; it was:"$'\n'"$1"
}

# assert_file_has FILE PART
assert_file_has() {
  [[ -f $1 ]] || fail "missing file: $1"
  grep -qF -- "$2" "$1" || fail "$1 should contain [$2]; it has:"$'\n'"$(cat "$1")"
}

# assert_rc EXPECTED   checks RC from the last 'run'
assert_rc() {
  [[ $RC == "$1" ]] || fail "exit code: expected $1, got $RC; output:"$'\n'"$OUT"
}

# ---------------------------------------------------------------- run the test

file="$1" test="$2"
# shellcheck source=/dev/null
source "$file"
"$test"
