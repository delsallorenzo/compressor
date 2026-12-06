#!/usr/bin/env bash
# Build a real .app bundle from the SwiftPM executable.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="Compressor"
APP_DIR="$ROOT/build/$APP_NAME.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RES="$CONTENTS/Resources"

echo "==> swift build -c release"
swift build -c release --arch arm64

BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)"

rm -rf "$APP_DIR"
mkdir -p "$MACOS" "$RES/bin"

cp "$BIN_PATH/$APP_NAME" "$MACOS/$APP_NAME"

# Info.plist
cp "$ROOT/Compressor/Resources/Info.plist" "$CONTENTS/Info.plist"

# App icon: compile Icon Composer .icon -> Assets.car (Liquid Glass) + AppIcon.icns (fallback)
xcrun actool "$ROOT/Compressor/Resources/AppIcon.icon" --compile "$RES" --app-icon AppIcon \
  --output-partial-info-plist "$(mktemp)" --platform macosx --minimum-deployment-target 14.0 \
  --target-device mac >/dev/null

# Bundled binaries
if [[ -d "$ROOT/Compressor/Resources/bin" ]]; then
  cp -R "$ROOT/Compressor/Resources/bin/" "$RES/bin/"
fi

# Ad-hoc sign so Gatekeeper allows local launch with right-click + Open
codesign --force --deep --sign - "$APP_DIR" || true

echo
echo "==> Built: $APP_DIR"
echo "Run:    open \"$APP_DIR\""
echo "First launch: right-click → Open (Gatekeeper)."
