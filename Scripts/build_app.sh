#!/usr/bin/env bash
set -euo pipefail

# Builds CRTApp in release mode and packages it into a native macOS CRT.app bundle
# with proper Info.plist permissions (CoreAudio Process Tap, Audio Input, Local Network).

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="CRT"
BUILD_CONFIG="${1:-release}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"

if [ ! -f "$ROOT_DIR/Vendor/link/modules/asio-standalone/asio/include/asio.hpp" ]; then
    echo "==> Fetching Ableton Link submodule..."
    git -C "$ROOT_DIR" submodule update --init --recursive
fi

echo "==> Building $APP_NAME ($BUILD_CONFIG) for Apple Silicon..."
cd "$ROOT_DIR"
swift build -c "$BUILD_CONFIG"

BIN_DIR="$(swift build -c "$BUILD_CONFIG" --show-bin-path)"
EXECUTABLE="$BIN_DIR/CRTApp"

echo "==> Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/CRTApp"
cp "$ROOT_DIR/Sources/CRTApp/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

# Copy SwiftPM resource bundles (including Metal shaders)
for bundle in "$BIN_DIR"/*.bundle; do
    if [ -d "$bundle" ]; then
        cp -R "$bundle" "$APP_BUNDLE/Contents/Resources/"
    fi
done

echo "==> Ad-hoc code signing for local macOS TCC permissions..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Done! Launch with:"
echo "    open \"$APP_BUNDLE\""
