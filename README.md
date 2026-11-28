# osand

Minimal Colima/Docker sandbox for [OpenCode](https://opencode.ai). Runs the agent in a container that only sees your project directory (plus any extra mounts you add), while Cursor on the host edits the same files via bind mounts.

## Prerequisites

macOS with Homebrew. Projects must live under `$HOME` (Colima only shares home by default).

```bash
brew install colima docker docker-buildx docker-credential-helper
```

You do not need to start Colima yourself. `osand init`, `start`, `stop`, `status`, `reset`, `destroy`, and `build` start it when it is stopped. The first launch creates a VM with Apple Virtualization and virtiofs; later runs reuse that VM.

Homebrew installs `docker-buildx` outside the plugin directories the Docker CLI searches, so `docker buildx` can still be an unknown command after `brew install`. Image builds link that plugin into `~/.docker/cli-plugins` when it is not already visible, and they use BuildKit.

## Install

From this repo:

```bash
chmod +x bin/osand
ln -sf "$(pwd)/bin/osand" /usr/local/bin/osand
# or: export PATH="$(pwd)/bin:$PATH"
```

`osand init` writes a small `.osand` marker in the project root so commands work from subdirectories. Add `.osand` to your project’s `.gitignore` if you do not want it committed.

## Quick start

```bash
cd ~/Work/my-app
osand init          # create ~/.osand/projects/<id>/, build images
osand start         # interactive OpenCode TUI in the sandbox
```

Inside OpenCode, connect to **OpenCode Zen** with `/connect`. That login is stored under `~/.osand/projects/<id>/data/` and survives container restarts.

In another terminal (or after exit):

```bash
osand stop
osand status
```

Edits made by the agent appear immediately in Cursor, and vice versa — the project is bind-mounted at `/workspace`.

## GitHub PRs (fine-grained PAT)

Store a PAT in the macOS Keychain (never written to disk by osand):

```bash
osand secret set github
```

Suggested fine-grained PAT permissions for the target repos:

- **Contents** — read/write  
- **Pull requests** — read/write  
- **Metadata** — read-only  

`osand start` injects it as `GH_TOKEN` / `GITHUB_TOKEN` for `gh` inside the container.

```bash
osand secret clear github   # remove from Keychain
```

## Extra directories

When one agent should see frontend + backend repos:

```bash
cd ~/Work/frontend
osand init
osand mount add ~/Work/backend
osand mount list
osand start
```

Primary project → `/workspace`. Extra dirs → `/workspaces/<basename>`.

```bash
osand mount rm ~/Work/backend
```

## Network modes

Default is **allowlist**: the agent container joins an **internal** Docker network (no outbound NAT). A tinyproxy sidecar is dual-homed onto that network and an egress network; only hosts in [`proxy/filter`](proxy/filter) are allowed. Direct sockets that ignore `HTTP(S)_PROXY` cannot reach the internet because there is no route.

```bash
osand network status
osand network allowlist   # default
osand network open        # unrestricted (if allowlist blocks something you need)
```

If the proxy fails to start, `osand start` **refuses** to run in allowlist mode (fail closed). Use `osand network open` only when you intentionally want unrestricted egress.

## Lifecycle

| Command | Effect |
|---------|--------|
| `osand stop` | Remove container (keeps `~/.osand` state) |
| `osand reset` | Wipe OpenCode config + sessions; keep mounts/meta |
| `osand destroy` | Delete all `~/.osand/projects/<id>/` state |
| `osand build` | Rebuild Docker images |

OpenCode settings and agent sessions live in:

```text
~/.osand/projects/<id>/config/   → ~/.config/opencode
~/.osand/projects/<id>/data/     → ~/.local/share/opencode
```

Stopping or killing the session does **not** clear them. `reset` / `destroy` do.

## Layout

```text
~/.osand/
  config
  projects/<id>/
    meta.env
    config/
    data/

repo/
  bin/osand
  lib/*.sh        # common, colima, project, keychain, docker
  Dockerfile
  proxy/          # allowlist proxy image (internal-network sidecar)
  README.md
```

## Security notes

- Only explicitly mounted paths are visible inside the container. Extra mounts under `$HOME` are allowed except sensitive paths (`~/.ssh`, `~/.aws`, `~/.gnupg`, Keychains, etc.) and the entire home directory.
- GitHub PAT stays in Keychain until start, then only as a process env var in the container. Prefer `osand secret set github` with a prompt (avoid putting the token on the command line).
- OpenCode Zen credentials persist in the project `data/` volume (OpenCode’s own storage).
- Allowlist mode blocks non-proxy egress via an internal Docker network, then filters HTTP(S) through tinyproxy. It is still not a microVM / Firecracker boundary.
- Project meta and config are parsed as `KEY=value` (not `source`d) so tampering cannot run arbitrary host shell.

## Troubleshooting

**`docker` not found** — install Colima + Docker CLI. Commands that need the daemon start Colima if it is stopped.

**Legacy builder / `DOCKER_BUILDKIT=0`** — install `docker-buildx`. `osand build` links the Homebrew plugin and builds with BuildKit.

**Empty mount / missing files** — project path must be under `$HOME`.

**Files owned by root** — rebuild so the image UID matches yours: `osand build`.

**Allowlist blocking a host** — add an anchored domain regex to `proxy/filter`, then `osand build`. Use `osand network open` only if you need unrestricted egress.

**Proxy failed; refusing to start** — check `docker ps -a` for the `*-proxy` container and `osand build` to rebuild the proxy image. Or temporarily `osand network open`.

**Refusing to mount sensitive path** — choose a project subdirectory instead of `~/.ssh`, `~/.aws`, or your home directory.
