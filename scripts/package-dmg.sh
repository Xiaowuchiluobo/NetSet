#!/usr/bin/env bash
set -euo pipefail

APP_NAME="${1:-NetSet}"
BUNDLE_ID="${2:-com.netset.app}"
BUILD_ARCH="${3:-universal}"
APP_VERSION="${APP_VERSION:-0.1.0}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"
STAGING_DIR="${ROOT_DIR}/build/dmg-staging"
DMG_PATH="${ROOT_DIR}/build/${APP_NAME}-${APP_VERSION}-${BUILD_ARCH}.dmg"

cleanup() {
    rm -rf "${STAGING_DIR}"
}
trap cleanup EXIT

cd "${ROOT_DIR}"

"${ROOT_DIR}/scripts/bundle-app.sh" "${APP_NAME}" "${BUNDLE_ID}" release "${BUILD_ARCH}"

plutil -lint "${APP_BUNDLE}/Contents/Info.plist"
codesign -v --deep --strict "${APP_BUNDLE}"

rm -rf "${STAGING_DIR}" "${DMG_PATH}"
mkdir -p "${STAGING_DIR}"

/usr/bin/ditto "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

/usr/bin/hdiutil create \
    -volname "${APP_NAME}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "${DMG_PATH}"

/usr/bin/hdiutil verify "${DMG_PATH}"

echo "DMG created: ${DMG_PATH}"
ls -lh "${DMG_PATH}"
shasum -a 256 "${DMG_PATH}"
