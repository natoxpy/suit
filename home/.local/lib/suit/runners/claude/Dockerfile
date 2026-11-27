# Claude Code runner layer. Built on top of the suit base (or a base plus capabilities).
ARG BASE=localhost/suit-base
FROM ${BASE}

USER root
# The npm postinstall did not take effect in the build, so run it explicitly, then check it works.
RUN pacman -Syu --noconfirm nodejs npm \
 && npm install -g @anthropic-ai/claude-code \
 && node /usr/lib/node_modules/@anthropic-ai/claude-code/install.cjs \
 && claude --version \
 && npm cache clean --force \
 && pacman -Scc --noconfirm

# Keep Claude's state in the mounted folder, and leave updates to image rebuilds.
ENV CLAUDE_CONFIG_DIR=/home/node/.claude
ENV DISABLE_AUTOUPDATER=1
USER 1000:1000
