#!/bin/bash
set -e

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

APP_NAME="SubVoice"
PKG_ROOT="/tmp/subvoice-pkg-root"
APP_BUNDLE="${PKG_ROOT}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
BUILD_DIR="/tmp/subvoice-build"
PKG_OUT="${PROJECT_DIR}/SubVoice-Universal.pkg"

echo "🔨 [1/4] Building universal release binary (arm64 + x86_64) with SwiftPM..."
rm -rf "${BUILD_DIR}"
swift build --build-path "${BUILD_DIR}-arm64" -c release --arch arm64
swift build --build-path "${BUILD_DIR}-x86_64" -c release --arch x86_64

mkdir -p "${BUILD_DIR}/release"
BIN_PATH="${BUILD_DIR}/release/${APP_NAME}"
lipo -create \
    "${BUILD_DIR}-arm64/release/${APP_NAME}" \
    "${BUILD_DIR}-x86_64/release/${APP_NAME}" \
    -output "${BIN_PATH}"

echo "📦 [2/4] Creating macOS .app bundle directory structure..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}"
mkdir -p "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

# Copy lightweight app resources only (models live in Application Support)
cp "${PROJECT_DIR}/Sources/SubVoice/Resources/AppIcon.icns" "${RESOURCES_DIR}/"
cp "${PROJECT_DIR}/Sources/SubVoice/Resources/silero_server.py" "${RESOURCES_DIR}/"
cp "${PROJECT_DIR}/Sources/SubVoice/Resources/mac_bridge_server.py" "${RESOURCES_DIR}/"

echo "📝 [3/4] Generating Info.plist..."
cat << 'EOF' > "${CONTENTS_DIR}/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleExecutable</key>
    <string>SubVoice</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.antigravity.subvoice</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SubVoice</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.9.2</string>
    <key>CFBundleVersion</key>
    <string>12</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>SubVoice требует доступ к записи экрана для распознавания субтитров игры.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>SubVoice требует доступ к системному аудио для надёжного отключения звука PS Remote Play.</string>
</dict>
</plist>
EOF

echo "🔏 [4/5] Code signing the .app bundle..."
if security find-identity -v -p codesigning | grep -q "SubVoice Signer"; then
    codesign --force --deep --sign "SubVoice Signer" "${APP_BUNDLE}"
    echo "✅ Signed with persistent certificate: SubVoice Signer"
else
    codesign --force --deep --sign - "${APP_BUNDLE}"
    echo "⚠️ SubVoice Signer not found, signed ad-hoc"
fi

echo "📦 [5/5] Building SubVoice-Universal.pkg..."
cat << 'EOF' > /tmp/subvoice-comp.plist
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
	<dict>
		<key>BundleHasStrictIdentifier</key>
		<true/>
		<key>BundleIsRelocatable</key>
		<false/>
		<key>BundleIsVersionChecked</key>
		<true/>
		<key>BundleOverwriteAction</key>
		<string>upgrade</string>
		<key>RootRelativeBundlePath</key>
		<string>SubVoice.app</string>
	</dict>
</array>
</plist>
EOF

cat << 'EOF' > /tmp/subvoice-dist.xml
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>SubVoice</title>
    <options customize="never" require-scripts="false" hostArchitectures="x86_64,arm64"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <choices-outline>
        <line choice="default">
            <line choice="com.antigravity.subvoice.pkg"/>
        </line>
    </choices-outline>
    <choice id="default"/>
    <choice id="com.antigravity.subvoice.pkg" visible="false">
        <pkg-ref id="com.antigravity.subvoice.pkg"/>
    </choice>
    <pkg-ref id="com.antigravity.subvoice.pkg" version="1.9.2" onConclusion="none">SubVoice-component.pkg</pkg-ref>
</installer-gui-script>
EOF

pkgbuild --root "${PKG_ROOT}" --component-plist /tmp/subvoice-comp.plist --install-location /Applications --scripts "${PROJECT_DIR}/scripts/pkg_scripts" --identifier com.antigravity.subvoice.pkg --version 1.9.2 /tmp/SubVoice-component.pkg
productbuild --distribution /tmp/subvoice-dist.xml --package-path /tmp "${PKG_OUT}"

echo "🎉 SUCCESS: SubVoice-Universal.pkg built successfully at:"
echo "${PKG_OUT}"
