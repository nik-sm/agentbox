# agentbox

Run LLM agents in a rootless Podman container scoped to your current folder, with a Squid proxy enforcing a domain allowlist.

## TL;DR

```sh
cd ~/src/my-app
agentbox init my-app       # once: a settings folder with commented examples
agentbox                   # start the sandbox if needed, then open a shell in it; run `claude` or `codex` there
                           # `tmux` keeps sessions alive: `exit` leaves the shell, tmux keeps running
agentbox restart-proxy --allow docs.rs   # let the running sandbox reach one more site, until `agentbox down`
agentbox describe          # show settings and hosts that have been blocked by the proxy
agentbox ls                # show every running sandbox
agentbox down              # stop the sandbox (asks first while tmux windows are open)
```

## Install

Install Podman 4.3 or later:

```sh
sudo apt install podman                     # Ubuntu 24.04+
sudo dnf install podman                     # Fedora, RHEL, AlmaLinux
brew install podman && podman machine init && podman machine start   # macOS 12.3+
```

Install `agentbox`:

```sh
git clone https://github.com/nik-sm/agentbox ~/src/agentbox
~/src/agentbox/agentbox install   # links ~/.local/bin/agentbox, creates ~/.config/agentbox; prints the PATH line if needed
```

On Linux:

```sh
loginctl enable-linger                      # the sandbox keeps running after you log out
# only where SELinux is enforcing (Fedora, RHEL, AlmaLinux):
echo --security-opt=label=disable >>~/.config/agentbox/podman-options.txt
```

The first `agentbox` builds the images (a few minutes). `agentbox selftest` checks the isolation on this machine.

## Setting Up Agents

Logins persist in `~/.local/state/agentbox/agents/` and are shared by every sandbox, so each agent needs signing in once.

### Claude Code

In the sandbox, run `claude`, open the link it prints in any browser, and paste the code shown there back into the terminal. For a bell in the tmux window of a session that waits for input, choose the terminal bell under Notifications in Claude Code's `/config`.

### Codex

The browser sign-in sends your browser to `127.0.0.1` at the end, which is the browser's machine, not the sandbox. Use one of:

```sh
codex login --device-auth                            # open the link on any device and enter the code
printenv OPENAI_API_KEY | codex login --with-api-key  # with an API key (pass it in: agentbox -e OPENAI_API_KEY)
```

Or run `codex login`, sign in, and when the browser fails to load `http://127.0.0.1:1455/auth/callback?...`, copy that address and run `curl '<address>'` in a second shell in the sandbox (`agentbox` in another terminal).

### Local LLM

`--offline --allow` ignores the saved allowlists and opens *only* the host and port you name:

```sh
# Ollama running on your laptop
agentbox --offline --allow host.containers.internal:11434

# LiteLLM / vLLM gateway on your LAN (forwards ANTHROPIC_AUTH_TOKEN from your host env)
agentbox --offline --allow 192.168.1.10:4000 \
  -e ANTHROPIC_BASE_URL=http://192.168.1.10:4000 \
  -e ANTHROPIC_AUTH_TOKEN
```

> On Linux, a local model server bound only to `127.0.0.1` won't be reachable from the proxy container - bind it to the Podman bridge interface or `0.0.0.0` (with firewall rules), and verify with `curl -v http://host.containers.internal:11434/` inside the sandbox. `examples/local-llm` has a project setup.

## Working in the Sandbox

- **tmux:** `agentbox` opens a shell; start `tmux` in it to keep sessions running after you leave. In tmux, Ctrl-b c opens a window, Ctrl-b 1 to 9 (or a click on its name) switches, Ctrl-b d detaches back to the shell; `exit` then leaves the sandbox, and tmux keeps running in it. Back in: `agentbox`, then `tmux attach` (or `agentbox -- tmux attach`).
- **Subfolders:** in a subfolder of a project, `agentbox` uses the project's sandbox and opens the shell in that subfolder.
- **Lifetime:** the sandbox runs until `agentbox down`, a restart of the host, or `podman machine stop`. Its tmux windows and programs end then; workspace files, volumes, logins, and transcripts stay.
- **Single-use:** `agentbox once` starts a separate sandbox with the same settings, which ends with its shell (or with `-- CMD`) and leaves nothing running. Scripts use `agentbox once -- CMD`; `agentbox -- CMD` starts the folder's sandbox and leaves it running.
- **When settings apply:** settings and options apply when the sandbox starts. While already running, use `agentbox` to re-enter the sandbox and see what changed since the start:
  - allowlist edits and more hosts: `agentbox restart-proxy [--allow HOST]` replaces the proxy container with one that has the current allowlists; the sandbox and everything in it keep running. Hosts given with `--allow` last until `agentbox down`
  - to change anything else (`env.txt`, `podman-options.txt`, `volumes.txt`, dotfiles, other options, a rebuilt image): use `agentbox down` then `agentbox`

