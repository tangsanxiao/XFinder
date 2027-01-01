#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="XFinder"
APP_DIR="$ROOT_DIR/dist/$APP_NAME.app"
if [[ $# == 1 && ( "${1:-}" == --development || "${1:-}" == --development-isolated ) ]]; then
    [[ -z "${XFINDER_SIGNING_IDENTITY:-}" ]] || { echo "Development output must not use a release identity." >&2; exit 1; }
    APP_DIR="$ROOT_DIR/dist/development/$APP_NAME.app"
    if [[ "$1" == --development-isolated ]]; then
        mkdir -p "$ROOT_DIR/dist"
        PREVIEW="$(mktemp -d "$ROOT_DIR/dist/preview.XXXXXXXX")"
        APP_DIR="$PREVIEW/$APP_NAME.app"
    fi
elif [[ $# != 0 ]]; then
    echo "Usage: build-app.sh [--development | --development-isolated]" >&2
    exit 1
fi
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

cd "$ROOT_DIR"

# NOTE: `set -e` + pipefail aborts the whole script on a non-zero git exit.
# `git describe --exact-match` exits 128 when HEAD has no tag (the normal case
# between releases), so every git call below MUST end in `|| true`, or the app
# never gets packaged and dist silently keeps a stale binary.
VERSION="${XFINDER_VERSION:-}"
if [[ -z "$VERSION" ]]; then
    VERSION="$(git describe --tags --exact-match 2>/dev/null | sed 's/^v//' || true)"
fi
if [[ -z "$VERSION" ]]; then
    VERSION="$(git describe --tags --always --dirty 2>/dev/null | sed 's/^v//' || true)"
fi
if [[ -z "$VERSION" ]]; then
    VERSION="0.1.0-dev"
fi
BUILD_NUMBER="${XFINDER_BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || true)}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SOURCE_COMMIT="$(git rev-parse HEAD 2>/dev/null || true)"
[[ "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo "Build number must be a positive integer." >&2; exit 1; }

UPDATE_KEY=""
if [[ -n "${XFINDER_SIGNING_IDENTITY:-}" ]]; then
    : "${XFINDER_BUILD_NUMBER:?Set a monotonically increasing release build number}"
    UPDATE_KEY="$(tr -d '\r\n' < "$ROOT_DIR/Config/sparkle-public-key.txt")"
    [[ "$UPDATE_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] || { echo "Invalid Sparkle public key." >&2; exit 1; }
fi

BUILD_ARGS=(-c release)
# Some managed hosts cannot nest SwiftPM's manifest sandbox inside the host sandbox.
if [[ "${XFINDER_SWIFTPM_DISABLE_SANDBOX:-0}" == 1 ]]; then
    BUILD_ARGS+=(--disable-sandbox)
fi
swift build "${BUILD_ARGS[@]}"
source "$ROOT_DIR/scripts/sparkle-paths.sh"

rm -rf "$APP_DIR"
if [[ "${1:-}" != --development-isolated ]]; then rm -rf "$ROOT_DIR/dist/FinderHub.app"; fi
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
mkdir -p "$CONTENTS_DIR/Frameworks"
ditto "$SPARKLE_FRAMEWORK" "$CONTENTS_DIR/Frameworks/Sparkle.framework"

cp ".build/release/$APP_NAME" "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Assets/XFinder.icns" "$RESOURCES_DIR/XFinder.icns"
# Bundled so the in-app "What's New" panel can show it.
cp "$ROOT_DIR/CHANGELOG.md" "$RESOURCES_DIR/CHANGELOG.md"
install -m 755 "$ROOT_DIR/scripts/xfinder" "$RESOURCES_DIR/xfinder"
cp "$ROOT_DIR/THIRD_PARTY_NOTICES.md" "$RESOURCES_DIR/THIRD_PARTY_NOTICES.md"
cp -R "$ROOT_DIR/ThirdPartyLicenses" "$RESOURCES_DIR/ThirdPartyLicenses"
bash "$ROOT_DIR/scripts/bundle-media-tools.sh" "$RESOURCES_DIR/MediaTools"

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>XFinder</string>
    <key>CFBundleIdentifier</key>
    <string>local.xfinder.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>XFinder</string>
    <key>CFBundleIconFile</key>
    <string>XFinder</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>XFinder controls Finder to import open Finder windows as panes for your workspaces.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>XFinder needs access to your Desktop to list and manage files in panes that open it.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>XFinder needs access to your Documents to list and manage files in panes that open it.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>XFinder needs access to your Downloads to list and manage files in panes that open it.</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>XFinder needs access to removable volumes to browse files stored on them.</string>
    <key>NSNetworkVolumesUsageDescription</key>
    <string>XFinder needs access to network volumes to browse files stored on them.</string>
</dict>
</plist>
PLIST

plutil -insert SUFeedURL -string 'https://github.com/tangsanxiao/XFinder/releases/latest/download/appcast.xml' "$CONTENTS_DIR/Info.plist"
plutil -insert SUPublicEDKey -string "$UPDATE_KEY" "$CONTENTS_DIR/Info.plist"
plutil -insert SUAutomaticallyUpdate -bool NO "$CONTENTS_DIR/Info.plist"
plutil -insert SUEnableSystemProfiling -bool NO "$CONTENTS_DIR/Info.plist"
plutil -insert SUScheduledCheckInterval -integer 86400 "$CONTENTS_DIR/Info.plist"
plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$CONTENTS_DIR/Info.plist"
plutil -insert XFINDERUpdatesEnabled -bool NO "$CONTENTS_DIR/Info.plist"
plutil -insert XFINDERSourceCommit -string "$SOURCE_COMMIT" "$CONTENTS_DIR/Info.plist"

# Preserve Sparkle's symlinks and helper entitlements; sign nested code before its container.
FRAMEWORK="$CONTENTS_DIR/Frameworks/Sparkle.framework"
if [[ -n "${XFINDER_SIGNING_IDENTITY:-}" ]]; then
    plutil -replace XFINDERUpdatesEnabled -bool YES "$CONTENTS_DIR/Info.plist"
    for service in "$FRAMEWORK"/Versions/B/XPCServices/*.xpc; do
        codesign --force --options runtime --timestamp --preserve-metadata=entitlements \
            --sign "$XFINDER_SIGNING_IDENTITY" "$service"
    done
    codesign --force --options runtime --timestamp --sign "$XFINDER_SIGNING_IDENTITY" "$FRAMEWORK/Versions/B/Autoupdate"
    codesign --force --options runtime --timestamp --sign "$XFINDER_SIGNING_IDENTITY" "$FRAMEWORK/Versions/B/Updater.app"
    codesign --force --options runtime --timestamp --sign "$XFINDER_SIGNING_IDENTITY" "$FRAMEWORK"
else
    # Development/CI packages never contact the update feed.
    plutil -insert SUEnableAutomaticChecks -bool NO "$CONTENTS_DIR/Info.plist"
fi

# Ad-hoc sign so macOS will grant Apple Events automation (Import Finder
# Windows) and per-folder privacy access. An UNSIGNED app cannot be granted
# automation permission, so Finder import silently fails without this.
if [[ -n "${XFINDER_SIGNING_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp \
        --entitlements "$ROOT_DIR/Config/XFinder.entitlements" \
        --sign "$XFINDER_SIGNING_IDENTITY" "$APP_DIR"
else
    codesign --force --deep --sign - "$APP_DIR"
fi

codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "Built $APP_DIR"
