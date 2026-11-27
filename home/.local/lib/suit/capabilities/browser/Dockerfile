USER root
RUN pacman -Syu --noconfirm firefox \
 && pacman -Scc --noconfirm
# Firefox's inner sandbox hangs when all capabilities are dropped. The container is the sandbox.
ENV MOZ_DISABLE_CONTENT_SANDBOX=1
USER 1000:1000
