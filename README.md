# suit

Compose capabilities (OpenSCAD, PDF tools, a headless browser, ...) into containers and hand them
to AI agents, with the agent told exactly what it has.

Status: `run`, `mix`, `list`, `remove`, `rebuild`, `doctor`, `help` and `plan ls` work.
Approving and running plans, and `dispatch`, are not implemented yet.

## Layout
- `home/` is a GNU Stow package that mirrors `$HOME` (code only).
- Runtime data lives in `~/.local/share/suit`; your settings in `~/.config/suit/suit.env`
  (start from `suit.env.example`).
- Container engine: podman (rootless). Set `SUIT_ENGINE` to change it.
- Network: by default an agent reaches only its model (and hosts in `SUIT_NET_ALLOW`) through a
  small proxy. `suit -n open` gives full internet, `suit -n none` no network.

## Install
    ./install.sh
    suit doctor
    suit rebuild

Remove with `./install.sh --uninstall`. See `host/README.md` for one-time host steps.

## opencode
To use your own model server, copy
`home/.local/lib/suit/runners/opencode/opencode.json.example` to
`~/.config/suit/runners/opencode/opencode.json` and edit it. Without it, a minimal default is used.
