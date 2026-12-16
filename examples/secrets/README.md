# Secret file layout (compose + K8s parity)

The runtime expects the same paths in docker compose bind-mounts and in
Kubernetes Secret projections. There is **no** Multica-home PVC — only
`config.json` + `daemon.id` are projected; the entrypoint copies them into a
writable ephemeral `$HOME/.multica` so the daemon can write logs/lock/pid.

```text
secrets/
  multica-home/
    config.json     # Multica CLI config (includes token)
    daemon.id       # stable daemon identity (UUID or name)
  cursor/
    CURSOR_API_KEY  # single-line Cursor API key
  claude/           # only when MULTICA_AGENT_CLI includes `claude`
    ANTHROPIC_API_KEY          # option 1: API key
    # CLAUDE_CODE_OAUTH_TOKEN  # option 2: from `claude setup-token`
    # ANTHROPIC_AUTH_TOKEN     # option 3: gateway bearer token (+ ANTHROPIC_BASE_URL env)
  codex/            # only when MULTICA_AGENT_CLI includes `codex`
    OPENAI_API_KEY             # option 1: API key (projected into ~/.codex/auth.json)
    # auth.json                # option 2: a login from `codex login` (API key or ChatGPT OAuth)
  antigravity/      # only when MULTICA_AGENT_CLI includes `antigravity`
    GEMINI_API_KEY             # Gemini API key (the boot adds modelProvider=gemini)
    # antigravity-oauth-token  # experimental subscription tier: `agy` account
    #                          # sign-in token file (copied into the agent home,
    #                          # 0600; modelProvider is then NOT written)
  pi/               # only when MULTICA_AGENT_CLI includes `pi`
    DEEPSEEK_API_KEY           # primary provider key (also OPENROUTER_API_KEY,
    #                          # or any supported Pi provider variable name)
  git/
    GITHUB_TOKEN    # Option A: static PAT (and/or GITLAB_TOKEN, GITEA_TOKEN)
    # Option B: GitHub App (org-safe; use instead of or preferred over PAT)
    # GITHUB_APP_ID
    # GITHUB_APP_INSTALLATION_ID
    # GITHUB_APP_PRIVATE_KEY   # full PEM including BEGIN/END lines
    # Option C: GitHub Enterprise Server username + password (lowest priority;
    # github.com rejects password auth for git-over-HTTPS — pair it with a
    # GITHUB_HOST pointing at the GHES instance)
    # GITHUB_USER
    # GITHUB_PASSWORD
    # GITHUB_HOST              # host for all GitHub tiers (default github.com)
  aws-sso/          # only when `credential_process` profiles use aws-sso
    AWS_SSO_FILE_PASSWORD    # THE PASSPHRASE (file name matches the aws-sso
                             # variable; consumed either as a mounted file via
                             # MULTICA_AWS_SSO_PASSPHRASE_FILE, or as a Secret
                             # `secretKeyRef` env var — see ../aws/README.md)
```

GitHub tiers resolve **App > PAT > password** (first complete one wins; an
incomplete App config falls through to the next tier). Force one with
`GITHUB_AUTH_TIER=app|token|password` when several are configured. The resolved
tier also seeds `gh` CLI auth via `~/.multica/git-auth.env` (0600, never logged);
no extra Secret is needed for `gh`.

## Agent CLI harnesses

