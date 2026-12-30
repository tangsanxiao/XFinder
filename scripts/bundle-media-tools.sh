#!/usr/bin/env bash
# Pinned standalone processes. Nothing is installed on the user's PATH.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="$ROOT/.build/media-deps"
OUT="${1:?Resources/MediaTools directory required}"
[[ "$(uname -m)" == arm64 ]] || { echo "Media tools require an Apple Silicon build host." >&2; exit 1; }
mkdir -p "$CACHE" "$OUT"
cd "$CACHE"
fetch() {
    local name="$1" hash="$2" url="$3"
    if [[ ! -f "$name" ]]; then
        curl --fail --silent --show-error --location --proto '=https' --retry 3 \
            --connect-timeout 30 --max-time 3600 --continue-at - "$url" -o "$name.part"
        if ! printf '%s  %s\n' "$hash" "$name.part" | shasum -a 256 -c -; then
            mv "$name.part" "$name.invalid"
            exit 1
        fi
        mv "$name.part" "$name"
    fi
    printf '%s  %s\n' "$hash" "$name" | shasum -a 256 -c -
}

fetch ffmpeg-8.1.4.tar.xz 8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac \
    https://ffmpeg.org/releases/ffmpeg-8.1.4.tar.xz
fetch node-v22.24.0-darwin-arm64.tar.xz f9ae3f7a1f6b2824904a30a5c9bb0b9cd9ef0d8fbc1f1c9545adaa5bc8f071b8 \
    https://nodejs.org/dist/v22.24.0/node-v22.24.0-darwin-arm64.tar.xz
fetch yt-dlp_macos-2026.12.12.zip 29148ce37b511c90c7df1972b0c42746b20eef22dfc307224a1364ca3b5e1991 \
    https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp_macos.zip
ditto -x -k yt-dlp_macos-2026.12.12.zip "$OUT"
mv "$OUT/yt-dlp_macos" "$OUT/yt-dlp"
# The upstream ZIP dereferences framework symlinks. Restore the versioned
# layout before signing; reject any duplicate that differs from the original.
(
    cd "$OUT/_internal"
    framework=Python.framework
    canonical="$framework/Versions/3.15"
    cmp Python "$canonical/Python"
    cmp "$framework/Python" "$canonical/Python"
    diff -qr "$framework/Resources" "$canonical/Resources"
    diff -qr "$framework/Versions/Current" "$canonical"
    rm Python "$framework/Python"
    rm -r "$framework/Resources" "$framework/Versions/Current"
    ln -s 3.15 "$framework/Versions/Current"
    ln -s Versions/Current/Python "$framework/Python"
    ln -s Versions/Current/Resources "$framework/Resources"
    ln -s Python.framework/Python Python
)

# Include the exact corresponding FFmpeg source and build recipe with each copy.
recipe="$ROOT/scripts/build-media-ffmpeg.sh"
key="$(shasum -a 256 "$recipe" ffmpeg-8.1.4.tar.xz | cut -d' ' -f1 | shasum -a 256 | cut -d' ' -f1)"
ff="$CACHE/ff-$key"
if [[ ! -f "$ff/checksums" ]]; then
    bash "$recipe" "$CACHE/ffmpeg-8.1.4.tar.xz" "$ff"
    (cd "$ff" && shasum -a 256 ffmpeg ffprobe > checksums)
fi
(cd "$ff" && shasum -a 256 -c checksums)
cp "$ff/ffmpeg" "$ff/ffprobe" "$ff/FFmpeg-LGPL-2.1.txt" "$recipe" ffmpeg-8.1.4.tar.xz "$OUT/"
tar -xf node-v22.24.0-darwin-arm64.tar.xz -C "$OUT" --strip-components 1 \
    node-v22.24.0-darwin-arm64/bin/node node-v22.24.0-darwin-arm64/LICENSE
mv "$OUT/LICENSE" "$OUT/Node-LICENSE.txt"
mv "$OUT/bin/node" "$OUT/node"
rmdir "$OUT/bin"
cd "$OUT"
chmod 755 ffmpeg ffprobe node yt-dlp
# Sign independent modules concurrently, then the enclosing framework and executables.
sign=(codesign --force --sign -)
if [[ -n "${XFINDER_SIGNING_IDENTITY:-}" ]]; then
    sign=(codesign --force --options runtime --timestamp --sign "$XFINDER_SIGNING_IDENTITY")
fi
find _internal -type f \( -name '*.so' -o -name '*.dylib' \) -print0 |
    xargs -0 -P 4 -n 1 "${sign[@]}"
"${sign[@]}" _internal/Python.framework
"${sign[@]}" yt-dlp
"${sign[@]}" ffmpeg
"${sign[@]}" ffprobe
"${sign[@]}" --entitlements "$ROOT/Config/MediaNode.entitlements" node
PATH=/usr/bin:/bin bash "$ROOT/scripts/verify-media-tools.sh" "$OUT"
