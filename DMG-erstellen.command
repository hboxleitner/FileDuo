#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ $(uname -s) == Darwin ]] || { echo 'macOS erforderlich'; exit 1; }
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; fi
echo 'FileDuo 3.1 – gemeinsame Erstellung (zwei DMGs)'
echo 'Phase 1/4: FileDuo-Sicherheitstests'
./Tests/Tests-ausführen.command || { echo 'FileDuo-Sicherheitstests fehlgeschlagen; keine DMG erstellt.' >&2; exit 1; }
echo 'Phase 2/4: CardCopy-Sicherheitstests'
./CardCopy/Testen.command || { echo 'CardCopy-Sicherheitstests fehlgeschlagen; keine DMG erstellt.' >&2; exit 1; }
mkdir -p "$PWD/Distribution"
OUT="$PWD/Distribution/Build-$(date +%Y%m%d-%H%M%S)-$$"
mkdir "$OUT"
export FILEDUO_OUTPUT_DIR="$OUT" CARD_COPY_OUTPUT_DIR="$OUT"
echo 'Phase 3/4: FileDuo Universal-DMG'
bash .build-fileduo.sh
echo 'Phase 4/4: CardCopy Universal-DMG'
bash CardCopy/.build-cardcopy.sh
(cd "$OUT" && for f in *.dmg.sha256; do /usr/bin/shasum -a 256 -c "$f"; done)
COUNT=$(find "$OUT" -maxdepth 1 -name '*.dmg' -type f | wc -l | tr -d ' ')
[[ "$COUNT" == 2 ]] || { echo 'Erwartet: genau zwei DMGs' >&2; exit 1; }
echo "Beide DMGs erstellt: $OUT"
open "$OUT"
