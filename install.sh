#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/diacus/haskell-devbox}"
DEVBOX_REF="${DEVBOX_REF:-main}"
SUBDIR="haskell-devbox-${DEVBOX_REF//\//-}"

PROJECT_DIR="$(pwd)"
DEVBOX_DIR="$PROJECT_DIR/.devbox"
BIN_DIR="$DEVBOX_DIR/bin"

if [ -z "${DEVBOX_SRC_DIR:-}" ]; then
    # Bootstrap phase: fetch the branch being installed and re-run *its*
    # install.sh, so installer logic always matches the files installed.
    TMP_DIR="$(mktemp -d)"
    echo "▶ Fetching haskell-devbox@$DEVBOX_REF..."
    curl -L "$REPO_URL/archive/refs/heads/$DEVBOX_REF.tar.gz" -o "$TMP_DIR/repo.tar.gz"
    tar -xzf "$TMP_DIR/repo.tar.gz" -C "$TMP_DIR"
    exec env DEVBOX_SRC_DIR="$TMP_DIR/$SUBDIR" bash "$TMP_DIR/$SUBDIR/install.sh"
fi

SRC_DIR="$DEVBOX_SRC_DIR"

USER_ID=$(id -u)
GROUP_ID=$(id -g)
CONTAINER="$(basename $PROJECT_DIR)-devbox"
SERVICE="devbox"
TMP_DIR="$(dirname "$SRC_DIR")"


echo "▶ Bootstrapping $SERVICE..."

mkdir -p "$DEVBOX_DIR"
mv "$SRC_DIR/Dockerfile" "$DEVBOX_DIR/"
mv "$SRC_DIR/docker-compose.yml" "$DEVBOX_DIR/"
mv "$SRC_DIR/docker-wrapper.sh" "$DEVBOX_DIR/"
rm -rf "$TMP_DIR"

echo "✔ Devbox files downloaded to .devbox/."

echo "▶ Saving environment variables to .devbox/.envrc..."

cat > "$DEVBOX_DIR/.envrc" <<EOF
export USER_ID=$USER_ID
export GROUP_ID=$GROUP_ID
export CONTAINER=$CONTAINER
export SERVICE=$SERVICE
export PATH="$BIN_DIR:\$PATH"
EOF

echo "▶ Building and starting container..."
(
  cd "$DEVBOX_DIR" \
  && USER_ID="$USER_ID" GROUP_ID="$GROUP_ID" CONTAINER="$CONTAINER" SERVICE="$SERVICE" \
     docker compose up --build -d
)

echo "▶ Ensuring wrapper is executable..."
chmod +x "$DEVBOX_DIR/docker-wrapper.sh"

echo "▶ Creating local bin directory..."
mkdir -p "$BIN_DIR"

echo "▶ Waiting for container to be ready..."
until docker exec "$CONTAINER" true 2>/dev/null; do
  sleep 1
done

echo "▶ Discovering binaries inside container..."

BINARIES=$(docker exec "$CONTAINER" sh -c \
  'find "$HOME/.ghcup/bin" -maxdepth 1 ! -type d -executable -printf "%f\n"')

echo "▶ Generating symlinks..."

for BINARY in $BINARIES; do
  ln -sf ../docker-wrapper.sh "$BIN_DIR/$BINARY"
done
ln -sf ../docker-wrapper.sh "$BIN_DIR/devbox"

ENVRC="$PROJECT_DIR/.envrc"
if [ ! -f "$ENVRC" ]; then
  printf 'source_env .devbox/.envrc\n' > "$ENVRC"
  echo "✔ Created .envrc"
elif grep -qF 'source_env .devbox/.envrc' "$ENVRC"; then
  echo "✔ .envrc already sources .devbox/.envrc"
else
  printf '\nsource_env .devbox/.envrc\n' >> "$ENVRC"
  echo "✔ Added 'source_env .devbox/.envrc' to .envrc"
fi

GITIGNORE="$PROJECT_DIR/.gitignore"
if [ ! -f "$GITIGNORE" ]; then
  printf '.devbox/\n' > "$GITIGNORE"
  echo "✔ Created .gitignore with .devbox/"
elif grep -qxF '.devbox/' "$GITIGNORE"; then
  echo "✔ .gitignore already contains .devbox/"
else
  printf '.devbox/\n' >> "$GITIGNORE"
  echo "✔ Added .devbox/ to .gitignore"
fi

if command -v direnv >/dev/null 2>&1; then
  direnv allow
else
  echo "ℹ Install and allow direnv to activate the environment:"
  echo "  direnv allow"
fi

echo "✔ Installation complete."
