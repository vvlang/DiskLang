#!/usr/bin/env bash
set -euo pipefail

APP_NAME="DiskLang"
BUNDLE_ID="com.aiyeon.disklang"
VERSION="${VERSION:-0.2.0}"
OUT_APP="dist/${APP_NAME}.app"

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  ARCH_TAG="universal"
  BINARY_PATH="${BUILD_DIR:-.build/apple/Products/Release}/DiskLangApp"
else
  ARCH_TAG="$(uname -m)"
  BINARY_PATH="${BUILD_DIR:-.build/release}/DiskLangApp"
fi

DMG_NAME="${APP_NAME}-${VERSION}-macOS-${ARCH_TAG}.dmg"
OUT_DMG="dist/${DMG_NAME}"

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    echo "==> Building ${APP_NAME} (Release Universal: arm64 + x86_64)..."
    swift build -c release --arch arm64 --arch x86_64
  else
    echo "==> Building ${APP_NAME} (Release ${ARCH_TAG})..."
    swift build -c release
  fi
fi

echo "==> Packaging ${OUT_APP} from ${BINARY_PATH}..."
rm -rf "${OUT_APP}"
mkdir -p "${OUT_APP}/Contents/MacOS" "${OUT_APP}/Contents/Resources"

cp "${BINARY_PATH}" "${OUT_APP}/Contents/MacOS/${APP_NAME}"
if [[ -f "Assets/AppIcon.icns" ]]; then
  cp "Assets/AppIcon.icns" "${OUT_APP}/Contents/Resources/AppIcon.icns"
fi

cat > "${OUT_APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 AIYeon. All rights reserved.</string>
</dict>
</plist>
EOF

codesign --force --deep --sign - "${OUT_APP}" || true
chmod 755 "${OUT_APP}/Contents/MacOS/${APP_NAME}"

if [[ "${CREATE_DMG:-0}" == "1" ]]; then
  echo "==> Creating DMG installer: ${OUT_DMG}..."
  STAGE_DIR=$(mktemp -d /tmp/disklang-dmg-stage.XXXXXX)
  trap 'rm -rf "${STAGE_DIR}"' EXIT
  cp -R "${OUT_APP}" "${STAGE_DIR}/"
  ln -s /Applications "${STAGE_DIR}/Applications"
  rm -f "${OUT_DMG}"
  hdiutil create \
    -volname "${APP_NAME} ${VERSION}" \
    -srcfolder "${STAGE_DIR}" \
    -ov \
    -format UDZO \
    "${OUT_DMG}"
  echo "==> DMG ready: ${OUT_DMG}"
fi

echo "==> Done! App bundle created at: ${OUT_APP}"
