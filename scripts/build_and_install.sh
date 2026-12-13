#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Daisy Shortcut"
BIN_NAME="DaisyShortcut"
INSTALL_PATH="/Applications/${APP_NAME}.app"
BUILD_APP="${PROJECT_DIR}/build/${APP_NAME}.app"

echo "==> Building ${APP_NAME} (release)..."
cd "$PROJECT_DIR"
swift build -c release

echo "==> Assembling ${APP_NAME}.app bundle..."
rm -rf "${BUILD_APP}"
mkdir -p "${BUILD_APP}/Contents/MacOS"
mkdir -p "${BUILD_APP}/Contents/Resources"

cp "${PROJECT_DIR}/.build/release/${BIN_NAME}" "${BUILD_APP}/Contents/MacOS/${BIN_NAME}"
cp "${PROJECT_DIR}/Resources/Info.plist" "${BUILD_APP}/Contents/Info.plist"
cp "${PROJECT_DIR}/Resources/AppIcon.icns" "${BUILD_APP}/Contents/Resources/AppIcon.icns"
cp "${PROJECT_DIR}/Resources/MenuBarIcon.png" "${BUILD_APP}/Contents/Resources/MenuBarIcon.png"
cp "${PROJECT_DIR}/Resources/MenuBarIcon@2x.png" "${BUILD_APP}/Contents/Resources/MenuBarIcon@2x.png"

echo "==> Signing ${APP_NAME}.app..."
codesign --force --deep --sign - --identifier "com.heonsang.DaisyShortcut" "${BUILD_APP}"

echo "==> Installing to ${INSTALL_PATH}..."
pkill -x "${BIN_NAME}" 2>/dev/null || true
rm -rf "${INSTALL_PATH}"
cp -R "${BUILD_APP}" "${INSTALL_PATH}"

echo "==> Done! Launching ${INSTALL_PATH}..."
open "${INSTALL_PATH}"
