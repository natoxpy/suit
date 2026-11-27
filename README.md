# suit

Compose capabilities (OpenSCAD, PDF tools, a headless browser, ...) into containers and hand them
to AI agents, with the agent told exactly what it has.

Status: `run`, `mix`, `list`, `remove`, `rebuild`, `doctor`, `help` and `plan ls` work.
`plan review`, `plan approve`, `plan run` and `dispatch` work too.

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

## Models for plans
Agents that write plans are told which models they may pick from each agent's `models.md`.
Write your own in `~/.config/suit/runners/<agent>/models.md` (it replaces the shipped one), e.g.

    - local/qwen3.8: default for most tasks. Variants: high (slow, careful).

## Dispatcher
`suit dispatch` runs queued and approved plans by itself. Run it in a terminal, or as a user
service: `systemctl --user enable --now suit-dispatch` (output: `journalctl --user -u suit-dispatch`).
Stopping it lets running plans finish first.
