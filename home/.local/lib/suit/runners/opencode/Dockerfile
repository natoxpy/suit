# opencode runner layer. Built on top of the suit base (or a base plus capabilities).
ARG BASE=localhost/suit-base
FROM ${BASE}

USER root
RUN pacman -Syu --noconfirm opencode \
 && pacman -Scc --noconfirm
USER 1000:1000
