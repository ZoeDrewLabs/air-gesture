#!/bin/bash
# Gera dist/Air Gesture.app e dist/AirGesture-<versão>.dmg.
#
#   ./scripts/build-app.sh                         assinatura "ad-hoc" (sem conta paga da Apple)
#   SIGN_IDENTITY="Developer ID Application: …" ./scripts/build-app.sh
#                                                  assina com Developer ID + hardened runtime
#   NOTARY_PROFILE=perfil ./scripts/build-app.sh   (com SIGN_IDENTITY) também notariza e grampeia o DMG
#                                                  (perfil criado antes com `xcrun notarytool store-credentials`)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
APP_NAME="Air Gesture"
DIST="dist"
APP="$DIST/$APP_NAME.app"
DMG="$DIST/AirGesture-$VERSION.dmg"

echo "==> Compilando (release)"
if swift build -c release --arch arm64 --arch x86_64 >/dev/null 2>&1; then
    BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/AirGesture"
    echo "    binário universal (Apple Silicon + Intel)"
else
    swift build -c release
    BIN="$(swift build -c release --show-bin-path)/AirGesture"
    echo "    binário só para $(uname -m) (o universal não compilou nesta máquina)"
fi

echo "==> Ícone"
[ -f Resources/AppIcon.icns ] || swift scripts/make-icon.swift "$PWD"

echo "==> Montando $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AirGesture"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "==> Assinando"
if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --options runtime --timestamp --entitlements Resources/AirGesture.entitlements \
        --sign "$SIGN_IDENTITY" "$APP"
else
    codesign --force --sign - "$APP"
    echo "    ad-hoc (sem Developer ID): no outro Mac, abrir com botão direito › Abrir na primeira vez"
fi
codesign --verify --strict "$APP"

echo "==> DMG"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Aplicativos"
cp scripts/LEIA-ME-DMG.txt "$STAGE/LEIA-ME.txt"
rm -f "$DMG"
hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        echo "==> Notarizando"
        xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$DMG"
    fi
fi

echo
echo "Pronto:"
echo "  $APP"
echo "  $DMG ($(du -h "$DMG" | cut -f1))"
