#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO_ROOT"

REQUIRE_SWIFT=0
if [[ "$(uname -s)" == "Darwin" || "${ARCA_REQUIRE_SWIFT:-0}" == "1" ]]; then
    REQUIRE_SWIFT=1
fi
for arg in "$@"; do
    case "$arg" in
        --require-swift) REQUIRE_SWIFT=1 ;;
    esac
done

echo "=== [1/3] Running Phase 0A+ Python + OpenSSL Offline Baseline & Reference Contract Suite ==="
python3 Tests/Phase0A/test_phase0a_baseline.py

if command -v swiftc >/dev/null 2>&1; then
    echo "=== [2/3] Compiling & Running Phase 0A+ Swift Reference Contract Tests ==="
    TMP_BIN="$(mktemp -d "${TMPDIR:-/tmp}/arca-phase0a-swift.XXXXXX")"
    trap 'rm -rf "$TMP_BIN"' EXIT
    if [[ "$(uname -s)" == "Darwin" ]]; then
        xcrun swiftc -swift-version 5 Tests/Phase0A/Phase0ASwiftTests.swift -o "$TMP_BIN/phase0a_swift_tests"
    else
        swiftc -swift-version 5 Tests/Phase0A/Phase0ASwiftTests.swift -o "$TMP_BIN/phase0a_swift_tests"
    fi
    "$TMP_BIN/phase0a_swift_tests"
elif [[ "$REQUIRE_SWIFT" == "1" ]]; then
    echo "ERROR: swiftc is required on macOS / strict CI mode and must not be silently skipped." >&2
    exit 1
else
    echo "=== [2/3] swiftc not installed on Linux host; Swift contract tests enforced in macOS CI ==="
fi

if command -v swift >/dev/null 2>&1 && [[ -f Tests/local.py ]]; then
    echo "=== [3/3] Running D13 TransportKit Real Production XCTest Suite (18/18) ==="
    python3 Tests/local.py
elif [[ "$REQUIRE_SWIFT" == "1" ]]; then
    echo "ERROR: swift / Tests/local.py is required on macOS / strict CI mode and must not be silently skipped." >&2
    exit 1
else
    echo "=== [3/3] swift not installed on Linux host; D13 TransportKit XCTest enforced in macOS CI ==="
fi

echo "=== Phase 0A+ Gate Complete ==="
