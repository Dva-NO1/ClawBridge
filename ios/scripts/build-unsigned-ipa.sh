#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# ClawBridge iOS Unsigned Release .ipa Packaging Script
# Output:
#   - dist/ClawBridge-iOS-v2.3.5-unsigned.ipa
#   - dist/ClawBridge-iOS-v2.3.5-unsigned.ipa.sha256
# Compatible with AltStore / SideStore / Sideloadly / TrollStore / Feather / Xcode re-signing.
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${IOS_DIR}/.." && pwd)"

VERSION_TAG="${CLAWBRIDGE_IOS_VERSION:-v2.3.5}"
DERIVED_DATA_DIR="${IOS_DIR}/.build-unsigned-ipa"
DIST_DIR="${REPO_ROOT}/dist"
STAGE_DIR="${DERIVED_DATA_DIR}/ipa-stage"
IPA_FILENAME="ClawBridge-iOS-${VERSION_TAG}-unsigned.ipa"
IPA_PATH="${DIST_DIR}/${IPA_FILENAME}"
SHA256_PATH="${IPA_PATH}.sha256"

echo "==> [1/6] Checking macOS Xcode & XcodeGen toolchain..."
command -v xcodebuild >/dev/null 2>&1 || { echo "ERROR: xcodebuild not found (macOS + Xcode 15.2+ required)." >&2; exit 1; }
command -v xcodegen >/dev/null 2>&1 || { echo "ERROR: xcodegen not found (install via 'brew install xcodegen')." >&2; exit 1; }
xcodebuild -version
xcodegen --version

echo "==> [2/6] Generating ClawBridge.xcodeproj via XcodeGen (preserving on-disk Info.plist & entitlements)..."
(
  cd "${IOS_DIR}"
  xcodegen generate --spec project.yml
)

echo "==> [3/6] Verifying all 4 Info.plist files & entitlements were preserved intact..."
for plist_rel in \
  "App/Info.plist" \
  "App/ClawBridgeApp.entitlements" \
  "Extensions/ClawBridgeShareExtension/Info.plist" \
  "Extensions/ClawBridgeShareExtension/ClawBridgeShareExtension.entitlements" \
  "Extensions/ClawBridgeNotificationServiceExtension/Info.plist" \
  "Extensions/ClawBridgeNotificationServiceExtension/ClawBridgeNotificationServiceExtension.entitlements" \
  "Extensions/ClawBridgeWidgetExtension/Info.plist" \
  "Extensions/ClawBridgeWidgetExtension/ClawBridgeWidgetExtension.entitlements"
do
  plutil -lint "${IOS_DIR}/${plist_rel}"
done

/usr/libexec/PlistBuddy -c "Print :NSAppTransportSecurity:NSAllowsLocalNetworking" "${IOS_DIR}/App/Info.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Print :NSLocalNetworkUsageDescription" "${IOS_DIR}/App/Info.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Print :NSFaceIDUsageDescription" "${IOS_DIR}/App/Info.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Print :BGTaskSchedulerPermittedIdentifiers:0" "${IOS_DIR}/App/Info.plist" >/dev/null

for ext_plist in \
  "${IOS_DIR}/Extensions/ClawBridgeShareExtension/Info.plist" \
  "${IOS_DIR}/Extensions/ClawBridgeNotificationServiceExtension/Info.plist" \
  "${IOS_DIR}/Extensions/ClawBridgeWidgetExtension/Info.plist"
do
  ext_point="$(/usr/libexec/PlistBuddy -c "Print :NSExtension:NSExtensionPointIdentifier" "${ext_plist}")"
  echo "    Verified ${ext_plist##${IOS_DIR}/} -> NSExtensionPointIdentifier=${ext_point}"
done

