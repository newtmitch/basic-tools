ARG DEBIAN_RELEASE=trixie
FROM debian:${DEBIAN_RELEASE}-slim AS base

ARG USERNAME=mitch
RUN apt-get -o APT::Update::Error-Mode=any update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends sudo && \
    useradd -m -s /bin/bash "$USERNAME" && \
    printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$USERNAME" > "/etc/sudoers.d/$USERNAME" && \
    chmod 0440 "/etc/sudoers.d/$USERNAME" && \
    rm -rf /var/lib/apt/lists/*

FROM base AS lint
RUN apt-get -o APT::Update::Error-Mode=any update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends shellcheck && \
    rm -rf /var/lib/apt/lists/*
COPY install-debian.sh /lint/
RUN bash -n /lint/install-debian.sh && shellcheck /lint/install-debian.sh

FROM debian:13.8-slim AS optiplex
ARG USERNAME=mitch
RUN <<'SETUP'
set -eu
if [ "$(dpkg --print-architecture)" != amd64 ]; then
    printf 'Build the optiplex target with --platform linux/amd64.\n' >&2
    exit 1
fi
cat > /etc/apt/sources.list.d/debian.sources <<'SOURCES'
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie
Components: main non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie-updates trixie-backports
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://deb.debian.org/debian-security
Suites: trixie-security
Components: main non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SOURCES
apt-get -o APT::Update::Error-Mode=any update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    apt-listchanges apt-utils bash-completion ca-certificates curl git less \
    locales ncurses-term openssh-client sudo tmux wget
printf 'en_US.UTF-8 UTF-8\n' > /etc/locale.gen
locale-gen
groupadd --gid 1000 "$USERNAME"
useradd -m --uid 1000 --gid 1000 --groups sudo --shell /bin/bash "$USERNAME"
# Public fixture password for testing sudo on a Docker terminal.
printf '%s:container-test-only\n' "$USERNAME" | chpasswd
rm -rf /var/lib/apt/lists/*
SETUP
COPY --chown=${USERNAME}:${USERNAME} install-debian.sh /home/${USERNAME}/install-debian.sh
ENV LANG=en_US.UTF-8 TERM=screen-256color
USER ${USERNAME}
WORKDIR /home/${USERNAME}
CMD ["bash", "--login"]

FROM base AS integration
ARG USERNAME=mitch
COPY --chown=${USERNAME}:${USERNAME} install-debian.sh /home/${USERNAME}/install-debian.sh
USER ${USERNAME}
WORKDIR /home/${USERNAME}
CMD ["bash", "--login"]
