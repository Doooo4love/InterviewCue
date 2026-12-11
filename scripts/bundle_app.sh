#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="InterviewCue"
DIST_DIR="${PROJECT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
PLIST_PATH="${CONTENTS_DIR}/Info.plist"

cd "${PROJECT_DIR}"

echo "[1/4] Building ${APP_NAME} (release)..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BINARY_PATH="${BIN_DIR}/${APP_NAME}"

if [[ ! -x "${BINARY_PATH}" ]]; then
    echo "Error: Built binary not found at ${BINARY_PATH}" >&2
    exit 1
fi

echo "[2/4] Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BINARY_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

cat > "${PLIST_PATH}" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>InterviewCue</string>
    <key>CFBundleExecutable</key>
    <string>InterviewCue</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.interviewcue</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>InterviewCue</string>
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
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>InterviewCue 需要访问麦克风以识别面试官或现场对话语音并实时生成口语提词。</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>InterviewCue 使用 macOS 系统语音识别将考官的实时提问转为文字并驱动本地 Agent 生成回答。</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>InterviewCue 仅通过系统录音通道捕获会议中面试官的语音用于实时口语提词，不会录制或保存屏幕画面。</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>InterviewCue 需要捕获系统音频以识别会议中面试官的实时提问。</string>
</dict>
</plist>
EOF

echo "[3/4] Code signing ${APP_BUNDLE}..."
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "${SIGN_IDENTITY}" ]]; then
    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if echo "${IDENTITIES}" | grep -q '"InterviewCue Local Dev"'; then
        SIGN_IDENTITY="InterviewCue Local Dev"
    else
        SIGN_IDENTITY="$(echo "${IDENTITIES}" | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -n 1 || true)"
    fi
fi

# Strip Finder/resource-fork xattrs right before codesign, otherwise iCloud/FileProvider
# re-attaches com.apple.FinderInfo and codesign fails with "detritus not allowed".
xattr -cr "${APP_BUNDLE}"
if [[ -n "${SIGN_IDENTITY}" ]]; then
    echo "Signing with identity: ${SIGN_IDENTITY}"
    codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
else
    echo "No local code-signing certificate found; using ad-hoc signature (-)."
    codesign --force --deep --sign - "${APP_BUNDLE}"
    echo "⚠️  Note: Ad-hoc signing changes cdhash on every rebuild. If macOS Screen Recording permission appears ON but still prompts, run: /usr/bin/tccutil reset ScreenCapture com.local.interviewcue"
fi

echo "[4/4] Verifying bundle signature..."
codesign -dv --verbose=2 "${APP_BUNDLE}" 2>&1

echo "✅ Bundled successfully: ${APP_BUNDLE}"
