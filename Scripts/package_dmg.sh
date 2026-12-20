#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SKIP_BUILD=false
if [[ "${1:-}" == "--skip-build" ]]; then
  SKIP_BUILD=true
fi

APP_NAME="PrismTV"
APP_BUNDLE="${ROOT}/build/${APP_NAME}.app"

if [[ "$SKIP_BUILD" != "true" ]] || [[ ! -d "$APP_BUNDLE" ]]; then
  "${ROOT}/Scripts/package_app.sh" release
fi

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "ERROR: ${APP_BUNDLE} not found." >&2
  exit 1
fi

echo "==> Verifying code signature on ${APP_BUNDLE}..."
codesign --verify --deep --strict "$APP_BUNDLE"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_BUNDLE}/Contents/Info.plist" 2>/dev/null || echo "1.0.0")"
ARCH="$(uname -m)"
VOL_NAME="${APP_NAME} ${VERSION}"
OUT_DMG="${ROOT}/build/${APP_NAME}-${VERSION}-${ARCH}.dmg"
SHA_FILE="${OUT_DMG}.sha256"

STAGING="$(mktemp -d "${TMPDIR:-/tmp}/prismtv-dmg-stage.XXXXXX")"
cleanup() {
  rm -rf "$STAGING"
}
trap cleanup EXIT

cp -R "$APP_BUNDLE" "${STAGING}/${APP_NAME}.app"
ln -s /Applications "${STAGING}/Applications"

if [[ -f "${APP_BUNDLE}/Contents/Resources/Icon.icns" ]]; then
  cp "${APP_BUNDLE}/Contents/Resources/Icon.icns" "${STAGING}/.VolumeIcon.icns"
fi

rm -f "$OUT_DMG" "$SHA_FILE"
echo "==> Creating compressed UDZO DMG at ${OUT_DMG}..."
hdiutil create \
  -volname "$VOL_NAME" \
  -srcfolder "$STAGING" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=6 \
  "$OUT_DMG"

if [[ -n "${APP_IDENTITY:-}" ]]; then
  echo "==> Signing DMG with identity ${APP_IDENTITY}..."
  codesign --force --timestamp --sign "$APP_IDENTITY" "$OUT_DMG"
fi

echo "==> Verifying DMG integrity..."
hdiutil verify "$OUT_DMG"

(cd "${ROOT}/build" && shasum -a 256 "$(basename "$OUT_DMG")") > "$SHA_FILE"
echo "==> DMG ready: ${OUT_DMG}"
cat "$SHA_FILE"