echo "==> [4/6] Building Release iphoneos ClawBridgeApp + 3 App Extensions (unsigned)..."
rm -rf "${DERIVED_DATA_DIR}"
xcodebuild build \
  -project "${IOS_DIR}/ClawBridge.xcodeproj" \
  -scheme ClawBridgeApp \
  -configuration Release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -derivedDataPath "${DERIVED_DATA_DIR}" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  AD_HOC_CODE_SIGNING_ALLOWED=NO \
  DEVELOPMENT_TEAM=""

PRODUCTS_DIR="${DERIVED_DATA_DIR}/Build/Products/Release-iphoneos"
APP_BUNDLE="${PRODUCTS_DIR}/ClawBridge.app"
if [[ ! -d "${APP_BUNDLE}" ]]; then
  APP_BUNDLE="$(find "${PRODUCTS_DIR}" -maxdepth 1 -name "*.app" -print -quit || true)"
fi

if [[ -z "${APP_BUNDLE}" || ! -d "${APP_BUNDLE}" ]]; then
  echo "ERROR: Built .app bundle not found in ${PRODUCTS_DIR}" >&2
  exit 1
fi

echo "==> [5/6] Auditing arm64 Mach-O main executable & 3 embedded PlugIns/*.appex..."
MAIN_EXEC_NAME="$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "${APP_BUNDLE}/Info.plist")"
MAIN_BIN="${APP_BUNDLE}/${MAIN_EXEC_NAME}"
[[ -f "${MAIN_BIN}" ]] || { echo "ERROR: Missing main executable ${MAIN_BIN}" >&2; exit 1; }

MAIN_ARCHS="$(lipo -archs "${MAIN_BIN}")"
echo "    Main binary: ${MAIN_EXEC_NAME} (archs: ${MAIN_ARCHS})"
[[ "${MAIN_ARCHS}" == *"arm64"* ]] || { echo "ERROR: Main binary ${MAIN_BIN} is missing arm64 architecture" >&2; exit 1; }

for appex_name in \
  "ClawBridgeShareExtension.appex" \
  "ClawBridgeNotificationServiceExtension.appex" \
  "ClawBridgeWidgetExtension.appex"
do
  APPEX_PATH="${APP_BUNDLE}/PlugIns/${appex_name}"
  [[ -d "${APPEX_PATH}" ]] || { echo "ERROR: Missing embedded extension ${APPEX_PATH}" >&2; exit 1; }
  EXT_EXEC_NAME="$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "${APPEX_PATH}/Info.plist")"
  EXT_ARCHS="$(lipo -archs "${APPEX_PATH}/${EXT_EXEC_NAME}")"
  echo "    Embedded extension: ${appex_name} -> ${EXT_EXEC_NAME} (archs: ${EXT_ARCHS})"
  [[ "${EXT_ARCHS}" == *"arm64"* ]] || { echo "ERROR: Extension ${appex_name} missing arm64 architecture" >&2; exit 1; }
done

echo "==> [6/6] Packaging Payload/ClawBridge.app -> ${IPA_PATH}..."
mkdir -p "${DIST_DIR}"
rm -rf "${STAGE_DIR}" "${IPA_PATH}" "${SHA256_PATH}"
mkdir -p "${STAGE_DIR}/Payload"
cp -R "${APP_BUNDLE}" "${STAGE_DIR}/Payload/ClawBridge.app"

(
  cd "${STAGE_DIR}"
  zip -qry "${IPA_PATH}" Payload
)

unzip -t "${IPA_PATH}" >/dev/null
(
  cd "${DIST_DIR}"
  shasum -a 256 "${IPA_FILENAME}" > "${SHA256_PATH}"
)

echo "=============================================================================="
echo "SUCCESS: Unsigned iOS IPA packaged and verified!"
echo "  IPA Path   : ${IPA_PATH}"
echo "  IPA Size   : $(du -h "${IPA_PATH}" | cut -f1)"
echo "  SHA-256    : $(cat "${SHA256_PATH}")"
echo "=============================================================================="
