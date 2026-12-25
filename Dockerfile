# Choosing Debian Slim base because it already includes glibc and 64-bit libraries needed to run Factorio. Disregarded Alpine having to compile glibc by hand - adding complexity I don't need and with neglible size benefits.
# trixie = Debian 13

# Exact Factorio headless version + Wube's published SHA-256 (https://factorio.com/download/sha256sums/).
# Bumped automatically by .github/workflows/05.yml when a new stable release ships. Changing these busts the build cache.
# Declared ONCE here (global scope); stages inherit them with a bare ARG. 01.yml/05.yml expect exactly one line each.
ARG FACTORIO_VERSION=2.1.28
ARG FACTORIO_SHA256=5f207455970c4cfb9eee40c258c08122c7544a2b1f2bcf9d02bb94d901c33cbb

#==============================================================================
# Stage 1: download + verify + unpack. curl and xz-utils never reach the final image.
#==============================================================================
FROM debian:trixie-20261218-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS fetch
ARG FACTORIO_VERSION
ARG FACTORIO_SHA256
ARG DEBIAN_FRONTEND=noninteractive
# Fail the download step if any command in a pipe fails (e.g. the checksum check)
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    xz-utils && \
    rm -rf /var/lib/apt/lists/*

RUN FACTORIO_DOWNLOAD_URL="https://factorio.com/get-download/${FACTORIO_VERSION}/headless/linux64" && \
    echo "Downloading Factorio ${FACTORIO_VERSION} from: $FACTORIO_DOWNLOAD_URL" && \
    curl -fsSL --retry 3 "$FACTORIO_DOWNLOAD_URL" -o /tmp/factorio_headless.tar.xz && \
    echo "${FACTORIO_SHA256}  /tmp/factorio_headless.tar.xz" | sha256sum -c - && \
    tar -xJf /tmp/factorio_headless.tar.xz -C /opt && \
    rm /tmp/factorio_headless.tar.xz && \
    mkdir -p /opt/factorio/log /opt/factorio/config /opt/factorio/saves /opt/factorio/mods /opt/factorio/scenarios /opt/factorio/script-output

#==============================================================================
# Stage 2: runtime
#==============================================================================
FROM debian:trixie-20261218-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

# Arguments can only be set at build time, not runtime, and are baked into the build meta data. Do not put secrets in here.
ARG DEBIAN_FRONTEND=noninteractive
ARG FACTORIO_VERSION

# Install runtime dependencies and patch the base image before setting runtime metadata.
RUN apt-get update && \
    apt-get upgrade -y --no-install-recommends && \
    apt-get install -y --no-install-recommends \
    ca-certificates \
    gosu \
    jq \
    openssl \
    tzdata && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

# Default Environment variables. Use Docker Secrets instead of passing user credentials as build or run time variables/arguments that can forever live in build meta data.
ENV LOAD_LATEST_SAVE=true \
    SAVE_NAME="" \
    TZ="" \
    FACTORIO_VERSION="${FACTORIO_VERSION}" \
    SERVER_NAME="" \
    SERVER_DESCRIPTION="" \
    TAGS="" \
    MAX_PLAYERS=0 \
    IS_PUBLIC=false \
    IS_LAN=true \
    REQUIRE_USER_VERIFICATION=false \
    ALLOWCOMMANDS=admins-only \
    AUTOSAVE_INTERVAL=10 \
    AUTOSAVE_SLOTS=5 \
    AUTOSAVE_SERVER_ONLY=false \
    AFK_AUTOKICK_INTERVAL=0 \
    AUTO_PAUSE=true \
    AUTO_PAUSE_WHEN_PLAYERS_CONNECT=false \
    ONLY_ADMINS_CAN_PAUSE=true \
    IGNORE_PLAYER_LIMIT_FOR_RETURNING_PLAYERS=false \
    #Use to set container permissions equal to the UID/GID of the host; otherwise, volume mounts will break. Setting default to avoid using 1000.
    UID=845 \
    GID=845 \
    #NETWORKING
    PORT=34197 \
    RCON_PORT=27015
    #commentted out and used default settings from server-settings.json sample
    #MINIMUM_SEGMENT_SIZE=25 \
    #MINIMUM_SEGMENT_SIZE_PEER_COUNT=20 \
    #MAXIMUM_SEGMENT_SIZE=100 \
    #MAXIMUM_SEGMENT_SIZE_PEER_COUNT=10 \
    #MINIMUM_LATENCY_IN_TICKS=2 \
    #MAX_HEARTBEATS_PER_SECOND=60 \
    #MAX_UPLOAD_SLOTS=5 \
    #MAX_UPLOAD_IN_KILOBYTES_PER_SECOND=0

# Metadata
LABEL maintainer="https://github.com/slautomaton/factorio>" \
      description="Containerized dedicated server for Factorio Space Age with mod support" \
      version="1.0.0" \
      author="slautomaton"

# Create factorio user and group (same UID/GID defaults as before: ENV UID/GID above)
RUN groupadd -o -g "${GID}" factorio \
  && useradd --create-home --no-log-init -o -u "${UID}" -g "${GID}" factorio

# Copy the verified game install in ONE layer, already owned by the default UID:GID.
# A separate `RUN chown -R` would store a second full copy of the game in a new layer.
# 845:845 must match the ENV UID/GID defaults above; runfactorio.sh re-owns at runtime if the host UID/GID differ.
COPY --from=fetch --chown=845:845 /opt/factorio /opt/factorio

# Game binaries will be in /opt/factorio/bin, saves and mods in /opt/factorio/ and config in /opt/factorio
# WORKDIR /opt/factorio

# Expose game server port (UDP) and RCON port (TCP)
EXPOSE 34197/udp 27015/tcp

# To create named volume points that reside within the container
# VOLUME ["/opt/factorio"]

# Copy entrypoint script executable in one step; sed strips CRLF in case of a Windows checkout (sed -i keeps the mode)
COPY --chmod=755 runfactorio.sh /runfactorio.sh
RUN sed -i 's/\r$//' /runfactorio.sh

# Set entrypoint
ENTRYPOINT ["/bin/bash"]
CMD ["/runfactorio.sh"]
