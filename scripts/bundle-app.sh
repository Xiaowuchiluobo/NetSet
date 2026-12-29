#!/usr/bin/env bash
set -euo pipefail

APP_NAME="${1:-NetSet}"
BUNDLE_ID="${2:-com.netset.app}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"
MACOS_DIR="${APP_BUNDLE}/Contents/MacOS"
RESOURCES_DIR="${APP_BUNDLE}/Contents/Resources"
HELPER_DIR="${APP_BUNDLE}/Contents/Library/HelperTools"
HELPER_DEST="${HELPER_DIR}/com.netset.helper"

cd "${ROOT_DIR}"
swift build -c debug

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}" "${HELPER_DIR}"

cp "${ROOT_DIR}/.build/debug/NetSetApp" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

cp "${ROOT_DIR}/.build/debug/NetSetHelper" "${HELPER_DEST}"
chmod 755 "${HELPER_DEST}"

if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocationUsageDescription</key>
    <string>NetSet 需要定位服务权限以在 macOS 上读取当前已连接及附近的 Wi-Fi 名称（SSID）与 BSSID。</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>NetSet 需要定位服务权限以在 macOS 上读取当前已连接及附近的 Wi-Fi 名称（SSID）与 BSSID。</string>
</dict>
</plist>
EOF

codesign --force --sign - "${HELPER_DEST}"
codesign --force --deep --sign - "${APP_BUNDLE}"
touch "${APP_BUNDLE}"
echo "Bundled successfully: ${APP_BUNDLE}"
