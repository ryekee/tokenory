#!/usr/bin/env bash
# Build a Blueprint & Dot Grid macOS .dmg installer for a signed Tokenory.app.
# Usage: build_dmg.sh <Tokenory.app> <output.dmg> [--unsigned]
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${1:?usage: build_dmg.sh <Tokenory.app> <output.dmg> [--unsigned]}"
DMG="${2:?usage: build_dmg.sh <Tokenory.app> <output.dmg> [--unsigned]}"
UNSIGNED=0
if [[ "${3:-}" == "--unsigned" ]]; then
    UNSIGNED=1
fi
IDENTITY="${TOKENORY_SIGNING_IDENTITY:-Developer ID Application: Shenzhen Hiko Technology Co., Ltd. (JQTFJ8P2T7)}"
[[ -d "$APP" ]] || { echo "App bundle not found: $APP" >&2; exit 1; }
[[ ! -e "$DMG" ]] || { echo "Output already exists: $DMG" >&2; exit 1; }
if [[ "$UNSIGNED" == 0 ]]; then
    codesign --verify --deep --strict "$APP"
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
mkdir -p "$(dirname "$DMG")"
WORK="$(mktemp -d "${DMG%.dmg}.work.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

SRC="$WORK/src"
mkdir -p "$SRC"
ditto "$APP" "$SRC/Tokenory.app"

/usr/bin/swift -module-cache-path /tmp/swift-module-cache \
    "$ROOT_DIR/script/dmg_background.swift" "$WORK/bg.png" --version "$VERSION"
/usr/bin/tiffutil -cathidpicheck "$WORK/bg.png" "$WORK/bg@2x.png" -out "$WORK/bg.tiff"

VOLICON_ARGS=()
if [[ -f "$SRC/Tokenory.app/Contents/Resources/AppIcon.icns" ]]; then
    VOLICON_ARGS=(--volicon "$SRC/Tokenory.app/Contents/Resources/AppIcon.icns")
fi

create-dmg \
    --volname "Tokenory $VERSION" \
    "${VOLICON_ARGS[@]}" \
    --background "$WORK/bg.tiff" \
    --window-pos 200 120 \
    --window-size 600 380 \
    --icon-size 104 \
    --text-size 13 \
    --icon "Tokenory.app" 168 148 \
    --hide-extension "Tokenory.app" \
    --app-drop-link 432 148 \
    --no-internet-enable \
    "$DMG" "$SRC"

if [[ "$UNSIGNED" == 0 ]]; then
    codesign --timestamp --sign "$IDENTITY" "$DMG"
    codesign --verify --strict "$DMG"
fi
printf 'Built DMG: %s\n' "$DMG"
