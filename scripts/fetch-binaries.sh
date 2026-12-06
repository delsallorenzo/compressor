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
# Static GPL builds from osxexperts (arm64 + x86_64)
if [[ "$ARCH" == "arm64" ]]; then
  FFMPEG_URL="https://www.osxexperts.net/ffmpeg7arm.zip"
  FFPROBE_URL="https://www.osxexperts.net/ffprobe7arm.zip"
else
  FFMPEG_URL="https://www.osxexperts.net/ffmpeg7intel.zip"
  FFPROBE_URL="https://www.osxexperts.net/ffprobe7intel.zip"
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

dl "$FFMPEG_URL"  "$TMP/ffmpeg.zip"
dl "$FFPROBE_URL" "$TMP/ffprobe.zip"
unzip -o "$TMP/ffmpeg.zip"  -d "$TMP" >/dev/null
unzip -o "$TMP/ffprobe.zip" -d "$TMP" >/dev/null
mv "$TMP/ffmpeg"  "$BIN_DIR/ffmpeg"
mv "$TMP/ffprobe" "$BIN_DIR/ffprobe"
chmod +x "$BIN_DIR/ffmpeg" "$BIN_DIR/ffprobe"

# ---- gifski ----
# https://gif.ski/  - released as Mac binary in tarball
GIFSKI_URL="https://gif.ski/gifski-1.32.0.tar.xz"
dl "$GIFSKI_URL" "$TMP/gifski.tar.xz"
mkdir -p "$TMP/gifski"
tar -xJf "$TMP/gifski.tar.xz" -C "$TMP/gifski"
# Tarball layout: gifski-<v>/mac/gifski
GIFSKI_BIN="$(find "$TMP/gifski" -type f -name gifski | head -n1)"
cp "$GIFSKI_BIN" "$BIN_DIR/gifski"
chmod +x "$BIN_DIR/gifski"

# ---- pngquant ----
# Build via Homebrew if present, else skip with warning
if have brew; then
  brew install --quiet pngquant >/dev/null
  cp "$(brew --prefix pngquant)/bin/pngquant" "$BIN_DIR/pngquant"
  chmod +x "$BIN_DIR/pngquant"
else
  echo "  !! Homebrew not found — skipping pngquant. Install: brew install pngquant"
fi

# ---- mozjpeg cjpeg ----
if have brew; then
  brew install --quiet mozjpeg >/dev/null || true
  if [[ -x "$(brew --prefix mozjpeg 2>/dev/null)/bin/cjpeg" ]]; then
    cp "$(brew --prefix mozjpeg)/bin/cjpeg" "$BIN_DIR/cjpeg"
    chmod +x "$BIN_DIR/cjpeg"
  fi
else
  echo "  !! Homebrew not found — skipping mozjpeg. Install: brew install mozjpeg"
fi

# ---- ghostscript (gs) for PDF compression ----
if have brew; then
  brew install --quiet ghostscript >/dev/null || true
  if [[ -x "$(brew --prefix ghostscript 2>/dev/null)/bin/gs" ]]; then
    cp "$(brew --prefix ghostscript)/bin/gs" "$BIN_DIR/gs"
    chmod +x "$BIN_DIR/gs"
  fi
else
  echo "  !! Homebrew not found — skipping ghostscript. Install: brew install ghostscript"
fi

echo
echo "==> Done. Bundled binaries:"
ls -lh "$BIN_DIR"
echo
echo "Note: macOS may quarantine downloaded binaries. To clear:"
echo "  xattr -dr com.apple.quarantine \"$BIN_DIR\""
