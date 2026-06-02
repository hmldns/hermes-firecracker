# Universal Hermes base rootfs.
# Goal: ONE image, mounted ro across N VMs, with overlayfs+tmpfs for writes.
# Contents: Debian-12-slim + uv + Python 3.11 + Node 22 + ffmpeg + ripgrep
#           + hermes-agent (pinned) + faster-whisper model preloaded.
# NOT here: any project-specific config, secrets, skills, or memories
#           — those live on per-VM skills.ext4 + state.ext4.

FROM debian:12-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LC_ALL=C.UTF-8 \
    LANG=C.UTF-8 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# Base tools — keep tight; this is the ro layer everyone shares.
RUN apt-get update && apt-get install -y --no-install-recommends \
      iproute2 iputils-ping ca-certificates curl wget bash \
      procps dnsutils util-linux mount e2fsprogs xz-utils \
      sysvinit-utils sysvinit-core acpid \
      ffmpeg ripgrep git tini \
      less nano vim-tiny xxd \
      libsqlite3-0 \
      openssh-server \
      python3 python3-venv python3-pip \
 && rm -rf /var/lib/apt/lists/* /usr/share/doc /usr/share/man /usr/share/info

# --- SSH layer (universal base; NO key baked here) ---
# opt-in per VM via kernel cmdline (hermes.ssh=1); init.sh starts sshd if set.
# authorized_keys is synthesized per-VM by `hermesctl init` from the host's
# ~/.ssh/*.pub and written into the state mount; sshd reads from there.
# Key-only auth, root login allowed by key, no passwords.
RUN mkdir -p /run/sshd \
 && ssh-keygen -A \
 && sed -i \
      -e 's/^#\?PermitRootLogin.*/PermitRootLogin prohibit-password/' \
      -e 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' \
      -e 's/^#\?ChallengeResponseAuthentication.*/ChallengeResponseAuthentication no/' \
      -e 's/^#\?KbdInteractiveAuthentication.*/KbdInteractiveAuthentication no/' \
      -e 's/^#\?UsePAM.*/UsePAM no/' \
      -e 's/^#\?PubkeyAuthentication.*/PubkeyAuthentication yes/' \
      -e 's|^#\?AuthorizedKeysFile.*|AuthorizedKeysFile /var/lib/hermes/state/authorized_keys|' \
      /etc/ssh/sshd_config \
 && printf '\n# hermes defaults\nPort 22\nListenAddress 0.0.0.0\nMaxAuthTries 3\nLoginGraceTime 30\nStrictModes no\n' >> /etc/ssh/sshd_config

# Node 22 (via NodeSource is heavy; use the nvm-style tarball)
RUN ARCH="$(dpkg --print-architecture)" \
 && case "$ARCH" in amd64) NODE_ARCH=x64 ;; arm64) NODE_ARCH=arm64 ;; *) exit 1 ;; esac \
 && NODE_VER=v22.11.0 \
 && curl -fsSL "https://nodejs.org/dist/${NODE_VER}/node-${NODE_VER}-linux-${NODE_ARCH}.tar.xz" \
      | tar -xJf - -C /usr/local --strip-components=1

# uv (fast python package manager — used to install hermes-agent)
RUN curl -fsSL https://astral.sh/uv/install.sh | UV_INSTALL_DIR=/usr/local/bin sh

# Hermes-agent installed into /opt/hermes (a uv tool venv).
# Pin version via build-arg so VERSION file can record it.
ARG HERMES_VERSION=0.15.2
RUN UV_TOOL_DIR=/opt/hermes-tools \
    UV_TOOL_BIN_DIR=/opt/hermes/bin \
    uv tool install --python 3.11 "hermes-agent==${HERMES_VERSION}" \
 && ln -sf /opt/hermes/bin/hermes /usr/local/bin/hermes

# NOTE: faster-whisper model preload deferred to v2 — system python3 can't
# import from the /opt/hermes uv-tool venv, and installing the [messaging]
# extra in this base would force every project to carry it. First voice
# transcription in a guest will download the model into state.ext4 cache.

# Bake init script — invoked by Firecracker as PID 1.
COPY rootfs/sbin/hermes-init /sbin/hermes-init
RUN chmod +x /sbin/hermes-init

# Mount points (empty dirs; populated at boot from drives)
RUN mkdir -p /opt/hermes-config /var/lib/hermes/state /run/hermes \
 && printf 'proc /proc proc defaults 0 0\nsysfs /sys sysfs defaults 0 0\n' > /etc/fstab \
 && printf 'hermes-guest\n' > /etc/hostname \
 && useradd -r -u 1000 -d /var/lib/hermes -s /bin/bash hermes 2>/dev/null || true \
 && rm -f /etc/init.d/* 2>/dev/null || true

# Build manifest — read by hermesctl base info.
ARG BUILD_TS=unknown
RUN printf 'hermes_version=%s\nbuild_ts=%s\nbase=debian-12-slim\npython=3.11\nnode=22\n' \
      "${HERMES_VERSION}" "${BUILD_TS}" > /etc/hermes-base.manifest
