#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"
swift package resolve
source "$ROOT_DIR/scripts/sparkle-paths.sh"
"$SPARKLE_BIN/generate_keys" --account XFinder
PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" --account XFinder -p)"
[[ "$PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] || { echo "Invalid public key returned." >&2; exit 1; }
KEY_FILE="$ROOT_DIR/Config/sparkle-public-key.txt"
if [[ -s "$KEY_FILE" ]]; then
    [[ "$(tr -d '\r\n' < "$KEY_FILE")" == "$PUBLIC_KEY" ]] || {
        echo "Existing public key differs. Stop: key rotation requires a migration plan." >&2
        exit 1
    }
else
    printf '%s\n' "$PUBLIC_KEY" > "$KEY_FILE"
fi
echo "Public key saved to Config/sparkle-public-key.txt. Private key remains in Keychain (account XFinder)."
