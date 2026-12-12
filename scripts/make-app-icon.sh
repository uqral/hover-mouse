#!/bin/bash
# Bir logo PNG'sinden uygulama simgesi (Resources/AppIcon.icns) üretir.
#   ./scripts/make-app-icon.sh [logo.png]     (varsayılan: branding/icon-5-glass.png)
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="${1:-branding/icon-5-glass.png}"
SWIFTC="${SWIFTC:-swiftc}"
SDKROOT="${SDKROOT:-$(xcrun --show-sdk-path 2>/dev/null || echo /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)}"

mkdir -p build/module-cache build/icon
"$SWIFTC" -O -sdk "$SDKROOT" -module-cache-path build/module-cache tools/make-icon.swift -o build/make-icon

ICONSET="build/icon/AppIcon.iconset"
rm -rf "$ICONSET"
build/make-icon "$SRC" branding/app-icon-1024.png "$ICONSET"
iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
echo "Simge hazır: Resources/AppIcon.icns (kaynak: $SRC)"
