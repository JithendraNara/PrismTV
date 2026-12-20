#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

pkill -x PrismTV 2>/dev/null || true
./Scripts/package_app.sh debug
open "${ROOT}/build/PrismTV.app"
