# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

haskell-devbox is not a software application; it is a packaged Docker-based Haskell development environment. A per-project "devbox" container holds the GHC toolchain while source code stays on the host, and all devbox files are isolated in a `.devbox/` directory inside the user's project so existing projects can adopt it without collisions. Six files total: `install.sh` (bootstrapper), `Dockerfile`, `docker-compose.yml`, `docker-wrapper.sh` (the shim everything else hangs off), plus README.org/LICENSE.

## How the Pieces Fit Together

The system only makes sense as a lifecycle:

1. **`install.sh`** runs inside a *user's* project directory (empty or existing). It is two-phased in one file: without `DEVBOX_SRC_DIR` set it is the *bootstrap* — it downloads the tarball of the `main` branch (`DEVBOX_REF` overrides the branch) and `exec`s the **downloaded branch's own** `install.sh`, so installer logic always matches the files installed; with `DEVBOX_SRC_DIR` pointing at an already-extracted tarball it is the *installer* — it copies `Dockerfile`, `docker-compose.yml`, and `docker-wrapper.sh` into a new `.devbox/` directory, writes `.devbox/.envrc` (exports `USER_ID`, `GROUP_ID`, `CONTAINER=<dirname>-devbox`, `SERVICE=devbox`, and `.devbox/bin` on `PATH`), builds/starts the container from inside `.devbox/`, then discovers executables in the container's `~/.ghcup/bin` and symlinks each of them into `.devbox/bin/` — all named symlinks pointing at the same `../docker-wrapper.sh`, plus a `devbox` symlink for lifecycle commands. Finally it appends exactly one line (`source_env .devbox/.envrc`) to the project root `.envrc` (creating it if missing, never overwriting an existing one), adds `.devbox/` to `.gitignore`, and runs `direnv allow` when direnv is present.

2. **`Dockerfile`** (Debian bookworm-slim) creates a user matching the host UID/GID so files written in `/workspace` keep correct ownership, and installs ghcup plus the *recommended* GHC, cabal, and HLS.

3. **`docker-compose.yml`** lives in `.devbox/`; `build.context: .` therefore resolves to `.devbox/` (the Dockerfile needs no project files), the volume mounts the *parent* directory at `/workspace` (`- ..:/workspace`), and the top-level `name:` plus `container_name:` both key off `${CONTAINER}` so each devbox is a distinct compose project.

4. **`docker-wrapper.sh`** is invoked as `ghc`, `cabal`, etc. via the symlinks (it uses `basename "$0"` as the command to run). It locates the project root — git toplevel if it contains `.devbox/docker-compose.yml`, otherwise walking up parent directories — self-sources `SERVICE`/`CONTAINER`/`USER_ID`/`GROUP_ID` from `.devbox/.envrc` (grepping `export` lines, so it does not depend on direnv) with fallback defaults, `cd`s into `.devbox/`, auto-starts the compose service if it isn't running, rewrites arguments beginning with the host project root to `/workspace`, and `exec`s `docker compose exec` (TTY-aware: adds `-T` when stdout isn't a terminal).

5. **`devbox` subcommands** dispatch when the wrapper is invoked as `devbox`: `up`, `down`, `rebuild`, `upgrade` (re-fetches the tarball and `mv`-replaces only the files inside `.devbox/`, re-runs the `.envrc`/`.gitignore` wiring, rebuilds, refreshes symlinks; `DEVBOX_REF` overrides the branch), and `uninstall` (`docker compose down -v`, strips the `source_env .devbox/.envrc` line from the root `.envrc`, then `rm -rf .devbox/`).

## Things That Are Easy to Break

- The installer and `devbox upgrade` pull the **`main` branch** tarball; changes don't reach users until they're merged to `main`, not just committed on a dev branch. `DEVBOX_REF=<branch>` exists to test other branches.
- Users' pre-existing files must never be clobbered: only `.devbox/` contents may be rewritten, and root `.envrc`/`.gitignore` may only gain an idempotent (grep-checked) line.
- Argument path rewriting only matches arguments that *start with* the host project root (the `.devbox/` parent); relative paths and paths outside the project pass through unchanged. Relative paths work only because the compose file sets `working_dir: /workspace`.
- The compose volume is `- ..:/workspace` — it mounts the parent of `.devbox/`. Both the wrapper's `CONTAINER` default and the installer's `CONTAINER` key off `basename` of the project directory; renaming the project directory changes the container name (stale container = wrapper starts a fresh one).
- Symlink names in `.devbox/bin` must exactly match the binary names found in `~/.ghcup/bin` inside the container; the extra `devbox` symlink is excluded from stale-link cleanup.
- `.devbox/.envrc` uses plain `export PATH=...` with an absolute path (not direnv's `PATH_add`) so the wrapper can also source it with plain bash — the wrapper greps only `SERVICE|CONTAINER|USER_ID|GROUP_ID` out of it.
- `devbox upgrade` replaces `docker-wrapper.sh` itself via `mv` while it may be running; this only works because `mv` (rename) keeps the running instance's open file intact across filesystems it must be a rename — keep using `mv`, not copy-in-place.

## Development Workflow

No build, lint, or test commands exist — testing means exercising the install/flow:

1. Create a scratch directory and run `bash /path/to/install.sh` from inside it (or `docker compose up --build -d` from inside `.devbox/` to just rebuild the image after editing the Dockerfile).
2. Check the generated `.devbox/.envrc` and root `.envrc`, then test wrapping with e.g. `ghc --version` or `cabal --version` (with direnv allowed, or `export PATH="$PWD/.devbox/bin:$PATH"`).
3. The wrapper's path-translation can be checked with something like `ghci /path/to/project/Foo.hs` — the argument should appear as `/workspace/Foo.hs` inside the container.
4. Test `devbox up/down/rebuild/upgrade/uninstall`, and install-over-existing-project (pre-created `Dockerfile`, `docker-compose.yml`, `.envrc`) to confirm no collisions.
5. `devbox uninstall` (or `cd .devbox && docker compose down -v && cd .. && rm -rf .devbox`) removes everything. Test in a scratch directory, never inside this repository checkout.
