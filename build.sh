#!/bin/bash
# Hover Mouse derleme betiği (Xcode gerekmez, Command Line Tools yeterli).
#
#   ./build.sh            → derler: build/Hover Mouse.app
#   ./build.sh install    → derler, /Applications'a kurar, açık olanı kapatıp yeniden açar
#   ./build.sh run        → install ile aynı
#   ./build.sh probe      → derler, imlecin altındaki pencereyi yazdırır
#
# İmza: "Hover Mouse Local Signing" sertifikası varsa onunla imzalar (izin derlemeler arasında korunur),
# yoksa geçici (ad-hoc) imza kullanır. Sertifika için: ./scripts/create-signing-cert.sh
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Hover Mouse.app"
BIN="$APP/Contents/MacOS/HoverMouse"
INSTALLED="/Applications/Hover Mouse.app"
CERT_NAME="Hover Mouse Local Signing"
SWIFTC="${SWIFTC:-swiftc}"
SDKROOT="${SDKROOT:-$(xcrun --show-sdk-path 2>/dev/null || echo /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)}"

if [[ -z "${SIGN_ID:-}" ]]; then
  if security find-identity -p codesigning 2>/dev/null | grep -q "$CERT_NAME"; then
    SIGN_ID="$CERT_NAME"
  else
    SIGN_ID="-"
    echo "Uyarı: kalıcı sertifika yok, geçici imza kullanılıyor (izin her derlemede sıfırlanır)."
  fi
fi

mkdir -p build/module-cache "$APP/Contents/MacOS" "$APP/Contents/Resources"
"$SWIFTC" -O -swift-version 5 \
  -sdk "$SDKROOT" -target arm64-apple-macos14.0 \
  -module-cache-path build/module-cache \
  Sources/*.swift -o "$BIN"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
codesign --force --sign "$SIGN_ID" "$APP"
echo "Derlendi ve imzalandı ($SIGN_ID): $APP"

case "${1:-}" in
  install|run)
    pkill -x HoverMouse 2>/dev/null || true
    pkill -x HoverFocus 2>/dev/null || true   # eski isimli prototip
    sleep 0.3
    rm -rf "$INSTALLED"
    ditto "$APP" "$INSTALLED"
    # Finder/Dock eski simgeyi önbellekte tutmasın: uygulamayı sisteme yeniden tanıt.
    touch "$INSTALLED"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALLED" 2>/dev/null || true
    open "$INSTALLED"
    echo "Kuruldu ve açıldı: $INSTALLED"
    echo "Günlük: ~/Library/Logs/HoverMouse.log"
    ;;
  probe)
    "$BIN" --probe "${@:2}"
    ;;
esac
