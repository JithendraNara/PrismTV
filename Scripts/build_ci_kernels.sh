#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${ROOT}/Sources/PrismTVCore/Metal/PrismRCAS.metal"
OUT_DIR="${ROOT}/Sources/PrismTVCore/Resources"
OUT_LIB="${OUT_DIR}/PrismRCAS.metallib"
TMP_AIR="$(mktemp -t prismrcas).air"
trap 'rm -f "$TMP_AIR"' EXIT

mkdir -p "$OUT_DIR"
# Compile via stdin so absolute local source paths are never embedded in PrismRCAS.metallib.
xcrun metal -c -fcikernel -x metal - -o "$TMP_AIR" < "$SRC"
xcrun metallib -cikernel "$TMP_AIR" -o "$OUT_LIB"
echo "Built ${OUT_LIB}"
