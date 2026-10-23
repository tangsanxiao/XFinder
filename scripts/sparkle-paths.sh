#!/usr/bin/env bash
# Source after SwiftPM resolution. Paths are constrained to the pinned package artifact.
SPARKLE_ARTIFACT="$ROOT_DIR/.build/artifacts/sparkle/Sparkle"
SPARKLE_FRAMEWORK="$SPARKLE_ARTIFACT/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
SPARKLE_BIN="$SPARKLE_ARTIFACT/bin"
if [[ ! -d "$SPARKLE_FRAMEWORK" ]]; then
    echo "Sparkle artifact is missing. Run swift package resolve in your normal terminal." >&2
    return 1
fi
