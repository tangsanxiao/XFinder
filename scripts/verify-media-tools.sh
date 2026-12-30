#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/bin:/bin
unset NODE_OPTIONS NODE_PATH PYTHONPATH PYTHONHOME
cd "${1:?MediaTools directory required}"
verify_signature() {
    local tool="$1" signing
    test -e "$tool"
    codesign --verify --strict "$tool"
    if [[ "${2:-}" == --release ]]; then
        signing="$(codesign -dv --verbose=4 "$tool" 2>&1)"
        grep -Fxq 'TeamIdentifier=RZF2KD932G' <<< "$signing"
        grep -Fq 'runtime' <<< "$signing"
        grep -Fq 'Timestamp=' <<< "$signing"
    fi
}
for tool in yt-dlp node ffmpeg ffprobe; do
    test -x "$tool"
    verify_signature "$tool" "${2:-}"
done
verify_signature _internal/Python.framework "${2:-}"
if [[ "${2:-}" == --release ]]; then
    find _internal -type f \( -name '*.so' -o -name '*.dylib' \) -print0 |
        while IFS= read -r -d '' module; do
            verify_signature "$module" --release
        done
fi
test "$(./yt-dlp --ignore-config --no-plugin-dirs --version)" = 2026.12.12
test -s _internal/THIRD_PARTY_LICENSES.txt
test "$(./node -p 'process.version')" = v22.24.0
for tool in ffmpeg ffprobe; do
    version="$("./$tool" -version)"
    [[ "$version" == "$tool version 8.1.4 "* ]]
    [[ "$version" != *--enable-nonfree* && "$version" != *--enable-gpl* ]]
done
test -s FFmpeg-LGPL-2.1.txt
test -s Node-LICENSE.txt
echo "Verified embedded media tools."
