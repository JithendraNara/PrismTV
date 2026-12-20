#!/usr/bin/env bash
set -euo pipefail

CONF="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="PrismTV"
BUNDLE_ID="com.jithendranara.prismtv"
MARKETING_VERSION="${MARKETING_VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
MACOS_MIN_VERSION="26.0"

# Command Line Tools on macOS 27 omits the Xcode-only SwiftUIMacros plugin needed by MacOSX27.sdk.
# Pick the newest MacOSX26.x SDK dynamically when CLT is active; full Xcode builds against its active SDK automatically.
if [[ -z "${SDKROOT:-}" ]]; then
  DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
  if [[ "$DEV_DIR" == "/Library/Developer/CommandLineTools" ]]; then
    CLT_SDK="$(find /Library/Developer/CommandLineTools/SDKs -maxdepth 1 -type d -name 'MacOSX26*.sdk' 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "$CLT_SDK" ]]; then
      export SDKROOT="$CLT_SDK"
      echo "==> Using SDKROOT=$SDKROOT (Command Line Tools)"
    fi
  fi
fi

echo "==> Building ${APP_NAME} (${CONF})..."
swift build -c "$CONF"

BIN_DIR="$(swift build -c "$CONF" --show-bin-path)"
BINARY="${BIN_DIR}/${APP_NAME}"
if [[ ! -f "$BINARY" ]]; then
  echo "ERROR: Built binary not found at ${BINARY}" >&2
  exit 1
fi

APP="${ROOT}/build/${APP_NAME}.app"
rm -rf "$APP"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources" "${APP}/Contents/Frameworks"

cp "$BINARY" "${APP}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP}/Contents/MacOS/${APP_NAME}"

# Copy Info.plist with ATS arbitrary loads enabled (IPTV portals and MPEG-TS streams commonly use HTTP).
cat > "${APP}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${MARKETING_VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key><string>${MACOS_MIN_VERSION}</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleIconFile</key><string>Icon</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
    <key>NSLocalNetworkUsageDescription</key><string>PrismTV connects to devices on your local network to access LAN IPTV portals, M3U playlists, and local media servers.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key><true/>
    </dict>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>${BUNDLE_ID}.url</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>prismtv</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>PrismTV Backup</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>${BUNDLE_ID}.backup</string>
            </array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>${BUNDLE_ID}.backup</string>
            <key>UTTypeDescription</key><string>PrismTV Backup</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.json</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>prismtv</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>NSUserActivityTypes</key>
    <array>
        <string>com.jithendranara.prismtv.watching</string>
    </array>
</dict>
</plist>
PLIST

# Extract AppIntents metadata when building with full Xcode; CLT toolchain relies on CoreSpotlight + prismtv://.
if xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
  CONF_DIR="$(tr '[:lower:]' '[:upper:]' <<< "${CONF:0:1}")${CONF:1}"
  HOST_ARCH="$(uname -m)"
  SDK_PATH="${SDKROOT:-$(xcrun --show-sdk-path)}"
  TOOLCHAIN_DIR="$(dirname "$(dirname "$(xcrun --find swiftc)")")"
  XCODE_BUILD_VER="$(xcodebuild -version 2>/dev/null | awk '/Build version/ {print $3}' || true)"
  XCODE_BUILD_VER="${XCODE_BUILD_VER:-17A0}"
  CONST_LIST_FILE="$(mktemp)"
  SRC_LIST_FILE="$(mktemp)"
  find "${ROOT}/.build" -path "*${CONF_DIR}*/PrismTV-p.build/*" -name "*.swiftconstvalues" > "$CONST_LIST_FILE" 2>/dev/null || true
  if [[ ! -s "$CONST_LIST_FILE" ]]; then
    find "${ROOT}/.build" -name "*.swiftconstvalues" > "$CONST_LIST_FILE" 2>/dev/null || true
  fi
  find "${ROOT}/Sources/${APP_NAME}" -name "*.swift" > "$SRC_LIST_FILE" 2>/dev/null || true
  if [[ -s "$CONST_LIST_FILE" && -s "$SRC_LIST_FILE" ]]; then
    if xcrun appintentsmetadataprocessor \
      --output "${APP}/Contents/Resources" \
      --toolchain-dir "$TOOLCHAIN_DIR" \
      --module-name "$APP_NAME" \
      --sdk-root "$SDK_PATH" \
      --xcode-version "$XCODE_BUILD_VER" \
      --platform-family macOS \
      --deployment-target "$MACOS_MIN_VERSION" \
      --target-triple "${HOST_ARCH}-apple-macos${MACOS_MIN_VERSION}" \
      --source-file-list "$SRC_LIST_FILE" \
      --swift-const-vals-list "$CONST_LIST_FILE"; then
      echo "==> Extracted AppIntents metadata."
    else
      echo "WARNING: appintentsmetadataprocessor failed (continuing with CoreSpotlight + prismtv://)." >&2
    fi
  fi
  rm -f "$CONST_LIST_FILE" "$SRC_LIST_FILE"
