# suit base: shared tools for every suit. Agents (runners) and capabilities are layered on top.
# NOTE: the second group of packages is the old all-in-one tool set. It moves into capabilities later.
FROM docker.io/library/archlinux:latest

RUN pacman -Syu --noconfirm \
      git ripgrep python curl ca-certificates \
      python-pip nodejs npm unzip poppler tesseract tesseract-data-eng firefox \
 && pacman -Scc --noconfirm

# Fixed non-root user. At run time suit overrides the uid to match yours (--userns=keep-id).
RUN useradd -m -u 1000 -s /bin/bash node \
 && mkdir -p /workspace /scratch \
 && chmod 755 /workspace /scratch

WORKDIR /workspace
USER 1000:1000
