#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Daisy Shortcut"
BUILD_APP="${PROJECT_DIR}/build/${APP_NAME}.app"
OUTPUT_DIR="${1:-$HOME/Documents/app}"
OUTPUT_DMG="${OUTPUT_DIR}/${APP_NAME}.dmg"

if [[ ! -d "${BUILD_APP}" ]]; then
    echo "Error: ${BUILD_APP} not found. Run ./scripts/build_and_install.sh first." >&2
    exit 1
fi

mkdir -p "${OUTPUT_DIR}"

STAGING_DIR="$(mktemp -d /tmp/daisyshortcut-dmg.XXXXXX)"
trap 'rm -rf "${STAGING_DIR}"' EXIT

echo "==> Staging ${APP_NAME}.app and Applications symlink..."
cp -R "${BUILD_APP}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

echo "==> Creating ${OUTPUT_DMG}..."
rm -f "${OUTPUT_DMG}"
hdiutil create \
    -volname "${APP_NAME}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    "${OUTPUT_DMG}"

echo "==> Verifying ${OUTPUT_DMG}..."
hdiutil verify "${OUTPUT_DMG}"

ls -lh "${OUTPUT_DMG}"
echo "==> Done! Saved to ${OUTPUT_DMG}"
