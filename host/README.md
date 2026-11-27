# One-time host setup (suit never does these for you)

## Rootless podman
Install: `sudo pacman -S podman` (plus `fuse-overlayfs` if podman complains about storage).

Each user needs subordinate uid/gid ranges. Check:

    grep "$USER" /etc/subuid /etc/subgid

If missing: `sudo usermod --add-subuids 100000-165535 --add-subgids 100000-165535 "$USER"`
then `podman system migrate`.

Plan runs mount the agents' state folders as overlays (`-v src:dst:O`). Rootless that needs a
recent kernel (5.13 or newer) or `fuse-overlayfs`. `suit doctor --deep` checks it.

## Stow
`sudo pacman -S stow`, then `./install.sh` from the repo root.

`suit doctor` reports anything on this list that is missing.
