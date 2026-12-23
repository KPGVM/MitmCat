#!/usr/bin/env bash
# Compile the HAR sources with their tests as a command-line tool and run it.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/mitmcat-har-test.XXXXXX")
trap 'rm -rf -- "$OUT"' EXIT

"${SWIFTC:-swiftc}" -swift-version 5 -o "$OUT/har-tests" \
    "$ROOT/MitmCat/Capture.swift" \
    "$ROOT/MitmCat/BodyStorage.swift" \
    "$ROOT/MitmCat/BodyLoader.swift" \
    "$ROOT/MitmCat/HARExporter.swift" \
    "$ROOT/Tests/HAR/main.swift"
"$OUT/har-tests"
