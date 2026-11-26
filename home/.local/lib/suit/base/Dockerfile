# suit base: shared tools for every suit. Capabilities and agents are layered on top.
FROM docker.io/library/archlinux:latest

RUN pacman -Syu --noconfirm git ripgrep python curl ca-certificates \
 && pacman -Scc --noconfirm

# Fixed non-root user. At run time suit overrides the uid to match yours (--userns=keep-id).
RUN useradd -m -u 1000 -s /bin/bash node \
 && mkdir -p /workspace /scratch /plans \
 && chmod 755 /workspace /scratch /plans

WORKDIR /workspace
USER 1000:1000