## Common Examples

**Allow extra sites** (the default allowlist only permits Anthropic and OpenAI endpoints): add them to the project's `allowlist.txt` to keep them, or pass `--allow` for this sandbox only.

```sh
echo .crates.io >>~/.config/agentbox/projects/my-app/allowlist.txt
agentbox restart-proxy                        # a running sandbox picks up the edit
agentbox restart-proxy --allow docs.python.org  # until agentbox down
```

> `agentbox describe` and `agentbox down` list the hosts Squid has blocked - handy when figuring out what a build or tool needs.

**Work completely offline** (no network interface except `lo`):

```sh
agentbox build        # run once while online to build base and proxy images
agentbox --offline    # launch with networking disabled
```

**Pass environment variables or run a command directly:**

```sh
agentbox -e ANTHROPIC_API_KEY -e DEBUG=1            # copy from host env, or set explicitly
agentbox -- claude -p "Debug these logs" < log.txt  # run a command in the sandbox instead of a shell
```

**Resume a previous conversation:** logins and transcripts persist, even after `agentbox down`. In the sandbox, run:

```sh
claude --continue     # resume the latest Claude session in this workspace
codex resume          # pick from previous Codex sessions
```

**A single-use sandbox that ends with its shell**, here in a throwaway folder:

```sh
(cd "$(mktemp -d)" && agentbox once)
```

## Per-Project Settings (`agentbox init`)

`agentbox init NAME` registers the current folder as a project and creates `~/.config/agentbox/projects/NAME/` with these files, each with commented examples. A project's `allowlist.txt`, `env.txt` and `podman-options.txt` replace the global files of the same name (in `~/.config/agentbox/`), which then apply only to folders without a project. So that nothing goes missing, `init` copies the global entries into the new project files; after that, edits to the global files no longer reach the project.

| File | Purpose | Format |
| --- | --- | --- |
| `allowlist.txt` | The complete set of allowed domains and `host:port` entries | One entry per line |
| `env.txt` | Environment variables | `KEY=value` per line (no quotes) |
| `podman-options.txt` | Podman options | One `--cap-add=`, `--security-opt=` or `--volume=` per line |
| `volumes.txt` | Persistent Podman volumes for caches/toolchains, in addition to current folder. | `name:/container/path` per line |
| `Containerfile.example` | A custom image, unused until you rename it to `Containerfile` and run `agentbox build` | Containerfile that starts with `ARG BASE` and `FROM $BASE` |

### Allowlist syntax

```text
example.com          # exact domain (ports 80 and 443 only)
.example.com         # example.com and all subdomains (ports 80 and 443)
192.168.1.10:4000    # exact host and port (required for LAN/private IPs and non-80/443 ports)
.example.com:8443    # domain and subdomains on a specific port
```

### Custom project image & volumes

The `examples/` directory includes ready-to-copy setups (`rust-game-dev`, `local-llm`, and nested Podman builds). **Always review an example's `allowlist.txt` before copying it:**

```sh
agentbox init rust-game-dev
cp ~/src/agentbox/examples/rust-game-dev/* ~/.config/agentbox/projects/rust-game-dev/
agentbox build                   # builds localhost/agentbox-project-rust-game-dev
agentbox
```

`examples/rust-game-dev/volumes.txt` mounts persistent Podman volumes (`agentbox-rust-game-dev-cargo` and `agentbox-rust-game-dev-target`) so crate downloads and build artifacts survive across container restarts without clobbering host builds.

If you move a project folder on the host, update its path in `~/.config/agentbox/projects/<name>/workspace.txt` (run `agentbox describe` to check what `agentbox` resolves for the current folder).

## Dotfiles & Shell History

