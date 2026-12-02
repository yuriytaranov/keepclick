#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CONFIG="${1:-release}"
BUILD_DIR="$ROOT_DIR/build"
APP_NAME="KeepClick"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
DMG_PATH="$BUILD_DIR/$APP_NAME.dmg"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"

echo "==> [1/5] Building $APP_NAME ($CONFIG) for Apple Silicon..."
swift build -c "$CONFIG" --arch arm64
BIN_PATH="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)"
EXECUTABLE="$BIN_PATH/$APP_NAME"

if [[ ! -f "$EXECUTABLE" ]]; then
    echo "Error: Executable not found at $EXECUTABLE" >&2
    exit 1
fi

echo "==> [2/5] Generating AppIcon assets..."
rm -rf "$ICONSET_DIR" "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

swift "$ROOT_DIR/Scripts/generate-icon.swift" "$ICONSET_DIR" "$ROOT_DIR/KeepClick/Resources/Assets.xcassets/AppIcon.appiconset"
iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "==> [3/5] Assembling $APP_NAME.app bundle..."
cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/KeepClick/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
printf "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

# Copy SwiftPM resource bundle if generated
if [[ -d "$BIN_PATH/${APP_NAME}_${APP_NAME}.bundle" ]]; then
    cp -R "$BIN_PATH/${APP_NAME}_${APP_NAME}.bundle" "$APP_BUNDLE/Contents/Resources/"
fi

echo "==> [4/5] Signing $APP_NAME.app..."
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --deep --sign "$SIGN_IDENTITY" \
    --entitlements "$ROOT_DIR/KeepClick/Resources/KeepClick.entitlements" \
    "$APP_BUNDLE"
codesign --verify --verbose=2 "$APP_BUNDLE"

echo "==> [5/5] Building $APP_NAME.dmg..."
rm -f "$DMG_PATH"
DMG_STAGING="$BUILD_DIR/dmg-staging"
rm -rf "$DMG_STAGING"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$DMG_STAGING"

echo ""
echo "Build complete:"
echo "  App: $APP_BUNDLE"
echo "  DMG: $DMG_PATH"
