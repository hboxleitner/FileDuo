#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d "${TMPDIR:-/tmp}/foldercopy-tests.XXXXXX")
trap 'rm -rf "$T"' EXIT
if [[ $(uname -s) == Darwin ]]; then
  if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; fi
  SWIFT=(/usr/bin/xcrun --sdk macosx swiftc)
else
  SWIFT=(swiftc)
fi
"${SWIFT[@]}" -swift-version 5 -parse-as-library Quellcode/Application/HostActivity.swift CardCopyKit/Sources/CardCopyHostConfiguration.swift CardCopyKit/Sources/SuiteOperationLease.swift Quellcode/SharedCore/CopyTraversalPath.swift Quellcode/SharedCore/NASPublicationPolicy.swift Quellcode/SharedCore/NASAddress.swift Quellcode/FileExplorer/ExplorerTrashShortcut.swift Quellcode/FileExplorer/ExplorerNASDropPolicy.swift Quellcode/FileExplorer/ExplorerNASRemoval.swift Quellcode/FileExplorer/ExplorerRefreshPolicy.swift Quellcode/FileExplorer/ExplorerTab.swift Quellcode/FileExplorer/ExplorerListModel.swift Quellcode/FileExplorer/ExplorerSelectionPolicy.swift Quellcode/SharedUI/PilotLanguage.swift Tests/PortableTests.swift -o "$T/portable"
"$T/portable"
if [[ $(uname -s) == Darwin ]]; then
  "${SWIFT[@]}" -swift-version 5 -parse-as-library -D FOLDERCOPY_TESTS -framework AppKit -framework CryptoKit Quellcode/SharedCore/CopyEngine.swift Quellcode/FileTransfer/CopyPreview.swift Quellcode/SharedCore/CopyTraversalPath.swift Quellcode/SharedCore/NASPublicationPolicy.swift Quellcode/FileExplorer/ExplorerMoveWorker.swift Tests/NativeSafetyTests.swift -o "$T/native"
  "$T/native"
else
  echo 'Native AppKit/Darwin/CryptoKit tests require macOS; not run.'
fi
