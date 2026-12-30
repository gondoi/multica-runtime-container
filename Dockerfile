# Multica runtime home-base — thin baseline image.
#
# Ships: OS essentials, Multica CLI, cursor-agent + Claude Code + OpenAI Codex +
# Google Antigravity + Pi CLIs (the agent CLI harnesses this image
# gates/authenticates), asdf (+ plugin install), tini, non-root agent user. No
# consumer repo trees. No other agent CLIs.
# Harness invocation/protocol parsing belongs to the Multica CLI, not this image.
# No mise (asdf is the locked version manager).
#
# Build:  docker build -t multica-runtime:local .
# Shell:  docker run -it --rm multica-runtime:local
#
# Base: Debian bookworm-slim (stack-agnostic; language toolchains via asdf later).
# Digest-pinned so the base image is reproducible and Renovate can propose digest
# bumps (see docs/dependency-updates.md). Bump the digest deliberately: each
# digest bump carries Debian security updates.
FROM debian:bookworm-slim@sha256:8fc23199a66929a35c183c2592c022cd5a99f07fd512fc0e1b9cee4b7329fe2c

ARG DEBIAN_FRONTEND=noninteractive
ARG ASDF_VERSION=v0.20.3
# Pin Multica CLI + Cursor agent for reproducible builds; bump deliberately.
# The Multica release publishes `checksums.txt` next to the tarball, so the CLI
# needs no paired hash ARG (the build fetches and enforces it). Cursor publishes
# no checksum file, so the cursor-agent tarball is pinned by per-target SHA-256
# — bump those together with CURSOR_AGENT_VERSION (see README "Checksum
# verification and version bumps").
ARG MULTICA_VERSION=0.19.0
ARG CURSOR_AGENT_VERSION=2026.12.02-8b70b6c
ARG CURSOR_AGENT_PACKAGE_SHA256_LINUX_X64=bdc477a892e6547e905cf4b3bbaca5fcd2c5883f60bff15af97eeb7a740d3553
ARG CURSOR_AGENT_PACKAGE_SHA256_LINUX_ARM64=716f0f243dc10201a239497494eafbefeabed5b7ec6d78e72235c2bb20a4d933
# Claude Code CLI (native binary, no Node in the image). Pinned + checksum
# verified against downloads.claude.ai's manifest. INSTALL_CLAUDE_CLI=false
# produces a Cursor-only image (~330 MB smaller) for deployments that never run
# the claude harness — the boot gate then rejects MULTICA_AGENT_CLI=claude.
ARG CLAUDE_CODE_VERSION=2.1.358
ARG INSTALL_CLAUDE_CLI=true
# OpenAI Codex CLI (native Rust binary, no Node in the image). Pinned to a
# github.com/openai/codex release tag and checksum-verified against the SHA-256
# published with that release's assets (no `curl | sh`), so the build is
# reproducible and the pin is auditable. INSTALL_CODEX_CLI=false produces an
# image without it (~310 MB smaller); the boot gate then rejects
# MULTICA_AGENT_CLI=codex with an actionable message.
ARG CODEX_VERSION=0.167.0
ARG INSTALL_CODEX_CLI=true
# Per-target SHA-256 of codex-package-<target>.tar.gz for rust-v${CODEX_VERSION}.
# Bump together with CODEX_VERSION: the build refuses to install an unverified
# or unpinned binary.
ARG CODEX_PACKAGE_SHA256_LINUX_X64=3bbf75e83de6b58aed28f2cf6e33ad423ec31fd4700a1457b94be557ea5a7c6e
ARG CODEX_PACKAGE_SHA256_LINUX_ARM64=0de261ecf1e7f3028a7952f03fca2093f749277d38590b78bb32f8567756bbb7
# Google Antigravity CLI (`agy`, native Go binary, no Node in the image).
# Pinned to a github.com/google-antigravity/antigravity-cli release tag (bare
# X.Y.Z, no `v` prefix). Upstream publishes NO checksums file, so the tarball is
# pinned by per-target SHA-256 — bump those together with ANTIGRAVITY_VERSION
# (see docs/dependency-updates.md). INSTALL_ANTIGRAVITY_CLI=false produces an
# image without it (~320 MB smaller on disk; the binary itself is ~304 MB, the
# download ~110 MB); the boot gate then rejects
# MULTICA_AGENT_CLI=antigravity with an actionable message.
ARG ANTIGRAVITY_VERSION=1.5.25
ARG INSTALL_ANTIGRAVITY_CLI=true
# SHA-256 of agy_cli_linux_{x64,arm64}.tar.gz for tag ${ANTIGRAVITY_VERSION}.
ARG ANTIGRAVITY_PACKAGE_SHA256_LINUX_X64=1b46028b579c9e14ddff352caa5d921a4e9c6bd81cdfa936ab4c48ec5c217210
ARG ANTIGRAVITY_PACKAGE_SHA256_LINUX_ARM64=b0b2245872d8d1663d62567ecb8c58138c92597aca8ebaabcdfa30b03bfb9115
# Pi coding agent CLI (`pi`, native Bun-compiled binary, no Node in the image).
# Pinned to a github.com/earendil-works/pi release tag and verified against the
# SHA256SUMS file published with that release (no `curl | sh`). The tarball is
# ~57 MB compressed / ~126 MB on disk. INSTALL_PI_CLI=false produces an image
# without it; the boot gate then rejects MULTICA_AGENT_CLI=pi with an
# actionable message. Provider API keys (DEEPSEEK_API_KEY primary, OPENROUTER_API_KEY
# or another Pi provider key) are supplied only at runtime — never baked in.
ARG PI_VERSION=1.12.0
ARG INSTALL_PI_CLI=true
# GitHub CLI (pinned). Installed as gh-real; /usr/local/bin/gh is bin/gh-wrapper.sh.
ARG GH_VERSION=2.108.0
# AWS CLI v2 (pinned). No baked-in credentials — see README AWS auth tiers.
ARG AWS_CLI_VERSION=2.44.11
# Upstream synfinatic/aws-sso-cli (not fuel-internal -eks). Pin deliberately.
ARG AWS_SSO_VERSION=2.4.1

