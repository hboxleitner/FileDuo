#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
BUILD=$(mktemp -d "${TMPDIR:-/tmp}/cardcopy-test.XXXXXXXX")
trap 'rm -rf "$BUILD"' EXIT
SDK_VERSION=$(xcrun --sdk macosx --show-sdk-version)
GLASS_FLAGS=()
if [[ "${SDK_VERSION%%.*}" -ge 26 ]]; then GLASS_FLAGS=(-D CARD_COPY_GLASS); fi
xcrun swiftc -O -swift-version 5 -parse-as-library -D CARD_COPY_TEST ${GLASS_FLAGS[@]+"${GLASS_FLAGS[@]}"} -target "$(uname -m)-apple-macos13.0" ../CardCopyKit/Sources/*.swift ../CardCopyKit/Tests/SelfTest.swift -o "$BUILD/test"
"$BUILD/test"
