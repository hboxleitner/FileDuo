#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
: "${CARD_COPY_OUTPUT_DIR:?Use the root DMG-erstellen.command}"
export MACOSX_DEPLOYMENT_TARGET=13.0
DEVELOPER_NAME="${DEVELOPER_NAME:-Hermann Boxleitner}"
BUNDLE_ID="${BUNDLE_ID:-local.cardcopy.app}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
[[ "$BUNDLE_ID" != local.foldercopy.light ]] || { echo "CardCopy requires its own bundle identifier." >&2; exit 1; }
[[ -z "${NOTARY_PROFILE:-}" || "$SIGN_IDENTITY" != '-' ]] || { echo "Notarization requires Developer ID Application." >&2; exit 1; }
BUILD=$(mktemp -d "${TMPDIR:-/tmp}/cardcopy.XXXXXXXX")
trap 'rm -rf "$BUILD"' EXIT
APP="$BUILD/CardCopy.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp CardCopy.icns "$APP/Contents/Resources/"
for lang in de en; do mkdir -p "$APP/Contents/Resources/$lang.lproj"; done
cp LICENSE-DRAFT.txt PRIVACY-DRAFT.txt "$APP/Contents/Resources/"
SDK_VERSION=$(xcrun --sdk macosx --show-sdk-version)
SDK_MAJOR=${SDK_VERSION%%.*}
GLASS_FLAGS=()
if [[ "$SDK_MAJOR" -ge 26 ]]; then
  GLASS_FLAGS=(-D CARD_COPY_GLASS)
  echo "Native Liquid Glass enabled (SDK $SDK_VERSION)"
else
  echo "Classic interface only: install macOS 26 SDK for Liquid Glass."
fi
for arch in arm64 x86_64; do
  MOD="$BUILD/module-$arch"
  mkdir -p "$MOD"
  SDK=$(xcrun --sdk macosx --show-sdk-path)
  xcrun swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos13.0" -sdk "$SDK" ${GLASS_FLAGS[@]+"${GLASS_FLAGS[@]}"} -module-name CardCopyKit -emit-module -emit-module-path "$MOD/CardCopyKit.swiftmodule" -emit-library -static ../CardCopyKit/Sources/*.swift -o "$MOD/libCardCopyKit.a"
  xcrun swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos13.0" -sdk "$SDK" -I "$MOD" -L "$MOD" -lCardCopyKit CardCopyApp.swift -o "$BUILD/CardCopy-$arch"
done
xcrun lipo -create "$BUILD/CardCopy-arm64" "$BUILD/CardCopy-x86_64" -output "$APP/Contents/MacOS/CardCopy"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>CardCopy</string><key>CFBundleName</key><string>CardCopy</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleIconFile</key><string>CardCopy.icns</string><key>CFBundleVersion</key><string>75</string><key>NSHumanReadableCopyright</key><string>© 2026 Hermann Boxleitner</string><key>CFBundleShortVersionString</key><string>7.0</string><key>LSMinimumSystemVersion</key><string>13.0</string><key>CFBundleDevelopmentRegion</key><string>en</string></dict></plist>
PLIST
/usr/bin/plutil -insert CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Contents/Info.plist"
/usr/bin/plutil -insert CardCopyDeveloper -string "$DEVELOPER_NAME" "$APP/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleLocalizations -json '["de","en"]' "$APP/Contents/Info.plist"
if [[ "$SIGN_IDENTITY" == '-' ]]; then
  codesign --force --sign - "$APP"
else
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"
ARCHS=$(xcrun lipo -archs "$APP/Contents/MacOS/CardCopy")
for required_arch in arm64 x86_64; do
  case " $ARCHS " in
    *" $required_arch "*) ;;
    *) echo "ERROR: Missing architecture $required_arch (found: $ARCHS)" >&2; exit 1 ;;
  esac
done
echo "Universal Binary verified: $ARCHS"
/usr/bin/plutil -lint "$APP/Contents/Info.plist"
mkdir -p "$BUILD/DMG"
ditto "$APP" "$BUILD/DMG/CardCopy.app"
ln -s /Applications "$BUILD/DMG/Programme"
cp LICENSE-DRAFT.txt PRIVACY-DRAFT.txt "$BUILD/DMG/"
hdiutil create -volname 'CardCopy 7.0' -srcfolder "$BUILD/DMG" -format UDZO -ov "$BUILD/CardCopy-7.0.dmg"
if [[ "$SIGN_IDENTITY" != '-' ]]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$BUILD/CardCopy-7.0.dmg"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$BUILD/CardCopy-7.0.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$BUILD/CardCopy-7.0.dmg"
    xcrun stapler validate "$BUILD/CardCopy-7.0.dmg"
  fi
fi
hdiutil verify "$BUILD/CardCopy-7.0.dmg"
# Suite builds use a fresh, explicit destination and retain only the individual DMG and its checksum.
if [[ -n "${CARD_COPY_OUTPUT_DIR:-}" ]]; then
  OUT="$CARD_COPY_OUTPUT_DIR"
  [[ -d "$OUT" ]] || { echo 'CardCopy output directory missing.' >&2; exit 1; }
  NAME=CardCopy-7.0-Universal
  [[ "$SIGN_IDENTITY" != '-' && -n "${NOTARY_PROFILE:-}" ]] || NAME="$NAME-Unnotarized"
  [[ ! -e "$OUT/$NAME.dmg" && ! -e "$OUT/$NAME.dmg.sha256" ]] || { echo 'CardCopy output already exists.' >&2; exit 1; }
  cp "$BUILD/CardCopy-7.0.dmg" "$OUT/$NAME.dmg"
  (cd "$OUT" && shasum -a 256 "$NAME.dmg" > "$NAME.dmg.sha256")
  echo "Fertig / Done: $OUT/$NAME.dmg"
  exit 0
fi
echo 'Use the root DMG-erstellen.command.' >&2
exit 1
