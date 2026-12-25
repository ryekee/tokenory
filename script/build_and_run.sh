#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="${1:-run}"
case "$MODE" in run|--debug|--logs|--telemetry|--verify|--preview-update|--preview-update-offer) ;; *) echo 'usage: build_and_run.sh [--debug|--logs|--telemetry|--verify|--preview-update|--preview-update-offer]' >&2; exit 2 ;; esac
BUILD_DIR="$ROOT_DIR/.build"
DEFAULT_CONFIGURATION=Release
if [[ "$MODE" == --debug ]]; then DEFAULT_CONFIGURATION=Debug; fi
export TOKENORY_CONFIGURATION="${TOKENORY_CONFIGURATION:-$DEFAULT_CONFIGURATION}"
if [[ -L "$BUILD_DIR" || -L "$BUILD_DIR/trials" ]]; then
    echo "Refusing a symlinked build or trial destination: $BUILD_DIR" >&2
    exit 1
fi
mkdir -p "$BUILD_DIR"
# Serialize build and handoff. Release the lock before streaming logs or entering LLDB.
exec 9>>"$BUILD_DIR/launch-latest.lock"
/usr/bin/lockf 9
PRODUCT="$BUILD_DIR/xcode/Build/Products/$TOKENORY_CONFIGURATION/Tokenory.app"
if [[ "$TOKENORY_CONFIGURATION" == Release ]]; then
    mkdir -p "$BUILD_DIR/trials"
    (
        stage="$(mktemp -d "$BUILD_DIR/trials/.launch-XXXXXX")"
        trap 'rm -rf "$stage"' EXIT
        profile_args=(--out "$stage" --retained-builds "$BUILD_DIR")
        if [[ -n "${TOKENORY_DEVELOPER_ID_PROFILE:-}" ]]; then profile_args+=(--profile "$TOKENORY_DEVELOPER_ID_PROFILE"); fi
        identity="$(python3 "$ROOT_DIR/script/cloudkit_release_profile.py" prepare "${profile_args[@]}" \
            --identity "${TOKENORY_SIGNING_IDENTITY:-Developer ID Application: Shenzhen Hiko Technology Co., Ltd. (JQTFJ8P2T7)}")"
        "$ROOT_DIR/script/build.sh"
        ditto "$PRODUCT" "$stage/Tokenory.app"
        "$ROOT_DIR/script/sign_cloudkit_app.sh" "$stage/Tokenory.app" "$identity" "$stage"
        # After an atomic swap this path holds the previous signed app. Keep it
        # available for recovery if launch verification or QA cleanup fails.
        if ! /usr/bin/swift "$ROOT_DIR/script/launch_latest.swift" "$BUILD_DIR" "$stage/Tokenory.app" "$MODE"; then
            if [[ -d "$stage/Tokenory.app" ]]; then
                trap - EXIT
                echo "Handoff failed; retained app at $stage/Tokenory.app" >&2
            fi
            exit 1
        fi
    ) 9>&-
    APP_BUNDLE="$BUILD_DIR/trials/latest/Tokenory.app"
else
    "$ROOT_DIR/script/build.sh" 9>&-
    APP_BUNDLE="$PRODUCT"
    /usr/bin/swift "$ROOT_DIR/script/launch_latest.swift" "$BUILD_DIR" "$APP_BUNDLE" "$MODE" 9>&-
fi
exec 9>&-
case "$MODE" in
 --debug) exec lldb -- "$APP_BUNDLE/Contents/MacOS/Tokenory" --show-dashboard ;;
 --logs|--telemetry) exec /usr/bin/log stream --info --style compact --predicate 'process == "Tokenory"' ;;
esac
