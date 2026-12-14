#!/bin/bash
# Hover Mouse derleme betiği (Xcode gerekmez, Command Line Tools yeterli).
#
#   ./build.sh            → derler: ~/Library/Caches/HoverMouse/build/Hover Mouse.app
#   ./build.sh install    → derler, /Applications'a kurar, açık olanı kapatıp yeniden açar
#   ./build.sh run        → install ile aynı
#   ./build.sh probe      → derler, imlecin altındaki pencereyi yazdırır
#   ./build.sh release    → derler, zip + SHA-256 özetini GitHub'da yeni sürüm olarak yayınlar
#                           (önce Resources/Info.plist'teki sürümü artır; main dalında, temiz çalışma
#                           ağacıyla çalıştır; kalıcı sertifika gerekir)
#
# İmza: "Hover Mouse Local Signing" sertifikası varsa onunla imzalar (izin derlemeler arasında korunur),
# yoksa geçici (ad-hoc) imza kullanır. Sertifika için: ./scripts/create-signing-cert.sh
set -euo pipefail
cd "$(dirname "$0")"

# Derleme çıktısı iCloud Drive dışında tutulur: proje Belgeler'de (iCloud ile eşitleniyor) ve
# iCloud paketlere sürekli Finder öznitelikleri ekliyor; codesign bunlarla imzalamıyor
# ("resource fork, Finder information, or similar detritus not allowed").
BUILD_DIR="${BUILD_DIR:-$HOME/Library/Caches/HoverMouse/build}"
APP="$BUILD_DIR/Hover Mouse.app"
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

# Sürüm yayını: ucuz denetimler derlemeden önce.
if [[ "${1:-}" == release ]]; then
  VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
  TAG="v$VERSION"
  if [[ "$SIGN_ID" == "-" ]]; then
    echo "Hata: sürüm geçici imzayla yayınlanamaz (güncellemeyi kuranların izni bozulur)." >&2; exit 1
  fi
  if [[ "$(git rev-parse --abbrev-ref HEAD)" != "main" ]]; then
    echo "Hata: sürümler main dalından yayınlanır." >&2; exit 1
  fi
  if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "Hata: commit'lenmemiş değişiklik var." >&2; exit 1
  fi
  if gh release view "$TAG" >/dev/null 2>&1; then
    echo "Hata: $TAG zaten yayınlanmış. Resources/Info.plist'te sürümü artır." >&2; exit 1
  fi
fi

mkdir -p "$BUILD_DIR/module-cache" "$APP/Contents/MacOS" "$APP/Contents/Resources"
"$SWIFTC" -O -swift-version 5 \
  -sdk "$SDKROOT" -target arm64-apple-macos14.0 \
  -module-cache-path "$BUILD_DIR/module-cache" \
  Sources/*.swift -o "$BIN"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
xattr -cr "$APP"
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
  release)
    ZIP_NAME="Hover-Mouse-$VERSION.zip"
    rm -f "$BUILD_DIR/$ZIP_NAME" "$BUILD_DIR/$ZIP_NAME.sha256"
    ditto -c -k --keepParent "$APP" "$BUILD_DIR/$ZIP_NAME"
    (cd "$BUILD_DIR" && shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256")
    git push origin main
    gh release create "$TAG" "$BUILD_DIR/$ZIP_NAME" "$BUILD_DIR/$ZIP_NAME.sha256" \
      --target "$(git rev-parse HEAD)" --title "Hover Mouse $VERSION" --generate-notes
    echo "Yayınlandı: $TAG"
    ;;
esac
