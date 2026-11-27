# A tools-only dev image: task workspaces and credentials are supplied at runtime,
# never copied into this public image. The only files copied in are the Pi
# package manifest and its lockfile.
#
# Pinned inputs (update deliberately, then rebuild and re-run the smoke tests):
#   - Fedora base image: tag + manifest-list digest
#       skopeo inspect --raw docker://registry.fedoraproject.org/fedora:45 | sha256sum
#   - .NET SDK: version + SHA512 of the linux-x64 tarball, from
#       https://github.com/dotnet/core/blob/main/release-notes/11.0/releases.json
#   - Pi and all its dependencies: pi/package-lock.json, generated through Socket
#       by scripts/update-pi-lock
# Fedora packages come from the live repositories and are upgraded on every build,
# so they are not reproducible; /usr/share/devbox/versions.txt records what a
# given image actually contains.
ARG FEDORA_VERSION=45
ARG FEDORA_DIGEST=sha256:1bd80cd53c142fe07d25dac925494e02fa7aec33534ea30440e74f85014359a1
FROM registry.fedoraproject.org/fedora:${FEDORA_VERSION}@${FEDORA_DIGEST}

ARG DOTNET_SDK_VERSION=11.0.100
ARG DOTNET_SDK_SHA512=1bec9cca2ec689b1e80245b84f2b53c9441d1aa6daccf2ceb27490768bffa95954fa585bd275def31069d874d543d9ba9e6591fe9ade2dbd9f34ec5c0fd0050c

# User-level installs (npm -g, dotnet tool install -g, uv tool install, pip --user)
# go to the dev user's home, which is on the task's ephemeral storage.
ENV LANG=C.UTF-8 \
    DOTNET_ROOT=/usr/share/dotnet \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1 \
    NUGET_XMLDOC_MODE=skip \
    NPM_CONFIG_PREFIX=/home/dev/.local \
    PI_SKIP_VERSION_CHECK=1 \
    TERM=xterm-256color \
    PATH="/home/dev/.local/bin:/home/dev/.dotnet/tools:/usr/share/dotnet:${PATH}"

RUN dnf -y upgrade --refresh \
    && dnf -y install \
        bash-completion \
        ca-certificates \
        catatonit \
        coreutils \
        curl \
        fd-find \
        findutils \
        fzf \
        gcc \
        gcc-c++ \
        git \
        git-lfs \
        gzip \
        java-25-openjdk-devel \
        jq \
        less \
        libicu \
        make \
        maven \
        maven-openjdk25 \
        nano \
        nodejs \
        npm \
        openssh-clients \
        procps-ng \
        python3 \
        python3-devel \
        python3-pip \
        python3-virtualenv \
        ripgrep \
        shadow-utils \
        tar \
        tmux \
        unzip \
        uv \
        which \
        zip \
    && dnf clean all \
    && rm -rf /var/cache/dnf

# The tarball is verified against the SHA512 published in Microsoft's release metadata.
RUN test "$(uname -m)" = x86_64 \
        || { echo "Only linux/amd64 is supported (pinned linux-x64 SDK hash)" >&2; exit 1; } \
    && curl --location --retry 5 --retry-all-errors --fail --silent --show-error \
        "https://builds.dotnet.microsoft.com/dotnet/Sdk/${DOTNET_SDK_VERSION}/dotnet-sdk-${DOTNET_SDK_VERSION}-linux-x64.tar.gz" \
        --output /tmp/dotnet-sdk.tar.gz \
    && echo "${DOTNET_SDK_SHA512}  /tmp/dotnet-sdk.tar.gz" | sha512sum --check --strict \
    && mkdir -p /usr/share/dotnet \
    && tar -xzf /tmp/dotnet-sdk.tar.gz -C /usr/share/dotnet \
    && rm -f /tmp/dotnet-sdk.tar.gz

# Pi is installed from the Socket-checked lockfile; npm ci verifies every package's
# integrity hash. Install scripts are skipped (Pi does not need any).
COPY pi/package.json pi/package-lock.json /opt/pi/
RUN cd /opt/pi \
    && npm ci --omit=dev --ignore-scripts --no-audit --no-fund \
    && npm cache clean --force \
    && ln -s /opt/pi/node_modules/.bin/pi /usr/local/bin/pi

# Pi needs tmux extended keys to tell Shift+Enter/Ctrl+Enter from Enter
# (tmux >= 3.5, see Pi's docs/tmux.md). Pi's version check is disabled above
# because Pi is pinned by the image; update it by rebuilding, not `pi update`.
RUN printf '%s\n' \
        'set -g extended-keys on' \
        'set -g extended-keys-format csi-u' \
        'set -g default-terminal "tmux-256color"' \
        'set -g history-limit 50000' \
        > /etc/tmux.conf

RUN groupadd --gid 10001 dev \
    && useradd --uid 10001 --gid 10001 --create-home --shell /bin/bash dev \
    && install -d --owner=10001 --group=10001 --mode=0775 /workspace /shared

RUN mkdir -p /usr/share/devbox \
    && { \
        echo "# devbox image contents (generated at build time)"; \
        echo "dotnet-sdk ${DOTNET_SDK_VERSION}"; \
        echo "pi $(node -p 'require("/opt/pi/node_modules/@earendil-works/pi-coding-agent/package.json").version')"; \
        echo; echo "# rpm -qa"; rpm -qa | sort; \
    } > /usr/share/devbox/versions.txt

USER 10001:10001
WORKDIR /workspace

# Kubernetes keeps each task pod alive independently of its attached terminal;
# leodev starts/attaches to Pi inside a tmux session using kubectl exec.
# catatonit runs as PID 1 in pause mode: it reaps orphaned processes and exits
# promptly on SIGTERM, so `leodev kill` does not wait for the grace period.
CMD ["/usr/libexec/catatonit/catatonit", "-P"]
