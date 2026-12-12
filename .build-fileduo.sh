#!/bin/bash
set -euo pipefail
echo "FileDuo 3.1 – Universal DMG Builder"
cd "$(dirname "$0")"
: "${FILEDUO_OUTPUT_DIR:?Use the root DMG-erstellen.command}"
[[ $(uname -s) == Darwin ]] || { echo 'macOS erforderlich'; exit 1; }
# Prefer the full Xcode installation; do not modify global xcode-select settings.
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
/usr/bin/xcrun --find swiftc >/dev/null 2>&1 || { echo 'Bitte vollständiges Xcode installieren und einmal öffnen.'; exit 1; }
echo "Developer: ${DEVELOPER_DIR:-$(/usr/bin/xcode-select -p)}"
unset SDKROOT

SIGN_IDENTITY=${SIGN_IDENTITY:--}
NOTARY_PROFILE=${NOTARY_PROFILE:-}
if [[ -n "$NOTARY_PROFILE" && "$SIGN_IDENTITY" == '-' ]]; then echo 'Notarisierung benötigt Developer ID Application.'; exit 1; fi
BUILD=$(mktemp -d "${TMPDIR:-/tmp}/fileduo-dmg.XXXXXX")
MOUNT=""
cleanup() {
  if [[ -n "$MOUNT" ]]; then
    /usr/sbin/diskutil eject "$MOUNT" >/dev/null 2>&1 || { echo "Image noch eingebunden: $MOUNT; temporäre Dateien bleiben erhalten." >&2; return; }
  fi
  rm -rf "$BUILD"
}
trap cleanup EXIT
STAGE="$BUILD/stage"
APP="$STAGE/FileDuo.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
SDK=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)
echo "SDK: $SDK"
/usr/bin/xcrun --sdk macosx swiftc --version
cat > "$BUILD/Probe.swift" <<'SWIFT'
import SwiftUI
struct Probe: View {
    @State private var count = 0
    var body: some View { Button("Test") { count += 1 } }
}
SWIFT
SOURCES=("$PWD"/Quellcode/{Application,FileTransfer,FileExplorer,SharedCore,SharedUI,CardCopy}/*.swift)
SDK_VERSION=$(/usr/bin/xcrun --sdk macosx --show-sdk-version)
GLASS_FLAGS=()
if [[ "${SDK_VERSION%%.*}" -ge 26 ]]; then GLASS_FLAGS=(-D CARD_COPY_GLASS); fi
for ARCH in arm64 x86_64; do
  echo "SwiftUI-Prüfung: $ARCH"
  /usr/bin/xcrun --sdk macosx swiftc -sdk "$SDK" -swift-version 5 -target "$ARCH-apple-macos13.0" -typecheck "$BUILD/Probe.swift" || { echo 'SwiftUI-Makroprüfung fehlgeschlagen. Vollständiges Xcode und dessen Toolchain prüfen.' >&2; exit 1; }
  echo "Kompiliere CardCopyKit und FileDuo $ARCH ..."
  MOD="$BUILD/module-$ARCH"
  mkdir -p "$MOD"
  /usr/bin/xcrun --sdk macosx swiftc -sdk "$SDK" -swift-version 5 -parse-as-library -O -target "$ARCH-apple-macos13.0" ${GLASS_FLAGS[@]+"${GLASS_FLAGS[@]}"} -module-name CardCopyKit -emit-module -emit-module-path "$MOD/CardCopyKit.swiftmodule" -emit-library -static CardCopyKit/Sources/*.swift -o "$MOD/libCardCopyKit.a"
  /usr/bin/xcrun --sdk macosx swiftc -sdk "$SDK" -swift-version 5 -parse-as-library -O -target "$ARCH-apple-macos13.0" -I "$MOD" -L "$MOD" -lCardCopyKit -lsqlite3 -framework SwiftUI -framework QuickLook -framework QuickLookThumbnailing -framework AppKit -framework CryptoKit -framework UserNotifications -framework IOKit -framework ServiceManagement -framework CoreGraphics -framework CoreText "${SOURCES[@]}" -o "$BUILD/$ARCH"
done
/usr/bin/lipo -create "$BUILD/arm64" "$BUILD/x86_64" -output "$APP/Contents/MacOS/FileDuo"
ARCHS=$(/usr/bin/lipo -archs "$APP/Contents/MacOS/FileDuo")
echo "Universal Binary: $ARCHS"
for REQUIRED in arm64 x86_64; do
  case " $ARCHS " in
    *" $REQUIRED "*) ;;
    *) echo "Fehler: Architektur $REQUIRED fehlt." >&2; exit 1 ;;
  esac
done
cp Quellcode/Info.plist "$APP/Contents/Info.plist"
cp Quellcode/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp CardCopy/CardCopy.icns "$APP/Contents/Resources/CardCopy.icns"
/usr/bin/plutil -lint "$APP/Contents/Info.plist"
if [[ "$SIGN_IDENTITY" == '-' ]]; then
  /usr/bin/codesign --force --sign - "$APP"
else
  /usr/bin/codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
/usr/bin/codesign --verify --strict --verbose=2 "$APP"
ln -s /Applications "$STAGE/Applications"
OUT="${FILEDUO_OUTPUT_DIR:?Use the root DMG-erstellen.command}"
mkdir -p "$OUT"
NAME=FileDuo-3.1-Universal
[[ -n "$NOTARY_PROFILE" ]] || NAME="$NAME-Unnotarized"
DEST="$OUT/$NAME.dmg"
[[ ! -e "$DEST" ]] || { echo "Datei existiert bereits: $DEST"; exit 1; }
DMG="$BUILD/$NAME.dmg"
# Preserve a usable signed app even if disk-image tooling fails.
ZIP="$OUT/$NAME-App.zip"
[[ ! -e "$ZIP" ]] || { echo "Datei existiert bereits: $ZIP"; exit 1; }
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$BUILD/App.zip"
/usr/bin/unzip -tq "$BUILD/App.zip"
mv "$BUILD/App.zip" "$ZIP"
(cd "$OUT" && /usr/bin/shasum -a 256 "$NAME-App.zip" > "$NAME-App.zip.sha256")
echo "App-ZIP gesichert: $ZIP"
echo "Erstelle DMG ..."
verify_image() {
  /usr/bin/hdiutil verify "$1"
}
modern_image() {
  local raw="$BUILD/working.dmg" mount="$BUILD/image-mount" kb bytes
  kb=$(du -sk "$STAGE" | awk '{print $1}') || return 1
  bytes=$((kb * 1024 * 2 + 134217728))
  mkdir -p "$mount" || return 1
  /usr/sbin/diskutil image create blank --format RAW --size "$bytes" --volumeName 'FileDuo 3.1' --fs APFS "$raw" || return 1
  /usr/sbin/diskutil image attach --mountPoint "$mount" "$raw" || return 1
  MOUNT="$mount"
  /usr/bin/ditto "$STAGE" "$mount" || return 1
  /usr/bin/codesign --verify --strict "$mount/FileDuo.app" || return 1
  /usr/sbin/diskutil eject "$mount" || return 1
  MOUNT=""
  /usr/sbin/diskutil image create from --format UDZO "$raw" "$DMG" || return 1
  verify_image "$DMG"
}
if /usr/bin/hdiutil create -volname 'FileDuo 3.1' -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG" && verify_image "$DMG"; then
  echo 'DMG-Prüfung erfolgreich.'
else
  echo 'Bisheriger DMG-Weg fehlgeschlagen; versuche diskutil image ...' >&2
  rm -f "$DMG"
  if ! modern_image; then
    echo "DMG konnte nicht verifiziert werden. Die App bleibt als ZIP verfügbar: $ZIP" >&2
    exit 1
  fi
fi
# Mount final image and verify its actual payload, not just container metadata.
CHECK="$BUILD/check-mount"
mkdir -p "$CHECK"
/usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$CHECK" "$DMG"
MOUNT="$CHECK"
/usr/bin/codesign --verify --strict "$CHECK/FileDuo.app"
[[ -L "$CHECK/Applications" ]]
/usr/sbin/diskutil eject "$CHECK"
MOUNT=""
if [[ "$SIGN_IDENTITY" != '-' ]]; then /usr/bin/codesign --timestamp --sign "$SIGN_IDENTITY" "$DMG"; fi
if [[ -n "$NOTARY_PROFILE" ]]; then
  /usr/bin/xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$BUILD/notary.json"
  cat "$BUILD/notary.json"
  [[ $(/usr/bin/plutil -extract status raw -o - "$BUILD/notary.json") == Accepted ]] || { echo 'Notarisierung nicht akzeptiert.'; exit 1; }
  /usr/bin/xcrun stapler staple "$DMG"
  /usr/bin/xcrun stapler validate "$DMG"
fi
/usr/bin/hdiutil verify "$DMG"
mv "$DMG" "$DEST"
(cd "$OUT" && /usr/bin/shasum -a 256 "$NAME.dmg" > "$NAME.dmg.sha256")
# Only retire the rescue archive after final DMG verification, publication and checksum.
rm -f "$ZIP" "$ZIP.sha256"
echo "DMG verifiziert; App-Sicherheits-ZIP entfernt."
echo "Erstellt: $DEST"
[[ -n "$NOTARY_PROFILE" ]] || echo 'Nur Testbuild: keine Apple-Notarisierung.'
