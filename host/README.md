# One-time host setup (suit never does these for you)

## Rootless podman
Install: `sudo pacman -S podman` (plus `fuse-overlayfs` if podman complains about storage).

Each user needs subordinate uid/gid ranges. Check:

    grep "$USER" /etc/subuid /etc/subgid

If missing: `sudo usermod --add-subuids 100000-165535 --add-subgids 100000-165535 "$USER"`
then `podman system migrate`.

## Stow
`sudo pacman -S stow`, then `./install.sh` from the repo root.

`suit doctor` reports anything on this list that is missing.
