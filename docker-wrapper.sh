#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/diacus/haskell-devbox}"

# Locate the user's project root (the directory holding .devbox/)
function find_devbox_root() {
    # First attempt: use git repository root if available
    if git_root=$(git rev-parse --show-toplevel 2>/dev/null); then
	if [ -f "$git_root/.devbox/docker-compose.yml" ]; then
	    echo "$git_root"
	    return 0
	fi
    fi

    # Fallback: walk up directory tree
    local dir="$PWD"
    while [ "$dir" != "/" ]; do
	if [ -f "$dir/.devbox/docker-compose.yml" ]; then
	    echo "$dir"
	    return 0
	fi
	dir="$(dirname "$dir")"
    done

    return 1
}

function rewrite_path() {
    local arg="$1"

    if [[ "$arg" == "$HOST_ROOT"* ]]; then
	echo "${arg/$HOST_ROOT/$CONTAINER_ROOT}"
    else
	echo "$arg"
    fi
}

function wire_envrc() {
    local envrc="$PROJECT_ROOT/.envrc"
    if [ ! -f "$envrc" ]; then
	printf 'source_env .devbox/.envrc\n' > "$envrc"
	echo "✔ Created .envrc"
    elif grep -qF 'source_env .devbox/.envrc' "$envrc"; then
	echo "✔ .envrc already sources .devbox/.envrc"
    else
	printf '\nsource_env .devbox/.envrc\n' >> "$envrc"
	echo "✔ Added 'source_env .devbox/.envrc' to .envrc"
    fi
}

function wire_gitignore() {
    local gitignore="$PROJECT_ROOT/.gitignore"
    if [ ! -f "$gitignore" ]; then
	printf '.devbox/\n' > "$gitignore"
	echo "✔ Created .gitignore with .devbox/"
    elif grep -qxF '.devbox/' "$gitignore"; then
	echo "✔ .gitignore already contains .devbox/"
    else
	printf '.devbox/\n' >> "$gitignore"
	echo "✔ Added .devbox/ to .gitignore"
    fi
}

function refresh_binaries() {
    echo "▶ Waiting for container to be ready..."
    until docker exec "$CONTAINER" true 2>/dev/null; do
	sleep 1
    done

    echo "▶ Discovering binaries inside container..."
    local binaries
    binaries=$(docker exec "$CONTAINER" sh -c \
	'find "$HOME/.ghcup/bin" -maxdepth 1 ! -type d -executable -printf "%f\n"')

    mkdir -p "$DEVBOX_ROOT/bin"

    # Remove symlinks for binaries that no longer exist (keep the devbox one)
    local link
    for link in "$DEVBOX_ROOT/bin"/*; do
	[ -e "$link" ] || continue
	if [ "$(basename "$link")" = "devbox" ]; then
	    continue
	fi
	if [ -L "$link" ] && ! grep -qxF "$(basename "$link")" <<< "$binaries"; then
	    rm -f "$link"
	fi
    done

    echo "▶ Generating symlinks..."
    local binary
    for binary in $binaries; do
	ln -sf ../docker-wrapper.sh "$DEVBOX_ROOT/bin/$binary"
    done
    ln -sf ../docker-wrapper.sh "$DEVBOX_ROOT/bin/devbox"
}

function cmd_upgrade() {
    local ref="${DEVBOX_REF:-main}"
    local subdir="haskell-devbox-${ref//\//-}"
    local tmp
    tmp="$(mktemp -d)"

    echo "▶ Fetching haskell-devbox@$ref..."
    curl -L "$REPO_URL/archive/refs/heads/$ref.tar.gz" -o "$tmp/repo.tar.gz"
    tar -xzf "$tmp/repo.tar.gz" -C "$tmp"

    mv -f "$tmp/$subdir/Dockerfile" \
	  "$tmp/$subdir/docker-compose.yml" \
	  "$tmp/$subdir/docker-wrapper.sh" \
	  "$DEVBOX_ROOT/"
    rm -rf "$tmp"

    echo "✔ Devbox files updated."
    wire_envrc
    wire_gitignore

    echo "▶ Rebuilding container..."
    docker compose up --build -d

    refresh_binaries
    echo "✔ Upgrade complete."
}

function cmd_uninstall() {
    echo "▶ Stopping and removing container..."
    docker compose down -v || echo "  (container was not running)"

    local envrc="$PROJECT_ROOT/.envrc"
    if [ -f "$envrc" ] && grep -qF 'source_env .devbox/.envrc' "$envrc"; then
	grep -vF 'source_env .devbox/.envrc' "$envrc" > "$envrc.tmp"
	mv "$envrc.tmp" "$envrc"
	# Drop the file entirely if nothing else was left in it
	if ! grep -q '[^[:space:]]' "$envrc"; then
	    rm -f "$envrc"
	    echo "✔ Removed .envrc (nothing else was in it)"
	else
	    echo "✔ Removed devbox wiring from .envrc"
	fi
    fi

    rm -rf "$DEVBOX_ROOT"
    echo "✔ Devbox uninstalled."
}

# Find the project root
PROJECT_ROOT="$(find_devbox_root)" || {
    echo ".devbox/docker-compose.yml not found in the current directory or any parent." >&2
    exit 1
}
DEVBOX_ROOT="$PROJECT_ROOT/.devbox"

# Load devbox variables from .envrc; works with or without direnv
# shellcheck disable=SC1091
source <(grep -E '^export (SERVICE|CONTAINER|USER_ID|GROUP_ID)=' "$DEVBOX_ROOT/.envrc" || true)

SERVICE="${SERVICE:-devbox}"
CONTAINER="${CONTAINER:-$(basename "$PROJECT_ROOT")-devbox}"

cd "$DEVBOX_ROOT"

# Lifecycle commands, when invoked as `devbox`
if [ "$(basename "$0")" = "devbox" ]; then
    case "${1:-}" in
	up)
	    exec docker compose up -d
	    ;;
	down)
	    exec docker compose down
	    ;;
	rebuild)
	    exec docker compose up --build -d
	    ;;
	upgrade)
	    cmd_upgrade
	    exit 0
	    ;;
	uninstall)
	    cmd_uninstall
	    exit 0
	    ;;
	*)
	    cat >&2 <<EOF
usage: devbox <command>

commands:
  up         start the devbox container
  down       stop and remove the devbox container
  rebuild    rebuild the image and start the devbox container
  upgrade    update devbox files from GitHub ($REPO_URL) and rebuild
  uninstall  remove the devbox container and all devbox files
EOF
	    exit 1
	    ;;
    esac
fi

# Determine invoked command name
CMD="$(basename "$0")"

# Path translation: host project root -> /workspace
HOST_ROOT="$PROJECT_ROOT"
CONTAINER_ROOT="/workspace"

# Check if service is running
if ! docker compose ps --services --filter "status=running" | grep -qx "$SERVICE"; then
  echo "▶ Starting service $SERVICE..."
  docker compose up -d "$SERVICE"
fi

REWRITTEN_ARGS=()

for arg in "$@"; do
    REWRITTEN_ARGS+=("$(rewrite_path "$arg")")
done

if [ -t 1 ]; then
  exec docker compose exec "$SERVICE" "$CMD" "${REWRITTEN_ARGS[@]}"
else
  exec docker compose exec -T "$SERVICE" "$CMD" "${REWRITTEN_ARGS[@]}"
fi
