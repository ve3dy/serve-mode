#!/usr/bin/env bash
# One-line installer for Serve Mode (macOS Apple silicon).
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/ve3dy/serve-mode/main/install.sh | bash
# Optional env:
#   SERVE_MODE_VERSION=v0.4.2   install a specific release tag (default: latest)
#   SERVE_MODE_REPO=ve3dy/serve-mode
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
REPO="${SERVE_MODE_REPO:-ve3dy/serve-mode}"
REQ_TAG="${SERVE_MODE_VERSION:-latest}"
APP_DIR="$HOME/Applications"
APP="$APP_DIR/ServeMode.app"
BIN_DIR="$HOME/.local/bin"
LABEL="com.veedy.serve-mode-tray"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

die() { printf 'serve-mode install: %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "macOS is required."
[[ "$(uname -m)" == "arm64" ]] || die "Apple silicon (arm64) is required."

if ! command -v jq >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    echo "Installing required dependency: jq (via Homebrew)..."
    brew install jq
  else
    die "jq is required. Install Homebrew (https://brew.sh) and run: brew install jq"
  fi
fi

if [[ "$REQ_TAG" == "latest" ]]; then
  API_URL="https://api.github.com/repos/$REPO/releases/latest"
else
  API_URL="https://api.github.com/repos/$REPO/releases/tags/$REQ_TAG"
fi

echo "Checking $REPO release ($REQ_TAG)..."
RELEASE_JSON="$(curl -fsSL -H 'Accept: application/vnd.github+json' "$API_URL")" \
  || die "Could not fetch release metadata from $API_URL"

TAG="$(printf '%s' "$RELEASE_JSON" | jq -r '.tag_name // empty')"
TARBALL_URL="$(printf '%s' "$RELEASE_JSON" | jq -r '[.assets[] | select(.name | endswith("-arm64.tar.gz")) | .browser_download_url][0] // empty')"
TARBALL_NAME="$(printf '%s' "$RELEASE_JSON" | jq -r '[.assets[] | select(.name | endswith("-arm64.tar.gz")) | .name][0] // empty')"
SUMS_URL="$(printf '%s' "$RELEASE_JSON" | jq -r '[.assets[] | select(.name == "SHA256SUMS.txt") | .browser_download_url][0] // empty')"

[[ -n "$TAG" && -n "$TARBALL_URL" ]] || die "No arm64 release archive found for $REPO ($REQ_TAG)."

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Downloading $TARBALL_NAME ($TAG)..."
curl -fL --progress-bar "$TARBALL_URL" -o "$TMP/$TARBALL_NAME"

if [[ -n "$SUMS_URL" ]]; then
  curl -fsSL "$SUMS_URL" -o "$TMP/SHA256SUMS.txt"
  echo "Verifying SHA-256 checksum..."
  (cd "$TMP" && shasum -a 256 -c SHA256SUMS.txt >/dev/null) \
    || die "SHA-256 checksum verification failed!"
fi

echo "Extracting ServeMode.app..."
tar -xzf "$TMP/$TARBALL_NAME" -C "$TMP"
[[ -d "$TMP/ServeMode.app" ]] || die "Archive did not contain ServeMode.app."

xattr -dr com.apple.quarantine "$TMP/ServeMode.app" 2>/dev/null || true

launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
pkill -x ServeMode 2>/dev/null || true
sleep 0.5

mkdir -p "$APP_DIR" "$BIN_DIR" "$HOME/Library/LaunchAgents"
rm -rf "$APP"
mv "$TMP/ServeMode.app" "$APP"

ln -sf "$APP/Contents/Resources/bin/serve-mode" "$BIN_DIR/serve-mode"
ln -sf "$APP/Contents/Resources/bin/serve-mode-router" "$BIN_DIR/serve-mode-router"
ln -sf "$APP/Contents/Resources/bin/serve_mode_core.py" "$BIN_DIR/serve_mode_core.py"

PLIST_SRC="$APP/Contents/Resources/$LABEL.plist"
if [[ -f "$PLIST_SRC" ]]; then
  sed "s|@APP@|$APP|" "$PLIST_SRC" > "$AGENT"
else
  cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>$APP/Contents/MacOS/ServeMode</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><false/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
fi

bootstrapped=0
for _ in 1 2 3 4 5; do
  if launchctl bootstrap "$DOMAIN" "$AGENT" 2>/dev/null; then
    bootstrapped=1
    break
  fi
  sleep 0.5
done
if [[ "$bootstrapped" -ne 1 ]]; then
  launchctl bootstrap "$DOMAIN" "$AGENT"
fi

echo ""
echo "Installed Serve Mode $TAG!"
echo "  App:    $APP (running in menu bar)"
echo "  CLI:    $BIN_DIR/serve-mode"
echo "  Router: serve-mode router start  (http://127.0.0.1:11230/v1)"
if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
  echo ""
  echo "Add ~/.local/bin to your PATH to run \`serve-mode\` directly:"
  echo "  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc && source ~/.zshrc"
fi
