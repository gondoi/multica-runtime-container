# Multica runtime home-base

Thin container image for a **[Multica](https://multica.ai) agent runtime home-base**.

It boots a Multica daemon with five agent CLI harnesses available — **Cursor**
(`cursor-agent`, the original v1 CLI), **Claude Code** (`claude`), **OpenAI
Codex** (`codex`), **Google Antigravity** (`agy`) and **Pi** (`pi`) — persists
workspaces on a volume, and relies on Multica
**lazy** `repo checkout` for source — no consumer monorepos are baked into the
image, and there is **no** boot-time inventory clone-all.

Published image: `ghcr.io/gondoi/multica-runtime` (public GHCR, anonymous pull).

**Usage docs:** [Running locally with Docker](docs/docker.md) (incl. a working Compose setup) · [Running in Kubernetes](docs/kubernetes.md)

**Maintenance:** [Pinned dependency updates](docs/dependency-updates.md) — how Renovate tracks each pinned `ARG`, the digest-pinned base image, GitHub Actions and the SHA-pinned `FuelLabs/github-actions` reusable workflow. It covers the three pins whose upstreams are not on GitHub releases (`CLAUDE_CODE_VERSION`, `CURSOR_AGENT_VERSION`, `AWS_CLI_VERSION`), the digest/branch-digest scheme, and the manual check for when a feed changes shape.

### Releases

Versions are cut by [Release Please](https://github.com/googleapis/release-please) from
[Conventional Commits](https://www.conventionalcommits.org/) on `main` — no manual tagging.

1. `.github/workflows/release-please.yml` keeps a **release PR** open on `main` with the next
   version, a `CHANGELOG.md` entry per commit, and a `version.txt` bump.
2. Merging that PR creates the GitHub release and the **`vX.Y.Z` tag**.
3. `.github/workflows/docker-publish.yml` publishes the images for that tag.

Config lives in-repo: `release-please-config.json` (release type `simple`, tag `v<version>`) and
`.release-please-manifest.json` (last released version). The manifest is bootstrapped at
**`0.0.0`** — nothing has been released yet — and `initial-version: 0.1.0` pins the first release to
**`v0.1.0`** (the `simple` type would otherwise default a never-released package to `1.0.0`), with the
changelog accumulated from the repo history. After that the manifest is the source of truth. While
below `1.0.0`: `fix` → patch, `feat` → minor, `BREAKING CHANGE` → minor (`bump-minor-pre-major`) —
no surprise `1.0.0` until you ask for it.

`.github/workflows/conventional-commits.yml` gates every PR on commit subjects
(`<type>(<scope>): <summary>`) via `test/ci/check-conventional-commits.sh`; a subject that
Release Please cannot parse would silently vanish from the changelog. Merge commits, `Revert "..."`,
and squash-merge of a conventional PR title are fine — keep commit subjects conventional, even
though the PR title carries the tracker key (e.g. `BOX-89: …`).

One-time repo setting: **Settings → Actions → General → Workflow permissions → “Allow GitHub
Actions to create and approve pull requests”** must be on, otherwise Release Please cannot open the
release PR. Optionally set a `RELEASE_PLEASE_TOKEN` secret (PAT or GitHub App token) if CI should
run on the release PR itself; without it, `release-please.yml` dispatches the image publish
directly, because tags created with `GITHUB_TOKEN` never trigger other workflows.

### CI publish

GitHub Actions (`.github/workflows/docker-publish.yml`) builds **linux/amd64 + linux/arm64** via `FuelLabs/github-actions` `docker-build-push` and pushes pin-friendly tags only (no `latest`):

| Trigger | When |
| --- | --- |
| Git tag `vX.Y.Z` | Release tagged by Release Please (or pushed by hand for the same shape) |
| `workflow_dispatch` | Manual re-publish — select an existing `vX.Y.Z` tag as the ref |

Anything that is not a semver tag fails the `prepare` job; there are no per-commit image tags.

| Tag shape | Example |
| --- | --- |
| Release version | `v0.1.0` |
| Release version (no `v`) | `0.1.0` |

Deployments (Compose, Kubernetes) should pin a release tag such as `v0.1.0`.

## What's in the image

| Component | Role |
| --- | --- |
| `multica` CLI + daemon | Runtime identity and task execution |
| `cursor-agent` | Agent CLI harness `cursor` (Cursor) |
| `claude` | Agent CLI harness `claude` (Claude Code; pinned native binary, no Node) |
| `codex` | Agent CLI harness `codex` (OpenAI Codex; pinned native Rust binary, no Node) |
| `agy` | Agent CLI harness `antigravity` (Google Antigravity; pinned native Go binary, no Node) |
| `pi` | Agent CLI harness `pi` (Pi coding agent; pinned native binary, no Node) |
| `asdf` | Versioned tool plugins (languages / CLIs) on the workspaces volume |
| `git`, `openssh-client`, `jq`, `curl`, `procps` | Checkout, scripting, readiness probes |
| `gh` (GitHub CLI) | Agent tooling (`gh pr create`, `gh api`, `gh run`); authenticates from the resolved tier — App tier re-mints per invocation |
| `aws` (AWS CLI v2) | Agent tooling to inspect/manage AWS resources; auth resolved by the SDK default chain (IRSA / instance profile / mounted config / aws-sso) — no keys baked in |
| `aws-sso` | Upstream synfinatic CLI at `/usr/local/bin/aws-sso` (guard → `/usr/local/libexec/aws-sso`); operator-exec login only |
| `tini` | PID 1 — reaps orphans, forwards signals |
| non-root `agent` user | Default runtime identity |
| `/usr/local/bin/ready.sh` | Shallow Ready probe (daemon up — not full inventory) |
| `/usr/local/bin/egress-proxy.sh` | Optional MITM-CA trust + fail-closed boot when `MULTICA_EGRESS_PROXY=iron-proxy` (off by default) |

**Not** in the image: language toolchains (install via asdf at runtime), AWS credentials of any kind, agent CLIs beyond Cursor + Claude Code + OpenAI Codex + Google Antigravity + Pi (Copilot, Kimi, …), or any private consumer AWS allowlist / inventory.

## Boot contract

Order:

1. Source config (`.env` / Secret env-file mounts)
1b. Resolve machine name (`MULTICA_MACHINE_NAME` → daemon `--device-name`, the runtime-list display name)
2. Materialize Secret-projected Multica home (`config.json` + `daemon.id`) into ephemeral `~/.multica`; load Cursor/git token (and optional GitHub App) files, plus the Claude Code / Codex / Antigravity / Pi harness credentials
3. Wire optional AWS ConfigMaps into PVC-backed `~/.aws` + `~/.config/aws-sso` (SSO cache on workspaces volume)
3b. Optional egress control (`MULTICA_EGRESS_PROXY=iron-proxy`): validate the proxy's MITM CA, build one trust bundle (system CAs + proxy CA) and export it through the per-toolchain CA env vars — **fails closed** when the CA is missing/unusable. Default off. See [Egress control](#egress-control-optional)
4. Hard gates — required binaries (`multica`, `gh`, `git`, `jq`, `curl`, `asdf`, `aws`, `aws-sso`), Multica auth, forge token **or** GitHub App / GHES credentials, and every harness named by `MULTICA_AGENT_CLI` (`cursor` → `cursor-agent` + `CURSOR_API_KEY`; `claude` → `claude` + an Anthropic credential; `codex` → `codex` + `OPENAI_API_KEY` or a pre-provisioned `$CODEX_HOME/auth.json`; `antigravity` → `agy` + `GEMINI_API_KEY` or an account OAuth token file; `pi` → `pi` + a Pi provider API key, DeepSeek primary). Codex's key is projected into `~/.codex/auth.json`, Antigravity's `modelProvider` into `~/.gemini/antigravity-cli/settings.json` and its mounted OAuth token file into the same directory at 0600. Harnesses it did **not** name are then masked out of the daemon/task `PATH`
5. Configure git HTTPS credential helper; validate `MULTICA_LOG_LEVEL`; report AWS credential source
6. `multica login` (token refresh) → **re-pin workspace** → daemon start --foreground

**Ready** = daemon is up after gates. **Crash** = missing Multica/git secret, missing selected-harness binary or credential, unknown `MULTICA_AGENT_CLI`, missing required binary (non-zero exit → CrashLoop), or `MULTICA_EGRESS_PROXY` enabled without a usable proxy CA. Missing AWS ConfigMaps → continue degraded (daemon still Ready).

**Workspace pin** (after login): `MULTICA_WORKSPACE` (preferred; slug, display name, or UUID) → `MULTICA_WORKSPACE_ID` (same resolution) → projected Secret `config.json` `.workspace_id` → leave login default.

There is **no** ConfigMap inventory sync at boot. Repo trees land on the workspaces volume when Multica runs `repo checkout` for a task. The **first task may cold-clone**; that is expected and is not a Ready gate.

Scratch shell (bypasses gates): `docker run --rm -it --entrypoint /bin/bash ghcr.io/gondoi/multica-runtime:v0.1.0`

## Secrets (compose + Kubernetes parity)

Multica home is **Secret-projected** — there is **no** Multica-home PVC. Only the workspaces volume is durable.

| Secret keys | Mount path | Purpose |
| --- | --- | --- |
| `config.json`, `daemon.id` | `/run/secrets/multica-home/` | Multica identity (copied to ephemeral `~/.multica`) |
| `CURSOR_API_KEY` | `/run/secrets/cursor/CURSOR_API_KEY` | Cursor harness (`cursor`) |
| `ANTHROPIC_API_KEY` / `CLAUDE_CODE_OAUTH_TOKEN` / `ANTHROPIC_AUTH_TOKEN` | `/run/secrets/claude/` | Claude Code harness (`claude`) — one of the three |
| `OPENAI_API_KEY` **or** `auth.json` | `/run/secrets/codex/` | OpenAI Codex harness (`codex`) — the key is projected into `~/.codex/auth.json` at boot; a mounted `auth.json` (`codex login`) is used as-is |
| `GEMINI_API_KEY` | `/run/secrets/antigravity/GEMINI_API_KEY` | Google Antigravity harness (`antigravity`) — Gemini API-key tier; the boot adds `modelProvider: gemini` to `~/.gemini/antigravity-cli/settings.json` |
| `antigravity-oauth-token` | `/run/secrets/antigravity/antigravity-oauth-token` | Google Antigravity harness (`antigravity`) — **experimental** subscription tier: a pre-captured account sign-in, copied to `~/.gemini/antigravity-cli/antigravity-oauth-token` (0600); `modelProvider` is then left alone |
| `DEEPSEEK_API_KEY` / `OPENROUTER_API_KEY` (or another Pi provider key) | `/run/secrets/pi/<VAR>` | Pi harness (`pi`) — provider API key read from the environment; DeepSeek is primary, OpenRouter second |
| `GITHUB_TOKEN` (etc.) | `/run/secrets/git/GITHUB_TOKEN` | git HTTPS via static PAT (personal / orgs that allow PATs) |
| `GITHUB_APP_ID`, `GITHUB_APP_INSTALLATION_ID`, `GITHUB_APP_PRIVATE_KEY` | `/run/secrets/git/` | git HTTPS via short-lived App installation tokens (org-safe; preferred when PATs are banned) |
| `GITHUB_USER`, `GITHUB_PASSWORD` | `/run/secrets/git/` | git HTTPS via username + password — **GitHub Enterprise Server only**, lowest priority |
| `GITHUB_HOST` | `/run/secrets/git/GITHUB_HOST` | GitHub host for all three GitHub tiers (default `github.com`) |
| `AWS_SSO_FILE_PASSWORD` | `/run/secrets/aws-sso/AWS_SSO_FILE_PASSWORD` | aws-sso file-SecureStore passphrase — lets a non-TTY agent task's `credential_process` unlock the store (optional; see [AWS profiles](#aws-profiles-configmaps--pvc-cache)) |

Provide **either** a static forge token, **or** the GitHub App trio, **or** a GHES username/password pair — the GitHub tier is picked by precedence (next section). Env vars override files when set. Layout details: [`examples/secrets/`](examples/secrets/). Kubernetes examples: [`examples/k8s/`](examples/k8s/) — usage walkthrough: [`docs/kubernetes.md`](docs/kubernetes.md).

### Agent CLI harnesses (`MULTICA_AGENT_CLI`)

⚠️ **Higher-risk surface, flagged like the GitHub/AWS tiers**: the credential
below is inherited by the daemon and therefore by **every agent task** it runs
in this container. Scope it to the workspace it serves, prefer the OAuth-token
tier over a long-lived org API key where possible, and rotate it like any other
agent credential.

The Multica CLI owns harness behaviour — `multica daemon start` spawns the
selected CLI per run, speaks that CLI's own stream protocol and parses the
results. **This repo implements none of that**; it only guarantees the selected
CLI is installed and authenticated here.

`MULTICA_AGENT_CLI` (comma and/or space separated, default `cursor`) names the
harnesses this container provisions and **hard-gates**:

| Value | Binaries gated | Credential required |
| --- | --- | --- |
| `cursor` (default) | `cursor-agent` | `CURSOR_API_KEY` |
| `claude` | `claude` | `ANTHROPIC_API_KEY` **or** `CLAUDE_CODE_OAUTH_TOKEN` **or** `ANTHROPIC_AUTH_TOKEN` |
| `codex` | `codex` | `OPENAI_API_KEY` **or** a pre-provisioned `$CODEX_HOME/auth.json` |
| `antigravity` | `agy` | `GEMINI_API_KEY` **or** an account OAuth token file (`antigravity-oauth-token`, experimental) |
| `pi` | `pi` | `DEEPSEEK_API_KEY`, `OPENROUTER_API_KEY` **or** another supported Pi provider API key (env or `/run/secrets/pi/<VAR>`) |
| `cursor,claude,codex,antigravity,pi` | all | all (each harness needs its own) |

- A selected harness with a missing binary or credential is a **hard boot
  failure** (CrashLoop with an actionable message), never a silent fallback.
- Harnesses **not** selected are ignored — a Claude-only deployment does not
  need `CURSOR_API_KEY`, and vice versa.
- Their **binaries are masked** from the PATH the daemon — and therefore every
  task it spawns — inherits. All five CLIs ship in the image, so without this a
  Cursor-only deployment still has `claude`, `codex`, `agy` and `pi` on `PATH`
  and reports harnesses it never configured. Masking is a boot-time `PATH` rewrite,
  not an uninstall: the binary stays in the image, nothing is deleted, and
  changing `MULTICA_AGENT_CLI` needs only a restart. It can never hide a
  *selected* harness (the hard gate above still runs first and still decides
  Crashing).
- `docker exec` / `kubectl exec` shells start from the **image** environment,
  not the boot environment, so they still see the unmasked `PATH`. The mask
  applies to the daemon and its tasks — check it there:

  ```bash
  docker exec <container> bash -c 'p=$(pgrep -f "multica daemon" | head -1); d=$(tr "\0" "\n" </proc/$p/environ | sed -n "s/^PATH=//p"); PATH=$d command -v claude || echo "claude masked"'
  ```
- The default stays `cursor`, so existing deployments keep their exact boot
  contract.
- The harness used for a particular run is chosen on the **Multica agent
  definition** (server side); `MULTICA_AGENT_CLI` is this container's
  provision/gate selector, not a per-run switch.
- `MULTICA_CLAUDE_PATH` / `MULTICA_CURSOR_PATH` / `MULTICA_CODEX_PATH` /
  `MULTICA_ANTIGRAVITY_PATH` / `MULTICA_PI_PATH` are
  honoured as binary overrides (the daemon reads the same variables); when
  unset, the entrypoint pins them to the resolved absolute path of the binary
  it gated.

### Claude Code credential tiers

| Tier | Variable | Notes |
| --- | --- | --- |
| 1 · OAuth token | `CLAUDE_CODE_OAUTH_TOKEN` | Token from `claude setup-token`; authenticates as a Claude subscription. Preferred: revocable and not a raw org key. |
| 2 · Gateway bearer | `ANTHROPIC_AUTH_TOKEN` | Pair with `ANTHROPIC_BASE_URL` (plain non-secret env) when routing through a gateway/proxy. |
| 3 · API key | `ANTHROPIC_API_KEY` | Long-lived secret (`sk-ant-…`) billed to the org — highest blast radius if leaked. |

The CLI itself decides which of the present credentials to use; the entrypoint
only checks that at least one exists and never logs any of them.
`DISABLE_AUTOUPDATER=1` is exported by default so the pinned Claude Code build
cannot self-update inside the container (override deliberately if you want
in-place upgrades).

### OpenAI Codex credential and sandbox

Codex is **not** authenticated by `OPENAI_API_KEY` in the environment. Verified
against the pinned `codex-cli 0.167.0`: with only `OPENAI_API_KEY` set the CLI
sends no `Authorization` header and the API answers `401 Missing bearer or basic
authentication`. Codex reads its credential from `$CODEX_HOME/auth.json`, so the
entrypoint converts the key into that file before the daemon starts:

| Input | What happens |
| --- | --- |
| `OPENAI_API_KEY` (env or `/run/secrets/codex/OPENAI_API_KEY`) | `codex login --with-api-key` writes `~/.codex/auth.json` (`auth_mode: apikey`, mode 0600). Uses the CLI's own writer so the format stays correct across versions. |
| `auth.json` mount (`CODEX_AUTH_JSON_FILE`, default `/run/secrets/codex/auth.json`) | projected byte-for-byte into `~/.codex/auth.json` — use this for a `codex login` ChatGPT-OAuth login. |

An existing `auth.json` whose `auth_mode` is **not** `apikey` is never
overwritten by an env key, and the boot log says so. The daemon mirrors
`~/.codex` into each task's own `CODEX_HOME`; `CODEX_HOME` itself is **not**
exported by this image.

**Sandbox requirement (Linux).** Codex runs commands through `bubblewrap`
(installed in the image, plus the `codex-linux-sandbox` helper alias the CLI
re-execs itself as). bubblewrap needs unprivileged user + mount namespaces; the
Docker default seccomp/AppArmor profiles block that on Ubuntu hosts, and a codex
**task** then fails with `bwrap: No permissions to create new namespace` or
`bwrap: Failed to make / slave`. Boot and the gate are unaffected.

| Runtime | What to add |
| --- | --- |
| Docker / Compose | `--security-opt seccomp=unconfined --security-opt apparmor=unconfined` was the minimum on this repo's dev host (Ubuntu 26.04, Docker 29.7.2). A GitHub-hosted runner refuses **even with `--privileged`** (`bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted`), so this is host/kernel-dependent — there is no single flag set that is guaranteed. Shipped commented in `docker-compose.yml`. |
| Kubernetes | `securityContext.seccompProfile.type: Unconfined` + `appArmorProfile.type: Unconfined`, and if loopback setup still fails, network-namespace capability (`NET_ADMIN`). **Not verified** on a cluster here; check with `kubectl exec deploy/multica-runtime -- codex sandbox -- /bin/echo ok` first. |

Verify in any runtime: `codex sandbox -- /bin/echo ok` (needs no credential).
Both knobs weaken isolation for every harness in the container, which is why
they are opt-in rather than image defaults.

### Google Antigravity credential tiers

| Tier | Credential | Status | Notes |
| --- | --- | --- | --- |
| 1 · Gemini API key | `GEMINI_API_KEY` (env or `/run/secrets/antigravity/GEMINI_API_KEY`) | **Supported** | Needs `"modelProvider": "gemini"` in `~/.gemini/antigravity-cli/settings.json` too — neither alone works. Billed per token by the Gemini API; **not** a Gemini/Google AI subscription. |
| 2 · Account sign-in (subscription) | OAuth token file from an interactive `agy` sign-in (mount at `/run/secrets/antigravity/antigravity-oauth-token`, or point `ANTIGRAVITY_OAUTH_TOKEN_FILE` elsewhere) | **Experimental** | The tier that spends a Gemini/Google AI subscription instead of API credits. The boot copies the file to `~/.gemini/antigravity-cli/antigravity-oauth-token` (mode 0600, agent-owned, in `$HOME` — never on the shared workspaces volume) and does **not** write `modelProvider`. Upstream `agy` token storage in a keyring-less Linux container is fragile: [issue #479](https://github.com/google-antigravity/antigravity-cli/issues/479) (a fresh process rejects a token a previous process wrote) and [#2098](https://github.com/google-antigravity/antigravity-cli/issues/2098) (a concurrent refresh overwrites the file with `{"token":null}`), both open at `agy` 1.5.25. |
| 3 · ADC | `AGY_ADC_AUTH=true` + Google Cloud Application Default Credentials | Documented only | Gemini Enterprise / pay-as-you-go; not wired in this image. |

The **API-key tier is the supported path**; the subscription tier is experimental
until a real run is recorded (see
[Running with a subscription](#running-with-the-subscription-tier-experimental)).
`GEMINI_API_KEY` on its own has no effect on the CLI, so the boot also writes
`"modelProvider": "gemini"` into `~/.gemini/antigravity-cli/settings.json`
(mode 0600). It only does so when the key is present, it preserves any other
keys already in that file, an operator-provided `modelProvider` is never
overwritten, and it is skipped entirely when a sign-in token file is mounted —
so an ambient API key can never silently override the subscription credential.

#### Running with the subscription tier (experimental)

1. On a machine **with a browser**, sign in to `agy` interactively.
2. Copy `~/.gemini/antigravity-cli/antigravity-oauth-token` to
   `secrets/antigravity/antigravity-oauth-token` (compose) or into the
   `multica-runtime-antigravity` Secret under the key `antigravity-oauth-token`
   (k8s). Never commit a real token; `examples/secrets/antigravity/` and the
   k8s Secret example carry placeholders only.
3. Start with `MULTICA_AGENT_CLI=antigravity`. The gate passes on the token file
   alone; the boot logs `antigravity: account OAuth token file projected → …`
   and never prints the token value.
4. If it fails, fall back to the API-key tier above. Report the outcome — the
   tier degrades to documentation plus a named upstream wait, not a silent
   broken feature.

### Pi credential tiers

Pi reads its provider credentials straight from the process environment — no
projection file is needed. **DeepSeek is the primary target**, OpenRouter is the
second, and any other provider Pi supports with a single API-key env variable
works the same way:

| Tier | Variable | Notes |
| --- | --- | --- |
| 1 · DeepSeek (primary) | `DEEPSEEK_API_KEY` (env or `/run/secrets/pi/DEEPSEEK_API_KEY`) | With only this key set, Pi's automatic model selection picks a DeepSeek model (`deepseek/deepseek-v4-pro` at Pi 1.10.0). |
| 2 · OpenRouter | `OPENROUTER_API_KEY` (env or `/run/secrets/pi/OPENROUTER_API_KEY`) | Pi lists the chat models the key may use. |
| 3 · Other Pi providers | `ANTHROPIC_API_KEY`, `ANTHROPIC_OAUTH_TOKEN`, `ANTHROPIC_AUTH_TOKEN`, `OPENAI_API_KEY`, `GEMINI_API_KEY`, `XAI_API_KEY`, `GROQ_API_KEY`, `MISTRAL_API_KEY`, `CEREBRAS_API_KEY`, `FIREWORKS_API_KEY`, `TOGETHER_API_KEY`, `BASETEN_API_KEY`, `HF_TOKEN`, `KIMI_API_KEY`, `MINIMAX_API_KEY`, `MOONSHOT_API_KEY`, `ZAI_API_KEY`, `AI_GATEWAY_API_KEY`, `NVIDIA_API_KEY`, `COPILOT_GITHUB_TOKEN`, `OPENCODE_API_KEY`, `GOOGLE_CLOUD_API_KEY` | Any one satisfies the `pi` gate. Shared keys (`ANTHROPIC_*`, `OPENAI_API_KEY`, `GEMINI_API_KEY`) can be mounted under `/run/secrets/pi/<VAR>` or their existing harness directory. |

- At least one supported provider key must be present or the boot gate fails
  closed (`pi harness auth required`).
- `MULTICA_PI_MODEL` optionally pins the daemon-wide default model using Pi's
  own selector (e.g. `deepseek/deepseek-v4-pro` or
  `deepseek/deepseek-flash`). When unset, Pi's Automatic selection picks a
  model from the configured provider key.
- The entrypoint pins `MULTICA_PI_PATH` to the resolved `pi` and exports
  `PI_SKIP_VERSION_CHECK=1` (the image pins one Pi version). `/home/agent/.pi/agent`
  is pre-created, owned by the runtime user.
- Same risk note as every harness credential: the key is inherited by every
  agent task the daemon runs. Scope it to the workspace it serves and rotate it.

### GitHub auth precedence (App > PAT > password)

Tiers are ordered **most → least secure for managed credentials**. `bin/configure-git-auth.sh` resolves exactly one GitHub tier — the first **complete** one wins:

| Tier | Credentials | Result | gh CLI |
| --- | --- | --- | --- |
| 1 · App (best) | `GITHUB_APP_ID` + `GITHUB_APP_INSTALLATION_ID` + PEM | live credential helper; remints installation tokens before the ~1h expiry | `gh` wrapper re-mints per invocation — never goes stale |
| 2 · PAT | `GITHUB_TOKEN` | static `~/.git-credentials` entry, username `GITHUB_USER` (default `x-access-token`) | `GH_TOKEN` in the daemon env |
| 3 · Password (fallback) | `GITHUB_USER` + `GITHUB_PASSWORD` | static `~/.git-credentials` entry, percent-encoded (git decodes on read) | unauthenticated — gh has no password auth; git still works |

- An **incomplete** higher tier falls through: App ID + installation ID without a PEM → PAT → password.
- **Force a tier** with `GITHUB_AUTH_TIER=app|token|password` when more than one is configured (e.g. App present but you want to test a PAT). A forced tier that is incomplete is a hard boot error — never a silent fallback.
- **github.com removed password (basic) auth for git-over-HTTPS in Aug 2021.** A password-only config pointed at `github.com` therefore **hard-fails at boot** with an actionable message instead of writing credentials that clone would reject. Set `GITHUB_HOST` to a GitHub Enterprise Server host (e.g. `ghe.example.com`) to use tier 3; the App tier then derives its API base as `https://<host>/api/v3`, and `GITHUB_API_URL` still overrides.
- `GITHUB_HOST` selects the host for all three GitHub tiers (not GitHub Enterprise-aware for other forges — GitLab/Gitea settings are independent).
- Boot logs the chosen tier (`git HTTPS: GitHub auth tier=…`) and never echoes `GITHUB_PASSWORD`, the PAT, or the App PEM.

### Git SSH remotes (`MULTICA_FORCE_HTTPS_GIT`)

This image ships **no SSH key** — git auth is HTTPS-only (see [`gh` CLI auth](#gh-cli-auth)). At boot `bin/configure-git-auth.sh` therefore rewrites SSH remotes to HTTPS for every forge host it configured credentials for:

```
git@<host>:      → https://<host>/
ssh://git@<host>/ → https://<host>/
```

`MULTICA_FORCE_HTTPS_GIT` (default `true`) gates that `insteadOf` rewrite. Set it to `false` when the runtime **does** have working SSH (e.g. a mounted key) and a task repo must clone over SSH: no `insteadOf` entries are written and remotes are left as-is. Accepted values: `true`/`1`/`yes`/`on` and `false`/`0`/`no`/`off` (case-insensitive); anything else is a hard boot error, not a silent default. HTTPS credentials are still configured either way.

`core.sshCommand` is set to `ssh -o ConnectTimeout=10 -o BatchMode=yes` **unconditionally** — it is a fail-fast safety net, not the forced rewrite. With the rewrite off, an SSH remote is expected, but a connection that can never complete must fail in 10s instead of hanging the task forever.

### `gh` CLI auth

`gh` is installed (`/usr/local/bin/gh-real`) behind a thin wrapper (`/usr/local/bin/gh`, [`bin/gh-wrapper.sh`](bin/gh-wrapper.sh)). `configure-git-auth.sh` writes `~/.multica/git-auth.env` (0600) with `GH_TOKEN`/`GITHUB_TOKEN`/`GH_HOST` for the resolved tier and the entrypoint exports it, so the daemon and the tasks it spawns inherit gh auth without the token ever being logged. There is no interactive `gh auth login`: the container is headless and `~` is ephemeral, so state is re-derived from the tier at every boot instead of persisted.

- App tier: the wrapper **re-mints the installation token on each `gh` call**, so a long-running container never hits the ~1h expiry (`gh --version`/`help` skip the mint). If a mint fails the command runs with the boot token rather than erroring.
- PAT tier: `GH_TOKEN` is static, like the git credential.
- Password tier: gh stays unauthenticated (gh has no password auth); use tier 1 or 2 when agents need `gh pr create`/`gh api`.
- SSH/deploy keys are deliberately **not** a tier — git auth here is HTTPS-only.

### AWS profiles (ConfigMaps + PVC cache)

| ConfigMap / file | Mount path | Purpose |
| --- | --- | --- |
| `multica-runtime-aws` → `config` | `/run/config/aws/config` | Literal `~/.aws/config` (`credential_process` → `/usr/local/bin/aws-sso`) |
| `multica-runtime-aws-sso` → `config.yaml` | `/run/config/aws-sso/config.yaml` | aws-sso StartUrl / UrlAction=print / `AuthWorkflow: device_code` / profile format |

Entrypoint links those files into **workspaces PVC** provider homes (`.provider-homes/aws` and `.provider-homes/aws-sso`) so the SSO token cache survives recreate. Published examples ship **generic stubs** only — curated account allowlists stay in a private overlay.

- **`AWS_PROFILE` unset** — callers pass `--profile` / `AWS_PROFILE` per command.
- **Login workflow pinned to `device_code`.** aws-sso >= 2.2.0 defaults to `pkce`, which waits for the browser to redirect to a loopback listener (`127.0.0.1:<port>`) inside the pod's network namespace. The operator's browser runs outside the cluster, so that redirect never arrives, login hangs, and no session is cached. The example `config.yaml` therefore pins `AuthWorkflow: device_code` (prints a URL + user code, operator approves in their own browser — no inbound reachability). Valid upstream values are `device_code` and `pkce`; there is no `authorization_code` value. Re-check this pin on every `AWS_SSO_VERSION` bump: [`test/unit/aws-sso-config.sh`](test/unit/aws-sso-config.sh) and the boot seam guard it. The pin is **consumer config, not image code**: releasing an image does not add it to a cluster ConfigMap, `subPath` ConfigMap mounts need a pod restart, and boot reports the value it actually linked (`aws-sso config: AuthWorkflow=device_code` / `WARN: … no 'AuthWorkflow: device_code'`). Precedence and the two silent ways it is lost (`~/.aws-sso` legacy dir, `AuthWorkflow` nested under `SSOConfig`) are in [`examples/aws/README.md`](examples/aws/README.md).
- **SecureStore passphrase (`AWS_SSO_FILE_PASSWORD`) — required for agent tasks.** aws-sso's `file` SecureStore (the only backend available without a keyring daemon in the container) prompts for its passphrase on every process that opens it. An operator in `kubectl exec -it` / `docker compose exec` can type it; a non-TTY agent task running the profile's `credential_process` (`aws-sso process`) cannot, and fails with `Enter passphrase to unlock "…/secure"` then ``FATAL Must run `aws-sso login` before running `aws-sso process` ``. aws-sso reads the passphrase from **`AWS_SSO_FILE_PASSWORD`** — its own variable, no `_FILE` suffix, because the value *is* the passphrase. Recommended wiring is a Secret via `secretKeyRef`:

| Variable | Value | What it is |
| --- | --- | --- |
| `AWS_SSO_FILE_PASSWORD` | the passphrase | aws-sso's own; reaches the daemon, every task, **and** an interactive `kubectl exec` operator login |
| `MULTICA_AWS_SSO_PASSPHRASE_FILE` | a **path** to a file holding it (default `/run/secrets/aws-sso/AWS_SSO_FILE_PASSWORD`) | image-side, file wiring only |

Rule: in this repo a `*_FILE` variable is always a path, never a secret value. `AWS_SSO_FILE_PASSWORD_FILE` is the old, deprecated name for the path variable — still honoured, boot logs a warning. With the file wiring the passphrase reaches the daemon and its tasks only, so an interactive `kubectl exec` operator login prompts and must be given the same value; with the env wiring it never prompts. Exact wording and both YAML snippets: [`examples/aws/README.md`](examples/aws/README.md).

The passphrase must match the one the operator login used. With the env wiring that
is automatic (fresh store created from it, no prompt); with the file wiring the login
prompts and must be given the file's exact value. An existing store created with a
different passphrase must be recreated (`rm -rf <workspaces>/.provider-homes/aws-sso/secure/`
then re-login) or the Secret set to that value. Unset stays fail-closed and is only
reported in the boot `aws auth:` line (which also names the source: `env` or
`file:<path>`) — it is not a boot gate. Higher-risk, same trust boundary as the harness
keys: every task can read it (env or mounted file alike); it protects the PVC cache at
rest and is not itself an AWS credential. Never place it in an image, this repo, or a
ConfigMap.
- **Login is operator-exec only.** Agents must not drive SSO:

```bash
# Compose
docker compose exec -e AWS_SSO_OPERATOR_LOGIN=1 runtime \
  aws-sso login --url-action=print

# Kubernetes
kubectl exec -it deploy/multica-runtime -n <ns> -- \
  env AWS_SSO_OPERATOR_LOGIN=1 aws-sso login --url-action=print
```

Without `AWS_SSO_OPERATOR_LOGIN=1`, `aws-sso login` exits non-zero (guard wrapper). Dead cache → AWS calls fail closed until an operator re-logins. Details: [`examples/aws/`](examples/aws/).

### GitHub App git auth (no PAT)

For orgs that disallow PATs, create a GitHub App with **minimum** permissions:

| Permission | Access | Why |
| --- | --- | --- |
| Metadata | Read | Required baseline |
| Contents | Read and write | Clone + push agent feature branches |
| Pull requests | Read and write | Open PRs |

**Do not** grant administration or “bypass branch protection / rules”. Protected `main` stays PR-only; the App cannot push straight to protected branches.

Install the App on the target account/org (select only the repos agents need). Project App ID, installation ID, and the downloaded PEM under `/run/secrets/git/`. Boot mints an installation token and configures a git credential helper that remints when the ~1h token expires.

## AWS CLI

`aws` (v2, pinned in the `Dockerfile`) is installed for agents to inspect and
manage AWS resources (`aws sts get-caller-identity`, `aws s3 ls`, `aws ec2
describe-instances`, …). **No AWS credentials are baked into the image or
written by any script here** — this container does zero credential plumbing
for AWS; it only installs the binary and documents how the AWS SDK's own
default credential chain finds credentials wherever you run it.

### AWS auth tiers

Highest trust first — pick the topmost tier your platform supports:

⚠️ **Flagging this as higher-risk, same as the GitHub auth tiers**: whichever
tier you pick grants the container (and therefore every agent task running in
it) whatever AWS permissions that identity has. Scope the IAM role/policy to
the minimum the agents actually need, and prefer the tiers that avoid
long-lived static keys.

| Tier | Mechanism | Where it's wired | Static keys in the container? |
| --- | --- | --- | --- |
| 1 · IRSA (EKS, best) | Pod's ServiceAccount is annotated with an IAM role ARN; EKS injects `AWS_ROLE_ARN` + `AWS_WEB_IDENTITY_TOKEN_FILE` and projects the token — the AWS SDK default chain picks it up with zero container-side config | `examples/k8s/serviceaccount.yaml` (annotation) + `serviceAccountName` in `deployment.yaml` — see [`docs/kubernetes.md`](docs/kubernetes.md) | No |
| 2 · Instance profile / ECS task role | EC2 instance profile or ECS task role; the SDK default chain calls the metadata service automatically | Node/task IAM role — nothing in this repo to configure | No |
| 3 · Mounted `~/.aws` config (fallback, lowest priority) | Secret-projected (or compose bind-mounted) `config`/`credentials` files, pointed to via `AWS_CONFIG_FILE`/`AWS_SHARED_CREDENTIALS_FILE` | `docker-compose.yml`, `examples/k8s/secret.example.yaml` (commented) | Only if you put static `aws_access_key_id`/`aws_secret_access_key` in the mounted file — avoid this when tiers 1 or 2 are available |

This image never writes `~/.aws` itself — there is no `materialize-secrets.sh`
step for AWS, deliberately, so a mounted `config`/`credentials` file is read
straight from the Secret/bind-mount path via the two env vars above and
nothing is copied or logged. Tier selection is **by what you wire outside the
container** (ServiceAccount annotation, instance role, or a mounted file) —
there is no `AWS_AUTH_TIER` switch to force one, because the SDK's own chain
already tries them in a fixed, well-documented order.

Footprint: the official v2 installer adds ~236 MB (`/usr/local/aws-cli`) to the
image (~1.05 GB built here without Claude Code, ~1.4 GB with it). There is no
opt-out build arg for AWS — a slim variant would need a second Dockerfile
stage/target rather than a flag. (Claude Code, Codex and Antigravity *do* have
one: `INSTALL_CLAUDE_CLI=false`, `INSTALL_CODEX_CLI=false`,
`INSTALL_ANTIGRAVITY_CLI=false`.)

Boot logs which source the chain resolves (`aws auth: …` from
`bin/aws-credential-source.sh`) — informational only, never a gate, never a
credential value. Docker/compose specifics: [`docs/docker.md`](docs/docker.md);
Kubernetes/IRSA walkthrough: [`docs/kubernetes.md`](docs/kubernetes.md).

## Build locally

```bash
# All harnesses (default): Cursor + Claude Code + OpenAI Codex + Google Antigravity + Pi
docker build -t multica-runtime:local .

# Cursor-only image (~330 MB smaller; Codex adds ~310 MB, Antigravity ~320 MB
# and Pi ~126 MB on disk — Pi is ~57 MB compressed — on top of that) — the
# claude/codex/antigravity/pi gates then reject those harnesses with an
# actionable message:
docker build --build-arg INSTALL_CLAUDE_CLI=false --build-arg INSTALL_CODEX_CLI=false \
  --build-arg INSTALL_ANTIGRAVITY_CLI=false --build-arg INSTALL_PI_CLI=false \
  -t multica-runtime:local-cursor .
```

Claude Code, OpenAI Codex, Google Antigravity and Pi each ship as **pinned
native binaries** (Claude from `downloads.claude.ai` with its manifest SHA-256;
Codex from the `openai/codex` GitHub release and Antigravity from the
`google-antigravity/antigravity-cli` GitHub release, each with a pinned
per-target SHA-256; Pi from the `earendil-works/pi` GitHub release with its
published `SHA256SUMS`) — no Node.js in the image. Codex's footprint is ~310 MB,
Antigravity's ~320 MB and Pi's ~126 MB on disk, so `INSTALL_CODEX_CLI=false`,
`INSTALL_ANTIGRAVITY_CLI=false` and `INSTALL_PI_CLI=false` exist for deployments
that never run those harnesses.

### Checksum verification and version bumps

Every pinned third-party tarball/binary is verified before it is extracted, and
the build **fails closed** on a missing or mismatched hash — an unverified
artifact never reaches the image.

| Pin | Verified against |
| --- | --- |
| `MULTICA_VERSION` | `checksums.txt` published with the same GitHub release, fetched during the build (no paired `ARG`) |
| `CURSOR_AGENT_VERSION` | `CURSOR_AGENT_PACKAGE_SHA256_LINUX_X64` / `_ARM64` in the `Dockerfile` — Cursor publishes no checksum file |
| `CLAUDE_CODE_VERSION` | `manifest.json` checksum for the platform, from `downloads.claude.ai` |
| `CODEX_VERSION` | `CODEX_PACKAGE_SHA256_LINUX_X64` / `_ARM64`, from the `openai/codex` release assets |
| `ANTIGRAVITY_VERSION` | `ANTIGRAVITY_PACKAGE_SHA256_LINUX_X64` / `_ARM64` — `google-antigravity/antigravity-cli` publishes no checksum file |
| `PI_VERSION` | `SHA256SUMS` published with the same `earendil-works/pi` GitHub release, fetched during the build (no paired `ARG`) |

This is an integrity + pin check, not a signature check: hash and artifact come
from the same upstream origin. It catches corruption, truncation, a swapped
artifact, or a half-finished version bump — not a compromised upstream.

Bumping a pinned version:

- **`MULTICA_VERSION`** — bump the `ARG` only. The expected hash is read from
  that release's `checksums.txt`, so a Renovate bump PR stays self-consistent;
  the build fails if the release ships no checksums entry for the tarball (or
  the artifact does not match it).
- **`CURSOR_AGENT_VERSION`** — bump the `ARG` **and** recompute both pinned
  hashes, or the build fails with `no pinned SHA-256` / `SHA-256 mismatch`:

  ```bash
  for a in x64 arm64; do
    curl -fsSL -o "/tmp/agent-cli-$a.tar.gz" \
      "https://downloads.cursor.com/lab/<version>/linux/$a/agent-cli-package.tar.gz"
    sha256sum "/tmp/agent-cli-$a.tar.gz"
  done
  ```

- **`PI_VERSION`** — bump the `ARG` only. The expected hash is read from that
  release's `SHA256SUMS` (like `MULTICA_VERSION`), so a version bump stays
  self-consistent and the build fails if the asset or checksum entry is missing.
- **`CLAUDE_CODE_VERSION` / `CODEX_VERSION` / `ANTIGRAVITY_VERSION`** — same rule:
  the paired hash `ARG` moves with the version.

A version bump that does not carry its paired hash therefore **fails the
build**, which is the intent: `boot-seam.yml` rejects the PR before review
instead of building against an unverified artifact. Recomputing the cursor-agent and
Antigravity hashes is a manual step today (Cursor publishes no version or checksum
feed; Antigravity publishes release tags but no checksum file);
automating that re-pin on a bump PR is a companion follow-up, not part of this
build-step change.

Smoke that baseline binaries exist:

```bash
docker run --rm --entrypoint /bin/bash multica-runtime:local -lc \
  'command -v multica cursor-agent claude codex agy pi gh aws aws-sso asdf git ssh jq curl tini ready.sh materialize-secrets.sh materialize-aws.sh agent-harness.sh && claude --version && cursor-agent --version && codex --version && agy --version && pi --version && gh --version && aws --version && aws-sso version'
```

### Compose (laptop parity)

Full walkthrough: [`docs/docker.md`](docs/docker.md).

```bash
mkdir -p secrets/multica-home secrets/cursor secrets/claude secrets/codex secrets/antigravity secrets/pi secrets/git
cp examples/secrets/multica-home/config.json.example secrets/multica-home/config.json
cp examples/secrets/multica-home/daemon.id.example   secrets/multica-home/daemon.id
# edit secrets/… then:
printf '%s' "$CURSOR_API_KEY" > secrets/cursor/CURSOR_API_KEY
# optional — Claude Code harness, then set MULTICA_AGENT_CLI=claude (or cursor,claude):
printf '%s' "$ANTHROPIC_API_KEY" > secrets/claude/ANTHROPIC_API_KEY
# optional — OpenAI Codex harness, then set MULTICA_AGENT_CLI=codex (or a combination):
printf '%s' "$OPENAI_API_KEY" > secrets/codex/OPENAI_API_KEY
# optional — Google Antigravity harness, then set MULTICA_AGENT_CLI=antigravity:
printf '%s' "$GEMINI_API_KEY" > secrets/antigravity/GEMINI_API_KEY
# optional EXPERIMENTAL subscription tier instead of that key — an `agy` account
# sign-in captured on a machine with a browser:
# cp ~/.gemini/antigravity-cli/antigravity-oauth-token secrets/antigravity/antigravity-oauth-token
# optional — Pi harness, then set MULTICA_AGENT_CLI=pi (or a combination):
printf '%s' "$DEEPSEEK_API_KEY" > secrets/pi/DEEPSEEK_API_KEY
# or OpenRouter (or another Pi provider variable) instead:
# printf '%s' "$OPENROUTER_API_KEY" > secrets/pi/OPENROUTER_API_KEY
printf '%s' "$GITHUB_TOKEN"   > secrets/git/GITHUB_TOKEN
docker compose up -d --build
docker compose ps      # healthy when ready.sh passes
```

### Boot seam (Ready vs Crash)

Automated fixture check (stub Multica for happy path — no live cloud required):

```bash
./test/boot/run-seam.sh
```

Fast unit suites (auth precedence, App token mint, harness selection; no Docker, no network):

```bash
./test/unit/run-unit.sh
```

## Configuration (placeholders)

See [`.env.example`](.env.example) for optional non-secret knobs. Tokens prefer Secret file mounts under `secrets/` — never bake them into layers.

| Source | Purpose |
| --- | --- |
| `secrets/multica-home/config.json` | Multica PAT + server/workspace (**required** unless `MULTICA_TOKEN` env) |
| `secrets/multica-home/daemon.id` | Stable daemon id across recreates |
| `secrets/cursor/CURSOR_API_KEY` | Cursor harness auth (**required** while `MULTICA_AGENT_CLI` includes `cursor`, the default) |
| `secrets/claude/ANTHROPIC_API_KEY` (or `CLAUDE_CODE_OAUTH_TOKEN` / `ANTHROPIC_AUTH_TOKEN`) | Claude Code harness auth (**required** while `MULTICA_AGENT_CLI` includes `claude`) |
| `secrets/codex/OPENAI_API_KEY` (or `secrets/codex/auth.json` from `codex login`) | OpenAI Codex harness auth (**required** while `MULTICA_AGENT_CLI` includes `codex`) — key is projected into `~/.codex/auth.json` |
| `secrets/antigravity/GEMINI_API_KEY` (or `secrets/antigravity/antigravity-oauth-token`) | Google Antigravity harness auth (**required** while `MULTICA_AGENT_CLI` includes `antigravity`) — the key tier also writes `modelProvider: gemini` into `~/.gemini/antigravity-cli/settings.json`; the token file is the experimental subscription tier |
| `secrets/pi/DEEPSEEK_API_KEY` (or `OPENROUTER_API_KEY`, or another supported Pi provider key) | Pi harness auth (**required** while `MULTICA_AGENT_CLI` includes `pi`) — provider API key read from the process environment |
| `MULTICA_AGENT_CLI` | Harnesses provisioned + gated at boot: `cursor` (default) \| `claude` \| `codex` \| `antigravity` \| `pi` \| any combination. See [Agent CLI harnesses](#agent-cli-harnesses-multica_agent_cli). |
| `secrets/git/GITHUB_TOKEN` | git HTTPS PAT (**required** unless GitLab/Gitea **or** GitHub App trio **or** GHES password pair) |
| `secrets/git/GITHUB_APP_*` | App ID + installation ID + PEM (alternative to `GITHUB_TOKEN`) |
| `secrets/git/GITHUB_USER` + `GITHUB_PASSWORD` | GitHub Enterprise Server password pair (lowest priority; `github.com` rejects it) |
| `secrets/git/GITHUB_HOST` | GitHub host for all GitHub tiers (default `github.com`) |
| `MULTICA_WORKSPACES_ROOT` | Configurable workspaces root (default `/home/agent/workspaces`) |
| `MULTICA_LOG_LEVEL` | Log level mirrored to container stdout: `DEBUG` \| `INFO` (default) \| `WARN` \| `ERROR`. See [Daemon log level](#daemon-log-level-multica_log_level). |
| `MULTICA_WORKSPACE` | Default workspace after login: slug, display name, or UUID (e.g. `fuel-labs`). Fallback: `MULTICA_WORKSPACE_ID`, then Secret `config.json` `.workspace_id`. |
| `MULTICA_WORKSPACE_ID` | Legacy alias of `MULTICA_WORKSPACE` (same resolution) |
| `MULTICA_MACHINE_NAME` | Runtime-list display name — runtimes appear as `<Provider> (<name>)`, e.g. `Cursor (fuel-general)`. Default: OS hostname (the pod name under Kubernetes). See [Machine name](#machine-name-multica_machine_name). |
| `MULTICA_DAEMON_DEVICE_NAME` | Native CLI alias of `MULTICA_MACHINE_NAME` (set only one — differing values are a hard boot error) |
| `MULTICA_EGRESS_PROXY` | `off` (default, direct egress) \| `iron-proxy`. Enables MITM-CA trust + fail-closed boot. See [Egress control](#egress-control-optional). |
| `MULTICA_EGRESS_PROXY_CA` | Proxy CA to trust (default `/run/certs/iron-proxy/ca.crt`); read-only mount, certificate only |
| `MULTICA_FORCE_HTTPS_GIT` | `true` (default) rewrites `git@<host>:` / `ssh://git@<host>/` remotes to HTTPS for every forge host configured above; `false` leaves them untouched. See [Git SSH remotes](#git-ssh-remotes-multica_force_https_git). |

## Machine name (`MULTICA_MACHINE_NAME`)

Multica's runtime list shows one row per agent CLI harness, named
**`<Provider> (<device-name>)`**. The device name comes from the daemon's
`--device-name` (env `MULTICA_DAEMON_DEVICE_NAME`) and defaults to the OS
hostname — which under Kubernetes is the **pod name**, so an unconfigured
deployment shows up as `Cursor (multica-runtime-6cc749d9f7-dr2gh)` (and
`Claude (multica-runtime-6cc749d9f7-dr2gh)` when both harnesses are enabled).

Set `MULTICA_MACHINE_NAME` to name the deployment by its scope instead — every
harness row on that daemon carries the same machine name:

```bash
docker run -e MULTICA_MACHINE_NAME=fuel-general … multica-runtime:local
# → Cursor (fuel-general), Claude (fuel-general)
# Kubernetes: uncomment MULTICA_MACHINE_NAME in examples/k8s/deployment.yaml
```

The entrypoint resolves the name before the hard gates, exports it as
`MULTICA_DAEMON_DEVICE_NAME`, and passes `--device-name` to
`multica daemon start` (only when set — an unset value keeps the CLI default,
which is what you want on a laptop). Validation: 1–64 characters, no control
characters, no leading/trailing whitespace, and it must not contradict an
explicit `MULTICA_DAEMON_DEVICE_NAME`. Bad input is a hard boot failure, not a
silent fallback. Boot logs the resolved name
(`runtime machine name: 'fuel-general' …`).

**First place to look when the UI still shows a generated name:** boot logs a
warning when `MULTICA_AGENT_RUNTIME_NAME` was changed but no machine name is
set — that variable is the daemon's `--runtime-name` and never reaches the
runtime list:

```
WARN: MULTICA_AGENT_RUNTIME_NAME='multica-runtime-prod' does not change the
runtime-list name … — set MULTICA_MACHINE_NAME='multica-runtime-prod' instead
```

| Knob | Effect on the runtime list |
| --- | --- |
| `MULTICA_MACHINE_NAME` / `MULTICA_DAEMON_DEVICE_NAME` | `Cursor (fuel-general)` / `Claude (fuel-general)` — machine part of the default name (this image's option) |
| `MULTICA_AGENT_RUNTIME_NAME` (`--runtime-name`) | **none** — verified against the CLI 0.8.0 `POST /api/daemon/register` payload: it sends `device_name` per runtime, never `runtime_name`. Kept for the daemon's fallback id. |
| `multica runtime rename --machine <name>` | full custom display name (e.g. `fuel-general`, no provider prefix) — server-side `custom_name`, **not** a startup flag |

Because `custom_name` is stored per runtime and the runtime row is keyed by the
stable Secret-projected `daemon.id`, a one-time `multica runtime rename` survives
container recreates — use it when the provider prefix should disappear:

```bash
multica runtime list --output json   # find the runtime id for this daemon
multica runtime rename <runtime-id> fuel-general --machine
```

## Daemon log level (`MULTICA_LOG_LEVEL`)

`MULTICA_LOG_LEVEL` (default `INFO`) controls which daemon log records reach
**container stdout** (`docker logs` / `docker compose logs` / `kubectl logs`).
Accepted values: `DEBUG`, `INFO`, `WARN`, `ERROR` (case-insensitive). An
unrecognised value is a hard boot failure, not a silent fallback.

```bash
docker run -e MULTICA_LOG_LEVEL=WARN … multica-runtime:local
```

### What it does — and does not — do

**The daemon itself is not re-leveled.** As of Multica CLI 0.8.0 (the version
pinned in the `Dockerfile`) `multica daemon start` exposes no log-level knob:

| Check | Result |
| --- | --- |
| `multica daemon start --help` | no `--log-level` (nearest is global `multica --debug` / `MULTICA_DEBUG`, which only adds error detail) |
| `MULTICA_LOG_LEVEL` / any level env | not read by the CLI (binary string scan: only `MULTICA_DEBUG`) |
| `multica config set <key>` | supported keys have no log level |
| `multica daemon logs` | `-f/--follow`, `-n/--lines` only — no filtering |

The daemon's handler level is fixed at debug, so `~/.multica/daemon.log` always
records `DBG` lines (and is rotated/compressed as usual). What this image
controls is the **collection side**: `bin/log-level-filter.sh` sits on the
`multica daemon logs --follow` pipeline that the entrypoint mirrors to stdout,
keeping records at or above the configured level. Lines carrying no level token
(multiline continuations, stack traces) always pass through, since the filter
is stateless — a dropped `DBG` record can therefore leave an orphan
continuation line behind.

Consequences worth knowing:

- `MULTICA_HOME/daemon.log` (inside the container) is still verbose — pull it
  when you need DEBUG detail: `docker exec <c> tail -n 200 ~/.multica/daemon.log`.
- The daemon process's own (unlevelled) stdout/boot banner is not filtered.
- Real quieting needs an upstream `--log-level` / `MULTICA_LOG_LEVEL` on
  `multica daemon start`; that ask is tracked on the issue that produced this
  feature. Once the CLI supports it, this filter becomes a pass-through and can
  be dropped.

### Log streaming and readiness (CLI 0.8.0 quirks)

Two behaviours of the pinned CLI shape this boot contract, and both once cost a
`CrashLoopBackOff` on a healthy daemon (BOX-94):

| CLI behaviour | What boot does about it |
| --- | --- |
| `multica daemon status` exits **0 whether or not a daemon is running** — it reports `{"status":"…"}` in the payload (`runDaemonStatus`) | Boot and `ready.sh` read the `status` field (`running` / `starting`), never the exit code; the log stream is only attached once the daemon reports `running` |
| `multica daemon logs` **hard-fails** (`no log file found … may not have been started in background mode`) when `daemon.log` is absent, and only a daemon **without a TTY on stderr** writes that file (`runDaemonForeground`) | Boot waits (bounded) for `daemon.log` before attaching `--follow`. If it never appears, boot warns and keeps supervising the daemon — the daemon's own stderr is the log then |

Streaming is **best-effort by design**: the container's exit code is the
daemon's exit code. A log follower that dies (missing `daemon.log`, `tail`
missing, rotation trouble) logs a `WARN` and never takes the container down,
because a log-stream failure is not a daemon failure.

## Egress control (optional)

By default the container has **no** egress policy: anything resolvable is
reachable. `MULTICA_EGRESS_PROXY=iron-proxy` puts it behind a
[iron-proxy](https://github.com/ironsh/iron-proxy) sidecar — default-deny
allowlist, per-request audit log, MITM TLS — without adding code to the image:

```bash
# .env (the proxy itself, its DNS answer and the allowlist live in proxy.yaml)
MULTICA_EGRESS_PROXY=iron-proxy
MULTICA_EGRESS_PROXY_CA=/run/certs/iron-proxy/ca.crt
```

What the image does when that is set: validates the CA (missing, non-PEM or
expired → **non-zero exit**, never a silent direct-egress fallback), builds one
bundle = OS trust store + proxy CA, and exports it as `SSL_CERT_FILE`,
`CURL_CA_BUNDLE`, `GIT_SSL_CAINFO`, `NODE_EXTRA_CA_CERTS`,
`REQUESTS_CA_BUNDLE` and `AWS_CA_BUNDLE` so the daemon **and every task it
spawns** inherit trust. What it cannot do: re-point its own DNS — routing to the
proxy (`--dns` / compose `dns:` / k8s `dnsConfig`) is the deployment's job, and
DNS routing alone is bypassable by hardcoded IPs. No "enforced" claim is made.

- Worked, verified compose example: [`examples/iron-proxy/`](examples/iron-proxy/) (CA generation, allowlist scoped to this image's egress, verify + rollback).
- Evaluation, decision record, risks and what is deliberately **not** enabled (secret injection, Kubernetes, nftables/TPROXY enforcement): [`docs/egress-control.md`](docs/egress-control.md).
- Opt-in end-to-end check: `./test/integration/egress-proxy.sh` (Docker + internet; not in CI).

## Design notes

- Repos are **not** cloned at image build or at container start. Register them in Multica workspace/project metadata; materialize with `multica repo checkout` during tasks (first task may cold-clone).
- `asdf` is installed with plugin-install capability; pin tool versions (including AWS CLI) on the workspaces volume, not in the image. Upstream `aws-sso` is image-pinned at a fixed path for stable `credential_process` lines.
- Image-pinned versions are bumped by Renovate, never auto-merged. Three pins have no GitHub releases to read, so they use `customDatasources` instead — see [Pinned dependency updates](docs/dependency-updates.md) for each source and its manual check.
- Patterns inspired by community Multica runtimes (`tini`, non-root user, forge HTTPS helpers) — adapted for a Cursor + Claude Code + OpenAI Codex + Google Antigravity + Pi, asdf-based baseline.
- **Harness ownership is split on purpose.** The Multica daemon (upstream `multica` CLI) owns harness invocation, stream protocol and output parsing; this image owns *provisioning* — install the pinned CLI, gate on its binary + credential, export the daemon's path/auth env. That is why the harness work here is a binary + credential + gate + docs change, not a new parser: adding a harness parser would mean patching the upstream CLI, not this repo.
- `bin/agent-harness.sh` is the single place that knows what a harness needs (binary, credential vars, path overrides). Adding a harness is one `case` branch per helper plus a Dockerfile install step — the entrypoint does not change (Codex was added exactly that way).
- AWS CLI ships with no baked credentials — prefer IRSA / instance role (see [AWS CLI auth tiers](#aws-auth-tiers)). ConfigMap `aws-sso` profiles + operator-exec login are supported for homelab (see [AWS profiles](#aws-profiles-configmaps--pvc-cache)); SSO cache lives on the workspaces PVC.

## License

MIT — see [LICENSE](LICENSE).
