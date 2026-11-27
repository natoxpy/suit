# suit proxy: lets containers in network mode 'model' reach only the allowed hosts.
ARG BASE=localhost/suit-base
FROM ${BASE}

USER root
RUN pacman -Syu --noconfirm tinyproxy \
 && pacman -Scc --noconfirm
COPY tinyproxy.conf /etc/tinyproxy/suit.conf
USER 1000:1000

# -d: stay in the foreground (the container lives as long as tinyproxy does).
CMD ["tinyproxy", "-d", "-c", "/etc/tinyproxy/suit.conf"]
