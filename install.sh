#!/usr/bin/env bash
# install.sh: link suit into your home with GNU Stow. Touches nothing else.
#   ./install.sh              install
#   ./install.sh --uninstall  remove the links
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

command -v stow >/dev/null || { echo "install: GNU Stow is required (sudo pacman -S stow)" >&2; exit 1; }

if [[ "${1:-}" == --uninstall ]]; then exec "$repo/uninstall.sh" "${@:2}"; fi

stow -d "$repo" -t "$HOME" --no-folding -v home
mkdir -p "${XDG_CONFIG_HOME:-$HOME/.config}/suit"

case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) echo "note: ~/.local/bin is not on your PATH. Add it to your shell config yourself." ;;
esac
echo "installed. Try: suit doctor"
