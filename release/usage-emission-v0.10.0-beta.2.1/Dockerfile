# syntax=docker/dockerfile:1@sha256:87999aa3d42bdc6bea60565083ee17e86d1f3339802f543c0d03998580f9cb89

# The source tree supplied as this build context is checked out at SOURCE_COMMIT
# by the release workflow. Base image indexes are pinned for both amd64 and arm64.
FROM rust:1-alpine@sha256:3c38f3f82c2f3d73da3b38e18d279393a04cb43ddded0e35088a8c3324d40900 AS builder
RUN apk add --no-cache cmake make perl
WORKDIR /build
COPY Cargo.toml Cargo.lock ./
COPY crates/openab-core/Cargo.toml crates/openab-core/Cargo.toml
COPY crates/openab-gateway/Cargo.toml crates/openab-gateway/Cargo.toml
RUN mkdir -p src crates/openab-core/src crates/openab-gateway/src \
    && echo 'fn main() {}' > src/main.rs \
    && echo '' > crates/openab-core/src/lib.rs \
    && echo '' > crates/openab-gateway/src/lib.rs \
    && cargo build --release --locked \
    && rm -rf src crates/openab-core/src crates/openab-gateway/src
COPY crates/ crates/
COPY src/ src/
RUN touch src/main.rs crates/openab-core/src/lib.rs crates/openab-gateway/src/lib.rs \
    && cargo build --release --locked

FROM node:22-alpine@sha256:16e22a550f3863206a3f701448c45f7912c6896a62de43add43bb9c86130c3e2

RUN apk add --no-cache \
      bubblewrap \
      ca-certificates \
      curl \
      gcompat \
      git \
      github-cli \
      libgcc \
      procps-ng \
      ripgrep \
      socat \
      tini \
      unzip

ARG NPM_VERSION=12.0.1
ARG CODEX_ACP_VERSION=1.1.4
ARG CODEX_VERSION=0.144.1
RUN npm install --global "npm@${NPM_VERSION}" --fetch-retries=3 \
    && npm install --global \
      "@agentclientprotocol/codex-acp@${CODEX_ACP_VERSION}" \
      "@openai/codex@${CODEX_VERSION}" \
      --fetch-retries=3 \
    && npm cache clean --force \
    && rm -rf /root/.npm

ENV HOME=/home/node
WORKDIR /home/node

COPY --from=builder --chown=node:node /build/target/release/openab /usr/local/bin/openab
COPY --chown=root:root LICENSE /usr/share/licenses/openab/LICENSE
COPY --chown=root:root .release/THIRD_PARTY_NOTICES.md /usr/share/licenses/openab/THIRD_PARTY_NOTICES.md

RUN mkdir -p /home/node/.codex \
    && chown -R node:node /home/node

USER node
HEALTHCHECK --interval=30s --timeout=5s --retries=3 \
  CMD pgrep -x openab || exit 1
ENV OPENAB_AGENT_COMMAND="codex-acp"
ENV OPENAB_AGENT_AUTH_COMMAND="codex login --device-auth"

ENTRYPOINT ["tini", "--"]
CMD ["openab", "run", "-c", "/etc/openab/config.toml"]
