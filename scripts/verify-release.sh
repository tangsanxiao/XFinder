#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?Usage: verify-release.sh VERSION COMMIT [ASSET_DIRECTORY]}"
COMMIT="${2:?Expected source commit required}"
ASSETS="${3:-$ROOT_DIR/release}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
ZIP="XFinder-$VERSION-macOS-arm64.zip"
(cd "$ASSETS" && shasum -a 256 -c "$ZIP.sha256")
WORK="$(mktemp -d "${TMPDIR:-/tmp}/xfinder-verify.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
ditto -x -k "$ASSETS/$ZIP" "$WORK"
APP="$WORK/XFinder.app"
PLIST="$APP/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST")" == "$VERSION" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print XFINDERSourceCommit' "$PLIST")" == "$COMMIT" ]]
[[ "$(lipo -archs "$APP/Contents/MacOS/XFinder")" == arm64 ]]
LINKS="$(otool -L "$APP/Contents/MacOS/XFinder")"
LOADS="$(otool -l "$APP/Contents/MacOS/XFinder")"
[[ "$LINKS" == *'@rpath/Sparkle.framework/'* ]] || { echo "Missing embedded Sparkle link." >&2; exit 1; }
[[ "$LINKS$LOADS" != *'/.build/'* ]] || { echo "Binary still references a development build path." >&2; exit 1; }
[[ -x "$APP/Contents/Frameworks/Sparkle.framework/Sparkle" ]]
codesign --verify --deep --strict --verbose=2 "$APP"
SIGNING="$(codesign -dv --verbose=4 "$APP" 2>&1)"
grep -Fx 'TeamIdentifier=RZF2KD932G' <<< "$SIGNING"
grep -F 'runtime' <<< "$SIGNING"
grep -F 'Timestamp=' <<< "$SIGNING"
codesign -d --xml --entitlements - "$APP" > "$WORK/entitlements.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print com.apple.security.automation.apple-events' "$WORK/entitlements.plist")" == true ]]
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=4 "$APP"
bash "$ROOT_DIR/scripts/verify-media-tools.sh" "$APP/Contents/Resources/MediaTools" --release
if ruby -e 'exit((ARGV.first.split(".").map(&:to_i) <=> [0,8,5]) >= 0)' "$VERSION"; then
    CLI="$APP/Contents/Resources/xfinder"
    [[ -x "$CLI" ]]
    cmp "$ROOT_DIR/scripts/xfinder" "$CLI"
    PATH=/usr/bin:/bin "$CLI" media doctor | ruby -rjson -e '
      r = JSON.parse(STDIN.read)
      abort("Invalid XFinder CLI toolchain") unless r["event"] == "doctor" && %w[bundled ffmpeg node].all? { |k| r[k] == true }
    '
fi
swift "$ROOT_DIR/scripts/update-manifest.swift" verify "$APP" "$ASSETS/$ZIP" "$ASSETS/appcast.xml" \
    "$ROOT_DIR/Config/sparkle-public-key.txt"
echo "Verified $VERSION from $COMMIT"
