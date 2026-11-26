# suit

Compose capabilities (OpenSCAD, Java, LibreOffice, ...) into containers and hand them to AI agents,
with the agent told exactly what it has.

Status: skeleton. `suit help` and `suit doctor` work; everything else is a stub.

## Layout
- `home/` is a GNU Stow package that mirrors `$HOME` (code only).
- Runtime data lives in `~/.local/share/suit`; your settings in `~/.config/suit/suit.env`.
- Container engine: podman (rootless). Set `SUIT_ENGINE` to change it.

## Install
    ./install.sh
    suit doctor

Remove with `./install.sh --uninstall`. See `host/README.md` for one-time host steps.