else
  echo "==> Skipping AppIntents metadata extraction (CLT-only toolchain; CoreSpotlight + prismtv:// active)."
fi

# Copy app icon, privacy manifest, and SwiftPM resource bundles.
if [[ -f "${ROOT}/Sources/${APP_NAME}/Resources/Icon.icns" ]]; then
  cp "${ROOT}/Sources/${APP_NAME}/Resources/Icon.icns" "${APP}/Contents/Resources/Icon.icns"
fi
if [[ -f "${ROOT}/Sources/${APP_NAME}/Resources/PrivacyInfo.xcprivacy" ]]; then
  cp "${ROOT}/Sources/${APP_NAME}/Resources/PrivacyInfo.xcprivacy" "${APP}/Contents/Resources/PrivacyInfo.xcprivacy"
  plutil -lint "${APP}/Contents/Resources/PrivacyInfo.xcprivacy"
fi
plutil -lint "${APP}/Contents/Info.plist"

shopt -s nullglob
for bundle in "${BIN_DIR}"/*.bundle; do
  cp -R "$bundle" "${APP}/Contents/Resources/"
done

# Embed dynamic AetherEngine / FFmpegBuild frameworks.
fw_count=0
for fw in "${BIN_DIR}"/*.framework; do
  if [[ -d "$fw" ]]; then
    cp -R "$fw" "${APP}/Contents/Frameworks/"
    fw_count=$((fw_count + 1))
  fi
done
shopt -u nullglob

if [[ "$fw_count" -lt 9 ]]; then
  echo "ERROR: Expected at least 9 embedded AetherLib*.framework bundles, found ${fw_count} in ${BIN_DIR}" >&2
  exit 1
fi
echo "==> Embedded ${fw_count} dynamic frameworks."

# Ensure @executable_path/../Frameworks rpath exists on main binary.
if ! otool -l "${APP}/Contents/MacOS/${APP_NAME}" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "${APP}/Contents/MacOS/${APP_NAME}"
fi

# Ensure copied XCFramework files are writable before thinning, stripping attributes, and signing.
chmod -R u+w "$APP"

# Strip unused architectures (e.g. x86_64) from universal embedded frameworks to match the host binary slice.
HOST_ARCH="$(uname -m)"
thinned_count=0
for fw in "${APP}/Contents/Frameworks/"*.framework; do
  [[ -d "$fw" ]] || continue
  while IFS= read -r -d '' bin; do
    archs="$(lipo -archs "$bin" 2>/dev/null || true)"
    arch_words=($archs)
    if [[ "${#arch_words[@]}" -gt 1 && " $archs " == *" ${HOST_ARCH} "* ]]; then
      lipo -thin "$HOST_ARCH" "$bin" -output "${bin}.thin.$$"
      mv "${bin}.thin.$$" "$bin"
      thinned_count=$((thinned_count + 1))
    fi
  done < <(find "$fw" -type f -perm -111 -print0)
done
echo "==> Thinned ${thinned_count} framework binaries to ${HOST_ARCH}."

xattr -cr "$APP" 2>/dev/null || true

# Ad-hoc sign nested framework binaries and frameworks first, then the app bundle.
SIGN_ID="${APP_IDENTITY:--}"
CODESIGN_ARGS=(--force --sign "$SIGN_ID")
if [[ "$SIGN_ID" != "-" ]]; then
  CODESIGN_ARGS=(--force --timestamp --options runtime --sign "$SIGN_ID")
fi

for fw in "${APP}/Contents/Frameworks/"*.framework; do
  [[ -d "$fw" ]] || continue
  while IFS= read -r -d '' bin; do
    codesign "${CODESIGN_ARGS[@]}" "$bin"
  done < <(find "$fw" -type f -perm -111 -print0)
  codesign "${CODESIGN_ARGS[@]}" "$fw"
done

codesign "${CODESIGN_ARGS[@]}" "$APP"

echo "==> Packaged ${APP}"