The image ships defaults for zsh and tmux (`defaults/`, read before your own files). Put shell or git config files in `~/.config/agentbox/dotfiles/` to add to or override them (symlinks are followed and copied into `/home/dev/` when a sandbox starts):

```sh
echo "alias ll='ls -lah'" >> ~/.config/agentbox/dotfiles/.zshrc
# git: copy only your name and email; a host .gitconfig often includes signing or credential programs missing from the sandbox
git config -f ~/.config/agentbox/dotfiles/.gitconfig user.name "$(git config user.name)"
git config -f ~/.config/agentbox/dotfiles/.gitconfig user.email "$(git config user.email)"
```

Inside the container, `$AGENTBOX` is set to `1` and the prompt gets a cyan `[agentbox]` prefix. Initialized projects also save zsh history to `~/.local/state/agentbox/projects/<name>/zsh_history`.

## How the Sandbox Works

```text
+- host (on macOS: podman machine VM) -------------------------------+
|                                                                   |
|  project folder (rw)                 allowlists (ro)              |
|  logins, transcripts (rw)                    |                    |
|         |                                    |                    |
|         v                                    v                    |
|  +- agent container --------+         +- proxy container ------+  |
|  | /workspaces/<project>    |         | squid (:3128)          |  |
|  | zsh, claude, codex       +-------->| allowlist + host:port  +--+--> internet
|  | uid 1000 = host user     |         | blocks private IPs     |  |
|  | --cap-drop all           |         +------------------------+  |
|  +--------------------------+                                     |
|     internal network: no default gateway, no DNS                  |
+-------------------------------------------------------------------+
```

- **Workspace & protected paths:** The project folder is mounted read-write at `/workspaces/<name>` (or `/workspaces/by-path/<host-path>` for folders without a project, whose sandbox name ends in a short hash of the path). To stop an agent from modifying host git hooks or editor tasks, `.git/config`, `.git/hooks`, `.vscode`, and `.devcontainer` are mounted read-only on top: VS Code runs tasks, settings and dev container commands from those folders on the host. agentbox creates the ones that are missing as empty folders, and removes them again when no sandbox of that folder is left. The rest of `.git` stays writable so the agent can commit. If `.git` or a protected path is a symlink, `agentbox` refuses to start.
- **Worktrees and submodules:** their `.git` file points at a git folder outside the workspace, which the sandbox cannot see, so git does not work in a sandbox of a worktree or submodule. Open the main checkout instead.
- **Persistent state:** Agent credentials and transcripts live in `~/.local/state/agentbox/agents/{claude,codex}` and are shared across all sandboxes. Everything else in the container is discarded when the sandbox ends unless backed by `volumes.txt`.
- **Caveats to keep in mind:**
  - The agent can read anything in the mounted folder, including `.env` files, and send it to any allowlisted domain. `agentbox` refuses to mount your home folder or a folder that contains it.
  - Server-side model tools (such as web search run by Anthropic or OpenAI) happen on the provider's servers, outside the proxy.
  - Because `~/.claude` and `~/.codex` are shared, a session in one repo can read transcripts from another, and settings it writes there (such as Claude Code hooks) apply in every sandbox.
  - Path protection only covers `.git/config`, `.git/hooks`, `.vscode`, and `.devcontainer` at the workspace root. Other files that programs on the host act on are writable by the agent; review changes to them before such a program runs on the host:
    - build scripts and tests (`Makefile`, `package.json` scripts, `build.rs`)
    - automation on entering the folder or committing (`.envrc` for direnv, `mise.toml`, `.pre-commit-config.yaml`, `.husky/`)
    - other editors' and agents' project settings (`.idea/`, `.zed/`, `.claude/settings.json` hooks)
    - git's own lookups: the rest of `.git` stays writable, so an agent can point the repository's shared settings at a folder of its own (`.git/commondir`), whose config and hooks host git then uses (`agentbox` warns when that file exists); the same holds for submodules (`.git/modules/`) and nested repositories

## Podman Inside `agentbox` (Nested Builds)

Two examples configure rootless Podman inside the sandbox so an agent can build and test container images:

