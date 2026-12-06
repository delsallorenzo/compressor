#!/usr/bin/env bash
# Fetch compression binaries into Compressor/Resources/bin/
# Targets Apple Silicon (arm64). Edit URLs for Intel if needed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN_DIR="$ROOT/Compressor/Resources/bin"
mkdir -p "$BIN_DIR"

ARCH="$(uname -m)"  # arm64 or x86_64

echo "==> Target arch: $ARCH"
echo "==> Output: $BIN_DIR"

have() { command -v "$1" >/dev/null 2>&1; }

dl() {
  local url="$1" dst="$2"
  echo "  ↓ $url"
  curl -fL --retry 3 -o "$dst" "$url"
}

# ---- ffmpeg / ffprobe ----
# Static GPL builds by Martin Riedl (https://ffmpeg.martin-riedl.de), no dylib deps.
FF_ARCH="$([[ "$ARCH" == "arm64" ]] && echo arm64 || echo amd64)"
FF_BASE="https://ffmpeg.martin-riedl.de/redirect/latest/macos/$FF_ARCH/release"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

for tool in ffmpeg ffprobe; do
  dl "$FF_BASE/$tool.zip" "$TMP/$tool.zip"
  unzip -o "$TMP/$tool.zip" -d "$TMP" >/dev/null
  mv "$TMP/$tool" "$BIN_DIR/$tool"
  chmod +x "$BIN_DIR/$tool"
done

# ---- gifski ----
# Universal mac binary from GitHub releases (tarball also has linux/, take mac/)
GIFSKI_VERSION="1.34.0"
dl "https://github.com/ImageOptim/gifski/releases/download/$GIFSKI_VERSION/gifski-$GIFSKI_VERSION.tar.xz" "$TMP/gifski.tar.xz"
mkdir -p "$TMP/gifski"
tar -xJf "$TMP/gifski.tar.xz" -C "$TMP/gifski"
lipo -thin "$ARCH" "$TMP/gifski/mac/gifski" -output "$BIN_DIR/gifski" # app is single-arch
chmod +x "$BIN_DIR/gifski"

# pngquant / mozjpeg / ghostscript are NOT bundled: Homebrew builds link
# /opt/homebrew dylibs and break on Macs without Homebrew. The app finds them in
# /opt/homebrew/bin at runtime if installed (brew install pngquant mozjpeg ghostscript)
# and otherwise falls back to native ImageIO / Quartz.

echo
echo "==> Done. Bundled binaries:"
ls -lh "$BIN_DIR"
echo
echo "Note: macOS may quarantine downloaded binaries. To clear:"
echo "  xattr -dr com.apple.quarantine \"$BIN_DIR\""
