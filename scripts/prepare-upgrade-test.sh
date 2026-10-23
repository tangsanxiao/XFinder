#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"
VERSION="${1:?Usage: prepare-upgrade-test.sh VERSION}"
: "${XFINDER_SIGNING_IDENTITY:?Developer ID identity required}"
: "${XFINDER_NOTARY_PROFILE:?Notary profile required}"
COMMIT="$(git rev-parse HEAD)"
[[ -z "$(git status --porcelain)" ]] || { echo "Commit reviewed sources first." >&2; exit 1; }
bash scripts/verify-release.sh "$VERSION" "$COMMIT"
source scripts/sparkle-paths.sh
TAG="qa-upgrade-$VERSION-${COMMIT:0:12}"
WORK="$ROOT_DIR/dist/$TAG"
[[ ! -e "$WORK" ]] || { echo "QA directory exists: $WORK. Inspect/resume it; never overwrite evidence." >&2; exit 1; }
mkdir -p "$WORK/baseline"
ZIP="$ROOT_DIR/release/XFinder-$VERSION-macOS-arm64.zip"
ditto -x -k "$ZIP" "$WORK/candidate"
APP="$WORK/baseline/XFinder.app"
ditto "$WORK/candidate/XFinder.app" "$APP"
PLIST="$APP/Contents/Info.plist"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$PLIST")"
[[ "$BUILD" =~ ^[1-9][0-9]*$ && "$BUILD" -gt 1 ]]
plutil -replace CFBundleVersion -string "$((BUILD - 1))" "$PLIST"
plutil -replace CFBundleShortVersionString -string "0.0.0" "$PLIST"
plutil -replace SUFeedURL -string "https://github.com/tangsanxiao/XFinder/releases/download/$TAG/appcast.xml" "$PLIST"
codesign --force --options runtime --timestamp --entitlements Config/XFinder.entitlements \
    --sign "$XFINDER_SIGNING_IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/baseline-upload.zip"
xcrun notarytool submit "$WORK/baseline-upload.zip" --keychain-profile "$XFINDER_NOTARY_PROFILE" \
    --output-format json > "$WORK/submission.json"
ID="$(plutil -extract id raw "$WORK/submission.json")"
echo "QA notarization: $ID; preserve $WORK if waiting times out."
xcrun notarytool wait "$ID" --keychain-profile "$XFINDER_NOTARY_PROFILE" --timeout 30m \
    --output-format json > "$WORK/result.json"
[[ "$(plutil -extract status raw "$WORK/result.json")" == Accepted ]]
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=4 "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/XFinder-QA-baseline.zip"
SIGNATURE="$("$SPARKLE_BIN/sign_update" --account XFinder -p "$ZIP")"
swift scripts/update-manifest.swift create-qa "$WORK/candidate/XFinder.app" "$ZIP" \
    "$SIGNATURE" Config/sparkle-public-key.txt "$TAG" > "$WORK/appcast.xml"
swift scripts/update-manifest.swift verify-qa "$WORK/candidate/XFinder.app" "$ZIP" \
    "$WORK/appcast.xml" Config/sparkle-public-key.txt "$TAG"
echo "Prepared signed QA baseline and HTTPS test feed: $WORK"
echo "No assets have been uploaded. Follow docs/upgrade-acceptance.md."
