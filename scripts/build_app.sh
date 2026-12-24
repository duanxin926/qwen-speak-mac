#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="QwenSpeak"
INSTALL_DIR="/Applications"
NO_KILL=false

for arg in "$@"; do
  case "${arg}" in
    --no-kill) NO_KILL=true ;;
    *) INSTALL_DIR="${arg}" ;;
  esac
done

APP_BUNDLE="${INSTALL_DIR}/${APP_NAME}.app"
STAGING_BUNDLE="${ROOT_DIR}/.build/${APP_NAME}.app"

echo "[1/5] Ensuring local Python MLX virtual environment..."
if [[ ! -x "${HOME}/Library/Application Support/QwenSpeak/venv/bin/python" ]]; then
  bash "${SCRIPT_DIR}/install.sh" --venv-only
else
  echo "  -> Found existing venv at ~/Library/Application Support/QwenSpeak/venv"
fi

echo "[2/5] Building Swift 6 arm64 Release binary..."
cd "${ROOT_DIR}"
swift build -c release --arch arm64
BINARY_PATH="${ROOT_DIR}/.build/arm64-apple-macosx/release/${APP_NAME}"
if [[ ! -x "${BINARY_PATH}" ]]; then
  BINARY_PATH="${ROOT_DIR}/.build/release/${APP_NAME}"
fi
if [[ ! -x "${BINARY_PATH}" ]]; then
  echo "Error: compiled binary not found." >&2
  exit 1
fi

echo "[3/5] Generating macOS AppIcon.icns..."
ICON_PATH="${ROOT_DIR}/.build/AppIcon.icns"
swift "${SCRIPT_DIR}/generate_icon.swift" "${ICON_PATH}"

echo "[4/5] Assembling ${APP_NAME}.app bundle..."
rm -rf "${STAGING_BUNDLE}"
mkdir -p "${STAGING_BUNDLE}/Contents/MacOS"
mkdir -p "${STAGING_BUNDLE}/Contents/Resources/daemon"

cp "${BINARY_PATH}" "${STAGING_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${STAGING_BUNDLE}/Contents/MacOS/${APP_NAME}"

cp "${ICON_PATH}" "${STAGING_BUNDLE}/Contents/Resources/AppIcon.icns"
cp "${ROOT_DIR}/daemon/__init__.py" "${STAGING_BUNDLE}/Contents/Resources/daemon/"
cp "${ROOT_DIR}/daemon/text_cleaner.py" "${STAGING_BUNDLE}/Contents/Resources/daemon/"
cp "${ROOT_DIR}/daemon/protocol.py" "${STAGING_BUNDLE}/Contents/Resources/daemon/"
cp "${ROOT_DIR}/daemon/qwen_tts_daemon.py" "${STAGING_BUNDLE}/Contents/Resources/daemon/"
chmod +x "${STAGING_BUNDLE}/Contents/Resources/daemon/qwen_tts_daemon.py"

cat > "${STAGING_BUNDLE}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>QwenSpeak</string>
    <key>CFBundleExecutable</key>
    <string>QwenSpeak</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.duanxin.QwenSpeak</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>QwenSpeak</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAccessibilityUsageDescription</key>
    <string>QwenSpeak 需要辅助功能权限以在任意应用程序中获取您选中的文字并立即朗读。</string>
</dict>
</plist>
PLIST

echo "[5/5] Installing to ${APP_BUNDLE} and ad-hoc signing..."
mkdir -p "${INSTALL_DIR}"
# Only terminate existing instances when installing directly over /Applications/QwenSpeak.app
if [[ "${NO_KILL}" == "false" && "${INSTALL_DIR}" == "/Applications" ]]; then
  pkill -x "${APP_NAME}" 2>/dev/null || true
  pkill -f "qwen_tts_daemon.py" 2>/dev/null || true
  sleep 0.4
fi

rm -rf "${APP_BUNDLE}"
cp -R "${STAGING_BUNDLE}" "${APP_BUNDLE}"
codesign --force --deep --identifier com.duanxin.QwenSpeak --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "Successfully built and installed: ${APP_BUNDLE}"