| Example | Extra flags needed | Notes |
| --- | --- | --- |
| `examples/nested-build-single-user` | None | Uses `vfs` storage and a single UID. Run inner builds/containers with `--network host`. |
| `examples/nested-build-multi-user` | `--cap-add=SETUID --cap-add=SETGID --cap-add=SYS_CHROOT` (in its `podman-options.txt`) | Uses `overlay` storage (via `volumes.txt`) and supports images that create/switch Unix users. |

**Single-user setup:**

```sh
agentbox init my-container-project
cp ~/src/agentbox/examples/nested-build-single-user/Containerfile \
  ~/.config/agentbox/projects/my-container-project/
agentbox build

agentbox --allow registry-1.docker.io --allow auth.docker.io --allow deb.debian.org \
  --allow production.cloudflare.docker.com --allow production.cloudfront.docker.com
# Inside the sandbox:
podman build --network host -t localhost/prototype .
podman run --rm --network host localhost/prototype
```

> Registries often redirect blob downloads to a separate CDN host - check the blocked hosts in `agentbox describe` and add them to your allowlist. For single-user Debian builds, pass `-o APT::Sandbox::User=root` to `apt-get`.

**Multi-user setup:** the example's `podman-options.txt` adds the three capabilities.

```sh
agentbox init my-multiuser-image
cp ~/src/agentbox/examples/nested-build-multi-user/* \
  ~/.config/agentbox/projects/my-multiuser-image/
agentbox build

agentbox --allow registry-1.docker.io --allow auth.docker.io \
  --allow production.cloudflare.docker.com --allow production.cloudfront.docker.com
```

## Command & File Reference

```text
agentbox [options] [-- CMD...]        Open zsh (or run CMD) in this folder's sandbox; start it first if needed
agentbox once [options] [-- CMD...]   Start a single-use sandbox that ends with its shell (or CMD)
agentbox restart-proxy [--allow D]    Apply allowlist edits (and add hosts) to the running sandbox's proxy
agentbox down [NAME]                  Stop this folder's sandbox, or the one named NAME (see agentbox ls)
agentbox ls                           List the running sandboxes
agentbox init [NAME]                  Make this folder a project, with commented settings files
agentbox describe                     Show the settings, warnings, and blocked hosts for this folder
agentbox build                        Rebuild base, proxy, and current project images
agentbox selftest [podman options]    Verify sandbox user, capabilities, mounts, and network isolation
agentbox install                      Link ~/.local/bin/agentbox to this checkout
agentbox uninstall                    List what agentbox left on this machine, with the commands to remove it
```

CLI flags: `--allow HOST[:PORT]`, `-e VAR[=VALUE]`, `--offline`, `--cap-add CAP`, `--security-opt OPT`, `--volume SRC:DST[:ro]`. Each value can follow a space or an `=`.

**CAUTION:** The `--cap-add`, `--security-opt`, and `--volume` options are passed to `podman run` unchanged and each one loosens the sandbox:
- `--cap-add` returns a capability
- `--volume` exposes another host folder
- `--security-opt` changes a security setting of both the agent container and the proxy container

Run `agentbox selftest` (or `agentbox selftest --security-opt=label=disable` on SELinux-enforcing hosts) to verify your Podman setup and sandbox isolation against a throwaway workspace.

```text
~/.config/agentbox/                   Override root with $XDG_CONFIG_HOME
|-- allowlist.txt                     Allowed domains and host:port entries (folders without a project)
|-- env.txt                           Environment variables (folders without a project)
|-- podman-options.txt                Podman options (folders without a project)
|-- dotfiles/                         Files/symlinks copied into /home/dev/ at startup (every sandbox)
`-- projects/<name>/                  Created by `agentbox init`
    |-- workspace.txt                 Host path to the project folder
    |-- allowlist.txt                 The project's allowlist (replaces the global one)
    |-- env.txt                       The project's environment variables (replaces the global file)
    |-- podman-options.txt            The project's Podman options (replaces the global file)
    |-- volumes.txt                   Persistent Podman volumes (name:/path)
    |-- Containerfile.example         Custom image, unused until renamed to Containerfile
    `-- Containerfile                 Custom image (optional)

~/.local/state/agentbox/              Override root with $XDG_STATE_HOME
|-- agents/{claude,codex}/            Shared logins, settings, and conversation transcripts
|-- projects/<name>/zsh_history       Per-project shell history
`-- sessions/<id>/                    Proxy allowlist, options, and dotfiles of a running sandbox
```
