#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$ROOT_DIR/MacMirror.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Building MacMirror (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/MacMirror"
RES_BUNDLE="$(swift build -c release --show-bin-path)/MacMirror_MacMirror.bundle"

echo "Assembling MacMirror.app..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/MacMirror"
cp "$ROOT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"

if [ -d "$RES_BUNDLE" ]; then
  # SwiftPM Bundle.module checks the bundle root (next to executable or in Contents/Resources)
  cp -R "$RES_BUNDLE" "$RESOURCES_DIR/"
fi

# Ad-hoc sign so macOS remembers Screen Recording & Accessibility permissions per bundle ID
codesign --force --deep --sign - "$APP_DIR"

echo "Done! Built $APP_DIR"