# ── System deps (language-agnostic) ──────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
    bubblewrap \
    ca-certificates \
    curl \
    git \
    jq \
    openssl \
    openssh-client \
    procps \
    tini \
    unzip \
    xz-utils \
    && rm -rf /var/lib/apt/lists/*

# ── Non-root user ─────────────────────────────────────────────────────────
RUN groupadd -g 10001 agent && \
    useradd -u 10001 -g agent -m -s /bin/bash agent && \
    mkdir -p /home/agent/.local/bin \
             /home/agent/.local/share/asdf \
             /home/agent/.asdf \
             /home/agent/.multica \
             /home/agent/workspaces \
             /home/agent/.cache \
             /home/agent/.config && \
    chown -R agent:agent /home/agent
ENV HOME=/home/agent

# ── asdf (Go binary; plugin install at runtime — no toolchains baked) ────
RUN arch="$(dpkg --print-architecture)" && \
    case "$arch" in \
      amd64) asdf_arch=amd64 ;; \
      arm64) asdf_arch=arm64 ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac && \
    curl -fsSL "https://github.com/asdf-vm/asdf/releases/download/${ASDF_VERSION}/asdf-${ASDF_VERSION}-linux-${asdf_arch}.tar.gz" \
      | tar -xz -C /usr/local/bin asdf && \
    chmod +x /usr/local/bin/asdf

# ── Pinned-tarball verifier (shared by the multica/cursor installs) ──────
COPY bin/verify-sha256.sh /usr/local/bin/verify-sha256.sh
RUN chmod 0755 /usr/local/bin/verify-sha256.sh

# ── Multica CLI (pinned release tarball, SHA-256 verified) ───────────────
# The release ships `checksums.txt` alongside the tarball, so the expected hash
# is read from the same release rather than duplicated in an ARG: a
# MULTICA_VERSION bump stays self-consistent, while a release that drops,
# renames or corrupts the tarball (or the checksums file) fails the build
# instead of installing bytes nobody verified.
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) m_arch=amd64 ;; \
      arm64) m_arch=arm64 ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac; \
    m_base="https://github.com/multica-ai/multica/releases/download/v${MULTICA_VERSION}"; \
    m_tar="multica-cli-${MULTICA_VERSION}-linux-${m_arch}.tar.gz"; \
    mkdir -p /tmp/multica; \
    curl -fsSL "$m_base/checksums.txt" -o /tmp/multica/checksums.txt; \
    m_sha="$(awk -v f="$m_tar" '$2 == f { print $1; exit }' /tmp/multica/checksums.txt)"; \
    curl -fsSL "$m_base/$m_tar" -o "/tmp/multica/$m_tar"; \
    /usr/local/bin/verify-sha256.sh "/tmp/multica/$m_tar" "$m_sha" \
      "multica CLI ${MULTICA_VERSION} (linux-${m_arch})"; \
    tar -xzf "/tmp/multica/$m_tar" -C /usr/local/bin multica; \
    rm -rf /tmp/multica; \
    chmod 0755 /usr/local/bin/multica

# ── cursor-agent (pinned lab package, SHA-256 verified) ──────────────────
# Cursor publishes no checksum artifact for `agent-cli-package.tar.gz`, so the
# hash of the exact pinned build is recorded per target above and enforced here
# before extraction. A CURSOR_AGENT_VERSION bump that does not also update the
# matching CURSOR_AGENT_PACKAGE_SHA256_LINUX_* value fails the build.
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) c_arch=x64; c_sha="${CURSOR_AGENT_PACKAGE_SHA256_LINUX_X64}" ;; \
      arm64) c_arch=arm64; c_sha="${CURSOR_AGENT_PACKAGE_SHA256_LINUX_ARM64}" ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac; \
    mkdir -p /tmp/cursor \
      /home/agent/.local/share/cursor-agent/versions/${CURSOR_AGENT_VERSION}; \
    curl -fsSL "https://downloads.cursor.com/lab/${CURSOR_AGENT_VERSION}/linux/${c_arch}/agent-cli-package.tar.gz" \
      -o /tmp/cursor/agent-cli-package.tar.gz; \
    /usr/local/bin/verify-sha256.sh /tmp/cursor/agent-cli-package.tar.gz "$c_sha" \
      "cursor-agent ${CURSOR_AGENT_VERSION} (linux-${c_arch})"; \
    tar --strip-components=1 -xzf /tmp/cursor/agent-cli-package.tar.gz \
      -C /home/agent/.local/share/cursor-agent/versions/${CURSOR_AGENT_VERSION}; \
    rm -rf /tmp/cursor; \
    ln -sf /home/agent/.local/share/cursor-agent/versions/${CURSOR_AGENT_VERSION}/cursor-agent /usr/local/bin/cursor-agent; \
    ln -sf /home/agent/.local/share/cursor-agent/versions/${CURSOR_AGENT_VERSION}/cursor-agent /usr/local/bin/agent; \
    chown -R agent:agent /home/agent/.local

# ── Claude Code CLI (pinned native binary; no Node, no baked credentials) ──
# Downloaded straight from Anthropic's release host and verified against the
# documented per-platform SHA-256 (not `curl | bash`), so the build is
# reproducible and the pin is auditable. Auth is env-only at runtime
# (ANTHROPIC_API_KEY / CLAUDE_CODE_OAUTH_TOKEN / ANTHROPIC_AUTH_TOKEN) — see
# README "Agent CLI harnesses".
RUN set -eux; \
    if [ "${INSTALL_CLAUDE_CLI}" != "true" ]; then \
      echo "claude CLI: skipped (INSTALL_CLAUDE_CLI=${INSTALL_CLAUDE_CLI})"; \
      exit 0; \
    fi; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) c_platform=linux-x64 ;; \
      arm64) c_platform=linux-arm64 ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac; \
    base="https://downloads.claude.ai/claude-code-releases/${CLAUDE_CODE_VERSION}"; \
    want="$(curl -fsSL "$base/manifest.json" | jq -r --arg p "$c_platform" '.platforms[$p].checksum // empty')"; \
    if ! printf '%s' "$want" | grep -Eq '^[0-9a-f]{64}$'; then \
      echo "claude CLI: no manifest checksum for $c_platform (version ${CLAUDE_CODE_VERSION})" >&2; \
      exit 1; \
    fi; \
    mkdir -p /usr/local/lib/claude; \
    curl -fsSL "$base/$c_platform/claude" -o /usr/local/lib/claude/claude; \
    printf '%s  %s\n' "$want" /usr/local/lib/claude/claude | sha256sum -c -; \
    chmod 755 /usr/local/lib/claude/claude; \
    ln -sf /usr/local/lib/claude/claude /usr/local/bin/claude; \
    mkdir -p /home/agent/.claude; \
    chown agent:agent /home/agent/.claude; \
    claude --version

# ── OpenAI Codex CLI (pinned native binary; no Node, no baked credentials) ─
# Downloaded from the openai/codex GitHub release for the pinned tag and
# verified against the SHA-256 published with that release (not `curl | sh`).
# Installed from the release's *package* layout (bin/codex + codex-path/rg +
# codex-resources/bwrap) rather than the bare single binary: codex resolves
# those helpers relative to its real executable and warns/fails when they are
# missing (its own "create PATH aliases" step cannot write into this image's
# root-owned PATH dirs). The package's voice/ and remote-exec-server payloads
# are not extracted — the daemon runs codex locally, without either.
# Auth is provisioned at runtime: OPENAI_API_KEY (env or Secret file) is turned
# into $CODEX_HOME/auth.json by bin/agent-harness.sh, or an auth.json from
# `codex login` is projected in — see README "Agent CLI harnesses".
# bubblewrap (installed above) is what codex's Linux sandbox uses for
# workspace-write; a bundled copy also ships in codex-resources/bwrap.
RUN set -eux; \
    if [ "${INSTALL_CODEX_CLI}" != "true" ]; then \
      echo "codex CLI: skipped (INSTALL_CODEX_CLI=${INSTALL_CODEX_CLI})"; \
      exit 0; \
    fi; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) codex_target=x86_64-unknown-linux-musl; codex_sha="${CODEX_PACKAGE_SHA256_LINUX_X64}" ;; \
      arm64) codex_target=aarch64-unknown-linux-musl; codex_sha="${CODEX_PACKAGE_SHA256_LINUX_ARM64}" ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac; \
    if ! printf '%s' "$codex_sha" | grep -Eq '^[0-9a-f]{64}$'; then \
      echo "codex CLI: no pinned SHA-256 for $arch (set CODEX_PACKAGE_SHA256_LINUX_*)" >&2; \
      exit 1; \
    fi; \
    mkdir -p /tmp/codex /usr/local/lib/codex; \
    curl -fsSL "https://github.com/openai/codex/releases/download/rust-v${CODEX_VERSION}/codex-package-${codex_target}.tar.gz" \
      -o /tmp/codex/codex-package.tar.gz; \
    printf '%s  %s\n' "$codex_sha" /tmp/codex/codex-package.tar.gz | sha256sum -c -; \
    tar -xzf /tmp/codex/codex-package.tar.gz -C /usr/local/lib/codex \
      bin/codex codex-path/rg codex-resources/bwrap codex-package.json; \
    rm -rf /tmp/codex; \
    chmod 0755 /usr/local/lib/codex/bin/codex /usr/local/lib/codex/codex-path/rg /usr/local/lib/codex/codex-resources/bwrap; \
    ln -sf /usr/local/lib/codex/bin/codex /usr/local/bin/codex; \
    # Codex re-execs itself as `codex-linux-sandbox` (the Linux sandbox helper)
    # and cannot create that alias itself in this image (PATH dirs are
    # root-owned, so its "could not create PATH aliases" path is not available).
    ln -sf /usr/local/lib/codex/bin/codex /usr/local/bin/codex-linux-sandbox; \
    mkdir -p /home/agent/.codex; \
    chown agent:agent /home/agent/.codex; \
    codex --version

# ── Google Antigravity CLI (`agy`; pinned tarball; no baked credentials) ──
# Downloaded from the google-antigravity/antigravity-cli GitHub release for the
# pinned tag. Upstream publishes no checksums file, so the hash of each
# per-target tarball is pinned above and enforced with verify-sha256.sh BEFORE
# extraction — a version bump that forgets its paired hash fails the build.
# The tarball contains ONE file: `antigravity` (the `agy` executable; ~304 MB
# uncompressed, so INSTALL_ANTIGRAVITY_CLI=false saves ~320 MB of image size).
# Auth is provisioned at runtime on the Gemini API-key tier: GEMINI_API_KEY (env
# or Secret file) plus `"modelProvider": "gemini"` in
# ~/.gemini/antigravity-cli/settings.json, which bin/agent-harness.sh writes at
# boot when the key is present — see README "Agent CLI harnesses".
RUN set -eux; \
    if [ "${INSTALL_ANTIGRAVITY_CLI}" != "true" ]; then \
      echo "agy CLI: skipped (INSTALL_ANTIGRAVITY_CLI=${INSTALL_ANTIGRAVITY_CLI})"; \
      exit 0; \
    fi; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) a_arch=x64; a_sha="${ANTIGRAVITY_PACKAGE_SHA256_LINUX_X64}" ;; \
      arm64) a_arch=arm64; a_sha="${ANTIGRAVITY_PACKAGE_SHA256_LINUX_ARM64}" ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac; \
    mkdir -p /tmp/antigravity /usr/local/lib/antigravity; \
    curl -fsSL "https://github.com/google-antigravity/antigravity-cli/releases/download/${ANTIGRAVITY_VERSION}/agy_cli_linux_${a_arch}.tar.gz" \
      -o /tmp/antigravity/agy_cli_linux.tar.gz; \
    /usr/local/bin/verify-sha256.sh /tmp/antigravity/agy_cli_linux.tar.gz "$a_sha" \
      "agy ${ANTIGRAVITY_VERSION} (linux-${a_arch})"; \
    tar -xzf /tmp/antigravity/agy_cli_linux.tar.gz -C /usr/local/lib/antigravity antigravity; \
    rm -rf /tmp/antigravity; \
    chmod 0755 /usr/local/lib/antigravity/antigravity; \
    ln -sf /usr/local/lib/antigravity/antigravity /usr/local/bin/agy; \
    mkdir -p /home/agent/.gemini/antigravity-cli; \
    chown -R agent:agent /home/agent/.gemini; \
    agy --version

# ── Pi coding agent CLI (pinned tarball; no baked credentials) ───────────
# Downloaded from the earendil-works/pi GitHub release for the pinned tag and
# verified against the SHA256SUMS published with that release. The tarball is a
# directory bundle (pi/pi + its assets); it is installed under /usr/local/lib/pi
# and symlinked as /usr/local/bin/pi. Auth is env-only at runtime
# (DEEPSEEK_API_KEY, OPENROUTER_API_KEY or another Pi provider API key) — see
# README "Pi credential tiers".
RUN set -eux; \
    if [ "${INSTALL_PI_CLI}" != "true" ]; then \
      echo "pi CLI: skipped (INSTALL_PI_CLI=${INSTALL_PI_CLI})"; \
      exit 0; \
    fi; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) pi_arch=x64 ;; \
      arm64) pi_arch=arm64 ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac; \
    base="https://github.com/earendil-works/pi/releases/download/v${PI_VERSION}"; \
    pi_tar="pi-linux-${pi_arch}.tar.gz"; \
    mkdir -p /tmp/pi /usr/local/lib/pi; \
    curl -fsSL "$base/SHA256SUMS" -o /tmp/pi/SHA256SUMS; \
    pi_sha="$(awk -v f="$pi_tar" '$2 == f { print $1; exit }' /tmp/pi/SHA256SUMS)"; \
    if ! printf '%s' "$pi_sha" | grep -Eq '^[0-9a-f]{64}$'; then \
      echo "pi CLI: no SHA256SUMS entry for $pi_tar (version ${PI_VERSION})" >&2; \
      exit 1; \
    fi; \
    curl -fsSL "$base/$pi_tar" -o "/tmp/pi/$pi_tar"; \
    /usr/local/bin/verify-sha256.sh "/tmp/pi/$pi_tar" "$pi_sha" \
      "pi ${PI_VERSION} (linux-${pi_arch})"; \
    tar -xzf "/tmp/pi/$pi_tar" -C /usr/local/lib/pi --strip-components=1; \
    rm -rf /tmp/pi; \
    chmod 0755 /usr/local/lib/pi/pi; \
    ln -sf /usr/local/lib/pi/pi /usr/local/bin/pi; \
    mkdir -p /home/agent/.pi/agent; \
    chown -R agent:agent /home/agent/.pi; \
    pi --version

# ── GitHub CLI (pinned release tarball; wrapper installed below) ─────────
RUN arch="$(dpkg --print-architecture)" && \
    case "$arch" in \
      amd64) gh_arch=amd64 ;; \
      arm64) gh_arch=arm64 ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac && \
    curl -fsSL "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${gh_arch}.tar.gz" \
      | tar -xz -C /usr/local/bin --strip-components=2 "gh_${GH_VERSION}_linux_${gh_arch}/bin/gh" && \
    mv /usr/local/bin/gh /usr/local/bin/gh-real && \
    chmod +x /usr/local/bin/gh-real && \
    /usr/local/bin/gh-real --version

# ── AWS CLI v2 (pinned official installer; no credentials baked in) ──────
# Auth is resolved at runtime by the SDK's default chain (env vars, IRSA web
# identity token, EC2/ECS instance role, or a mounted ~/.aws config/credentials
# file) — see README "AWS CLI auth tiers". Nothing here writes credentials.
RUN arch="$(dpkg --print-architecture)" && \
    case "$arch" in \
      amd64) aws_arch=x86_64 ;; \
      arm64) aws_arch=aarch64 ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac && \
    curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${aws_arch}-${AWS_CLI_VERSION}.zip" -o /tmp/awscliv2.zip && \
    unzip -q /tmp/awscliv2.zip -d /tmp && \
    /tmp/aws/install && \
    rm -rf /tmp/awscliv2.zip /tmp/aws && \
    aws --version

# ── Upstream aws-sso (Aaron Turner) — fixed path for credential_process ──
RUN mkdir -p /usr/local/libexec && \
    arch="$(dpkg --print-architecture)" && \
    case "$arch" in \
      amd64) sso_arch=amd64 ;; \
      arm64) sso_arch=arm64 ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac && \
    curl -fsSL "https://github.com/synfinatic/aws-sso-cli/releases/download/v${AWS_SSO_VERSION}/aws-sso-${AWS_SSO_VERSION}-linux-${sso_arch}" \
      -o /usr/local/libexec/aws-sso && \
    chmod 755 /usr/local/libexec/aws-sso

# ── Forge HTTPS helper + GitHub App mint + secret/AWS materialize + ready ─
COPY bin/agent-harness.sh /usr/local/bin/agent-harness.sh
COPY bin/configure-git-auth.sh /usr/local/bin/configure-git-auth.sh
COPY bin/mint-github-app-token.sh /usr/local/bin/mint-github-app-token.sh
COPY bin/github-app-credential-helper.sh /usr/local/bin/github-app-credential-helper.sh
COPY bin/materialize-secrets.sh /usr/local/bin/materialize-secrets.sh
COPY bin/log-level-filter.sh /usr/local/bin/log-level-filter.sh
COPY bin/aws-credential-source.sh /usr/local/bin/aws-credential-source.sh
COPY bin/materialize-aws.sh /usr/local/bin/materialize-aws.sh
COPY bin/egress-proxy.sh /usr/local/bin/egress-proxy.sh
COPY bin/aws-sso-guard.sh /usr/local/bin/aws-sso
COPY bin/ready.sh /usr/local/bin/ready.sh
COPY bin/gh-wrapper.sh /usr/local/bin/gh
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /usr/local/bin/agent-harness.sh \
      /usr/local/bin/configure-git-auth.sh \
      /usr/local/bin/mint-github-app-token.sh \
      /usr/local/bin/github-app-credential-helper.sh \
      /usr/local/bin/materialize-secrets.sh \
      /usr/local/bin/gh \
      /usr/local/bin/log-level-filter.sh \
      /usr/local/bin/aws-credential-source.sh \
      /usr/local/bin/materialize-aws.sh \
      /usr/local/bin/egress-proxy.sh \
      /usr/local/bin/aws-sso \
      /usr/local/bin/ready.sh /entrypoint.sh && \
    chown agent:agent /entrypoint.sh

# asdf data dir on the workspaces volume path by default; plugins installable.
# MULTICA_MACHINE_NAME is the runtime-list display name — every harness row on
# this daemon shows it, e.g. "Cursor (fuel-general)" / "Claude (fuel-general)":
#   docker run -e MULTICA_MACHINE_NAME=fuel-general ...
# Unset = OS hostname, which in Kubernetes is the pod name.
ENV ASDF_DATA_DIR=/home/agent/.asdf \
    PATH="/home/agent/.local/bin:/home/agent/.asdf/shims:/usr/local/bin:${PATH}" \
    MULTICA_AGENT_RUNTIME_NAME=multica-runtime \
    MULTICA_MACHINE_NAME="" \
    MULTICA_WORKSPACES_ROOT=/home/agent/workspaces

USER agent
WORKDIR /home/agent

# asdf Go binary: put shims on PATH; plugins install into ASDF_DATA_DIR at runtime.
RUN printf '%s\n' \
      '' \
      '# asdf' \
      'export ASDF_DATA_DIR="${ASDF_DATA_DIR:-$HOME/.asdf}"' \
      'export PATH="$ASDF_DATA_DIR/shims:$PATH"' \
      >> /home/agent/.bashrc

ENTRYPOINT ["/usr/bin/tini", "--", "/entrypoint.sh"]
CMD ["bash"]
