# suit base: the small set of tools every suit has. Everything else is a capability.
FROM docker.io/library/archlinux:latest

RUN pacman -Syu --noconfirm \
      git ripgrep python curl ca-certificates unzip jq \
 && pacman -Scc --noconfirm

# Fixed non-root user. At run time suit overrides the uid to match yours (--userns=keep-id).
RUN useradd -m -u 1000 -s /bin/bash node \
 && mkdir -p /workspace /scratch \
 && chmod 755 /workspace /scratch

WORKDIR /workspace
USER 1000:1000
