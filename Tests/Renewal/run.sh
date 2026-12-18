#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
file=$(mktemp -d)
trap 'rm -f "$file/main.swift"; rmdir "$file"' EXIT
{
  echo 'import Foundation'
  sed -n '/^struct ArcaDeviceListedApp/,/^final class ArcaP06ProgressBridge/{ /^final class/!p; }' ArcaApp/Sources/Bridge/ArcaP06DeviceBridge.swift
  cat ArcaApp/Sources/Bridge/RenewalProof.swift Tests/Renewal/main.swift
  echo "struct Issue: Error { init(_ text: String) {} }"
  if [ "$(uname)" = Linux ]; then cat Tests/Renewal/linux.swift; else echo "import CryptoKit"; fi
  sed -n "/^struct ArcaManagedAppArchive/,/^    \/\/ MARK: - Cold-Start/p" ArcaApp/Sources/Bridge/ArcaManagedAppStore.swift
  echo "}"
  cat Tests/Renewal/archive.swift
  cat Tests/Renewal/receipt.swift
  sed "/^import CryptoKit/d" ArcaApp/Sources/Bridge/RenewalReceipt.swift
} > "$file/main.swift"
swift -D ARCA_REAL_ENGINE "$@" "$file/main.swift"