`MULTICA_AGENT_CLI` (default `cursor`) names the harnesses this container
provisions and hard-gates: `cursor`, `claude`, `codex`, `antigravity`, `pi`, or
any combination. Claude needs **one** of `ANTHROPIC_API_KEY`,
`CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_AUTH_TOKEN`; Cursor needs
`CURSOR_API_KEY`; Codex needs `OPENAI_API_KEY` **or** a pre-provisioned
`auth.json`; Antigravity needs `GEMINI_API_KEY`; Pi needs a provider API key —
`DEEPSEEK_API_KEY` is primary, `OPENROUTER_API_KEY` second, or any other
supported Pi provider variable. A selected harness with
no credential is a hard boot failure (CrashLoop), not a silent fallback — see
the root README
[Agent CLI harnesses](../README.md#agent-cli-harnesses-multica_agent_cli).

Codex is special: the CLI authenticates from `$CODEX_HOME/auth.json` and ignores
`OPENAI_API_KEY` in the environment, so the entrypoint converts the key into
that file at boot (`codex login --with-api-key`, mode 0600). Mount a real
`auth.json` instead when you already ran `codex login` (ChatGPT OAuth or an API
key) — that file is projected unchanged and the env key is not applied.

Antigravity is the same shape in a different place: `GEMINI_API_KEY` alone has
no effect, so the entrypoint also writes `"modelProvider": "gemini"` into
`~/.gemini/antigravity-cli/settings.json` (mode 0600, other keys preserved, an
operator-provided `modelProvider` never overwritten). This is the Gemini **API
key** tier, billed per token — not a Gemini subscription.

The **experimental** subscription tier instead ships a pre-captured account
sign-in as `antigravity-oauth-token`: sign in to `agy` interactively on a machine
with a browser, then copy `~/.gemini/antigravity-cli/antigravity-oauth-token`
into `secrets/antigravity/`. The boot copies it to the agent home with mode 0600
and does **not** write `modelProvider`, so a stray `GEMINI_API_KEY` cannot
override the subscription credential. Upstream token storage is fragile at `agy`
1.5.25 ([#479](https://github.com/google-antigravity/antigravity-cli/issues/479),
[#2098](https://github.com/google-antigravity/antigravity-cli/issues/2098)), so
the API-key tier stays the supported path.

## Compose

```bash
mkdir -p secrets/multica-home secrets/cursor secrets/git
cp examples/secrets/multica-home/config.json.example secrets/multica-home/config.json
cp examples/secrets/multica-home/daemon.id.example   secrets/multica-home/daemon.id
# edit config.json (server/app URLs, workspace_id, token)
printf '%s' 'cursor_…' > secrets/cursor/CURSOR_API_KEY
# Optional — Claude Code harness (needs MULTICA_AGENT_CLI=claude or cursor,claude):
# mkdir -p secrets/claude
# printf '%s' 'sk-ant-…' > secrets/claude/ANTHROPIC_API_KEY
# Optional — OpenAI Codex harness (needs MULTICA_AGENT_CLI=codex or a combination):
# mkdir -p secrets/codex
# printf '%s' 'sk-…' > secrets/codex/OPENAI_API_KEY
# # or mount a login created by `codex login` instead of the key:
# # cp ~/.codex/auth.json secrets/codex/auth.json
# Optional — Google Antigravity harness (needs MULTICA_AGENT_CLI=antigravity):
# mkdir -p secrets/antigravity
# printf '%s' 'AIza…' > secrets/antigravity/GEMINI_API_KEY
# # EXPERIMENTAL subscription tier instead of the key — an `agy` account sign-in
# # captured on a machine with a browser (the key must then be absent/ignored):
# # cp ~/.gemini/antigravity-cli/antigravity-oauth-token \
# #    secrets/antigravity/antigravity-oauth-token
# Optional — Pi harness (needs MULTICA_AGENT_CLI=pi or a combination).
# DeepSeek is primary; OpenRouter (or another supported provider variable)
# works instead of / alongside it:
# mkdir -p secrets/pi
# printf '%s' 'sk-…' > secrets/pi/DEEPSEEK_API_KEY
# # printf '%s' 'sk-or-…' > secrets/pi/OPENROUTER_API_KEY
# Option A — PAT:
printf '%s' 'ghp_…'    > secrets/git/GITHUB_TOKEN
# Option B — GitHub App (omit GITHUB_TOKEN when switching fully):
# printf '%s' '123456'   > secrets/git/GITHUB_APP_ID
# printf '%s' '12345678' > secrets/git/GITHUB_APP_INSTALLATION_ID
# cp /path/to/app.private-key.pem secrets/git/GITHUB_APP_PRIVATE_KEY
# Optional — aws-sso `credential_process` profiles (non-TTY SecureStore unlock).
# Either export the passphrase directly, or mount it as a file:
#   export AWS_SSO_FILE_PASSWORD='…'            # passphrase, no _FILE suffix
#   mkdir -p secrets/aws-sso                    # …or file wiring:
#   printf '%s' "$AWS_SSO_FILE_PASSWORD" > secrets/aws-sso/AWS_SSO_FILE_PASSWORD
#   # then uncomment MULTICA_AWS_SSO_PASSPHRASE_FILE (+ the mount) in
#   # docker-compose.yml. Note: MULTICA_AWS_SSO_PASSPHRASE_FILE is a PATH;
#   # AWS_SSO_FILE_PASSWORD is the passphrase itself.
# Option C — GitHub Enterprise Server username + password (lowest priority):
# printf '%s' 'ghe.example.com' > secrets/git/GITHUB_HOST
# printf '%s' 'agent'           > secrets/git/GITHUB_USER
# printf '%s' '…'               > secrets/git/GITHUB_PASSWORD
docker compose up -d --build
```

`secrets/` is gitignored — never commit real tokens or App PEMs.

`multica login` may rewrite `workspace_id` to the token's default workspace.
The entrypoint re-pins after login from (in order): env `MULTICA_WORKSPACE`
(or `MULTICA_WORKSPACE_ID`) → projected `config.json` `.workspace_id` → leave
login default. Prefer a slug in env (e.g. `MULTICA_WORKSPACE=fuel-labs`) so
GitOps need not bake UUIDs.

## Kubernetes

See [`examples/k8s/`](../k8s/) for a Deployment that projects the same keys to
`/run/secrets/...`. Consumer overlays (SOPS / Flux) stay out of this published
tree — wire App PEM + IDs in the private overlay only.
