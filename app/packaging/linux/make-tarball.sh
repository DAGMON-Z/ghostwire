#!/usr/bin/env bash
# Builds the universal Linux package: ghostwire-linux-x86_64.tar.gz
#   bash make-tarball.sh <app binary> <engine binary> <output dir>
set -euo pipefail
APP="$1"; CORE="$2"; OUT="$3"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STAGE="$(mktemp -d)/ghostwire"
mkdir -p "$STAGE" "$OUT"
install -m 755 "$APP" "$STAGE/ghostwire"
install -m 755 "$CORE" "$STAGE/ghostwire-core"
install -m 755 "$HERE/install.sh" "$STAGE/install.sh"
install -m 644 "$HERE/ghostwire.desktop" "$STAGE/ghostwire.desktop"
install -m 644 "$HERE/../../src-tauri/icons/128x128@2x.png" "$STAGE/ghostwire.png"
[[ -n "${GHOSTWIRE_ACCESS_URL:-}" ]] && echo "$GHOSTWIRE_ACCESS_URL" > "$STAGE/access-url.txt"
tar -C "$(dirname "$STAGE")" -czf "$OUT/ghostwire-linux-x86_64.tar.gz" ghostwire
echo "built $OUT/ghostwire-linux-x86_64.tar.gz"
