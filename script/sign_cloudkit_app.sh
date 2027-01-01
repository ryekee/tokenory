#!/usr/bin/env bash
# Sign an app copy with the identity and Production profile selected by prepare.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="${1:?expected app copy}"
IDENTITY="${2:?expected matching Developer ID certificate fingerprint}"
SIGNING_TEMP="${3:?expected prepared profile directory}"
FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
# Sign nested code from the inside out so every bundled executable has our Team ID.
for component in \
    "$FRAMEWORK/Versions/B/XPCServices/Downloader.xpc" \
    "$FRAMEWORK/Versions/B/XPCServices/Installer.xpc" \
    "$FRAMEWORK/Versions/B/Autoupdate" \
    "$FRAMEWORK/Versions/B/Updater.app" \
    "$FRAMEWORK" \
    "$APP/Contents/Helpers/CodexBar_CodexBarCore.bundle" \
    "$APP/Contents/Helpers/CodexBarCLI" \
    "$APP/Contents/Helpers/tokenory"; do
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$component"
done
cp "$SIGNING_TEMP/embedded.provisionprofile" "$APP/Contents/embedded.provisionprofile"
codesign --force --options runtime --timestamp --sign "$IDENTITY" --entitlements "$SIGNING_TEMP/CloudKit.entitlements" "$APP"
codesign --verify --deep --strict "$APP"
python3 "$SCRIPT_DIR/cloudkit_release_profile.py" verify "$APP" "$SIGNING_TEMP/CloudKit.entitlements"
