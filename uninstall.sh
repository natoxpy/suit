#!/usr/bin/env bash
# uninstall.sh: remove suit's links. Optionally delete its data and settings.
#   ./uninstall.sh                   remove the links only (safe, nothing is lost)
#   ./uninstall.sh --purge-data      also delete the data folder: plans, agent logins, images
#   ./uninstall.sh --purge-config    also delete the settings folder (suit.env, your capabilities)
#   --yes                            skip the confirmation prompt
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

purge_data=0
purge_config=0
yes=0
for a in "$@"; do
  case "$a" in
    --purge-data) purge_data=1 ;;
    --purge-config) purge_config=1 ;;
    --yes) yes=1 ;;
    -h | --help)
      sed -n '2,6p' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    *)
      echo "uninstall: unknown option '$a'" >&2
      exit 2
      ;;
  esac
done

command -v stow >/dev/null || {
  echo "uninstall: GNU Stow is required to remove the links" >&2
  exit 1
}

# Learn where suit keeps things before the links go away.
SUIT_LIB="$repo/home/.local/lib/suit"
# shellcheck source=home/.local/lib/suit/lib/paths.sh
source "$SUIT_LIB/lib/paths.sh"

# Refuse to delete anything that does not look like a suit folder.
safe_dir() { [[ -n "$1" && "$1" != / && "$1" != "$HOME" && -d "$1" ]]; }
if ((purge_data)); then
  safe_dir "$SUIT_DATA" && [[ -d "$SUIT_DATA/projects" && -d "$SUIT_DATA/guard" ]] ||
    {
      echo "uninstall: '$SUIT_DATA' does not look like suit's data folder; not deleting it." >&2
      exit 1
    }
  if [[ "$SUIT_ENGINE" == podman ]] && command -v podman >/dev/null 2>&1; then
    running="$(CONTAINERS_STORAGE_CONF="$SUIT_STORE_CONF" podman ps -q 2>/dev/null || true)"
    [[ -z "$running" ]] || {
      echo "uninstall: suit containers are still running. Stop them first." >&2
      exit 1
    }
  fi
fi
if ((purge_config)); then
  safe_dir "$SUIT_CONFIG" || {
    echo "uninstall: '$SUIT_CONFIG' not found or unsafe; not deleting it." >&2
    exit 1
  }
fi

unit_on=0
if command -v systemctl >/dev/null 2>&1 &&
  { systemctl --user is-enabled suit-dispatch >/dev/null 2>&1 || systemctl --user is-active suit-dispatch >/dev/null 2>&1; }; then
  unit_on=1
fi

echo "This will:"
((unit_on)) && echo "  - stop and disable the dispatcher service (systemctl --user disable --now suit-dispatch)"
echo "  - remove suit's symlinks from $HOME (stow -D)"
((purge_data)) && echo "  - DELETE $SUIT_DATA ($(du -sh "$SUIT_DATA" 2>/dev/null | cut -f1)): all plans, approvals, agent logins and images"
((purge_config)) && echo "  - DELETE $SUIT_CONFIG: suit.env and your own capabilities"
((purge_data || purge_config)) || echo "  (your data and settings are left alone)"

if ((! yes)); then
  read -r -p "Type 'yes' to continue: " reply
  [[ "$reply" == yes ]] || {
    echo "Cancelled."
    exit 1
  }
fi

if ((unit_on)); then
  systemctl --user disable --now suit-dispatch || true
fi
stow -d "$repo" -t "$HOME" -D home
command -v systemctl >/dev/null 2>&1 && { systemctl --user daemon-reload 2>/dev/null || true; }
echo "links removed."

if ((purge_data)); then
  if [[ "$SUIT_ENGINE" == podman ]] && command -v podman >/dev/null 2>&1; then
    # Image layers are owned by subordinate uids; only 'podman unshare' can delete them.
    env -u CONTAINERS_STORAGE_CONF podman unshare rm -rf -- "$SUIT_DATA" "$SUIT_RUNROOT"
  else
    rm -rf -- "$SUIT_DATA" "$SUIT_RUNROOT"
  fi
  if [[ -e "$SUIT_DATA" ]]; then
    echo "uninstall: some files could not be deleted from $SUIT_DATA." >&2
    echo "  If the usage log is append-only: sudo chattr -a <file>, then delete it." >&2
    exit 1
  fi
  echo "data deleted."
fi

if ((purge_config)); then
  rm -rf -- "$SUIT_CONFIG"
  echo "settings deleted."
fi
