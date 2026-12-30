#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${ROOT}/Sources/PrismTVCore/Metal/PrismRCAS.metal"
OUT_DIR="${ROOT}/Sources/PrismTVCore/Resources"
OUT_LIB="${OUT_DIR}/PrismRCAS.metallib"
TMP_AIR="$(mktemp -t prismrcas).air"
trap 'rm -f "$TMP_AIR"' EXIT

mkdir -p "$OUT_DIR"
# Compile via stdin with macOS 26.0 min target so macOS 26.x loads the kernel and no local paths are embedded.
xcrun metal -c -fcikernel -mmacosx-version-min=26.0 -x metal - -o "$TMP_AIR" < "$SRC"
xcrun metallib -cikernel "$TMP_AIR" -o "$OUT_LIB"
echo "Built ${OUT_LIB}"
