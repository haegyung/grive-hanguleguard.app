#!/bin/bash
set -e

# ==============================================================================
# Build Script for GriveHangulGuard.app (macOS Native GUI Management App)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_BUNDLE="$PROJECT_DIR/GriveHangulGuard.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "🔨 GriveHangulGuard.app 번들 빌드를 시작합니다..."

# 1. Clean previous bundles
rm -rf "$APP_BUNDLE" "$PROJECT_DIR/HangulGuard.app"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$CONTENTS_DIR/Helpers"

# 1.5 Build/Sync embedded Universal nfc_watcher helper binary (arm64 + x86_64, macOS 13.0+)
if [[ ! -f "$PROJECT_DIR/bin/nfc_watcher" ]] || [[ "$PROJECT_DIR/src/nfc_watcher.swift" -nt "$PROJECT_DIR/bin/nfc_watcher" ]] || ! lipo -archs "$PROJECT_DIR/bin/nfc_watcher" 2>/dev/null | grep -q "x86_64"; then
    echo "  -> Swift Universal 코어 엔진(nfc_watcher v2.2.0, arm64 + x86_64, macOS 13.0+) 컴파일 중..."
    mkdir -p "$PROJECT_DIR/bin" "$PROJECT_DIR/.build_tmp"
    swiftc -O -target arm64-apple-macos13.0 "$PROJECT_DIR/src/nfc_watcher.swift" -o "$PROJECT_DIR/.build_tmp/nfc_watcher_arm64"
    swiftc -O -target x86_64-apple-macos13.0 "$PROJECT_DIR/src/nfc_watcher.swift" -o "$PROJECT_DIR/.build_tmp/nfc_watcher_x86_64"
    lipo -create "$PROJECT_DIR/.build_tmp/nfc_watcher_arm64" "$PROJECT_DIR/.build_tmp/nfc_watcher_x86_64" -output "$PROJECT_DIR/bin/nfc_watcher"
    rm -rf "$PROJECT_DIR/.build_tmp"
fi
cp "$PROJECT_DIR/bin/nfc_watcher" "$CONTENTS_DIR/Helpers/nfc_watcher"
chmod +x "$CONTENTS_DIR/Helpers/nfc_watcher"

# 1.6 Embed Python SDK, LaunchAgent template, and QuickAction templates as pure data resources
if [[ -f "$PROJECT_DIR/src/hangulguard_ingress.py" ]]; then
    cp "$PROJECT_DIR/src/hangulguard_ingress.py" "$RESOURCES_DIR/hangulguard_ingress.py"
fi
if [[ -f "$PROJECT_DIR/launchd/com.grive.hangulguard.plist.template" ]]; then
    cp "$PROJECT_DIR/launchd/com.grive.hangulguard.plist.template" "$RESOURCES_DIR/com.grive.hangulguard.plist.template"
fi
if [[ -d "$PROJECT_DIR/services" ]]; then
    mkdir -p "$RESOURCES_DIR/QuickActions"
    for wf in "$PROJECT_DIR"/services/*.workflow; do
        [[ -d "$wf" ]] || continue
        wf_base="$(basename "$wf" .workflow)"
        mkdir -p "$RESOURCES_DIR/QuickActions/$wf_base"
        [[ -f "$wf/Contents/Info.plist" ]] && cp "$wf/Contents/Info.plist" "$RESOURCES_DIR/QuickActions/$wf_base/workflow_info.xml"
        [[ -f "$wf/Contents/document.wflow" ]] && cp "$wf/Contents/document.wflow" "$RESOURCES_DIR/QuickActions/$wf_base/document.wflow.xml"
    done
fi

# 2. Compile Universal SwiftUI App Binary (arm64 + x86_64, macOS 13.0+)
echo "  -> SwiftUI Universal 네이티브 바이너리(arm64 + x86_64, macOS 13.0+) 컴파일 중..."
mkdir -p "$PROJECT_DIR/.build_tmp"
COMMON_APP_FLAGS=(-O -framework SwiftUI -framework AppKit -framework CoreServices -lsqlite3)
swiftc "${COMMON_APP_FLAGS[@]}" -target arm64-apple-macos13.0 "$SCRIPT_DIR/src/main.swift" -o "$PROJECT_DIR/.build_tmp/GriveHangulGuard_arm64"
swiftc "${COMMON_APP_FLAGS[@]}" -target x86_64-apple-macos13.0 "$SCRIPT_DIR/src/main.swift" -o "$PROJECT_DIR/.build_tmp/GriveHangulGuard_x86_64"
lipo -create "$PROJECT_DIR/.build_tmp/GriveHangulGuard_arm64" "$PROJECT_DIR/.build_tmp/GriveHangulGuard_x86_64" -output "$MACOS_DIR/GriveHangulGuard"
rm -rf "$PROJECT_DIR/.build_tmp"

chmod +x "$MACOS_DIR/GriveHangulGuard"

# 2.5 Copy AppIcon & Resources
if [[ -f "$SCRIPT_DIR/Resources/AppIcon.icns" ]]; then
    echo "  -> Apple 네이티브 앱 아이콘(icns) 주입 중..."
    cp "$SCRIPT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
    cp "$SCRIPT_DIR/Resources/AppIcon_1024.png" "$RESOURCES_DIR/AppIcon.png"
fi

# 3. Create Info.plist
echo "  -> Info.plist 메타데이터 생성 중..."
cat << 'EOF' > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>GriveHangulGuard</string>
	<key>CFBundleIdentifier</key>
	<string>com.grive.hangulguard</string>
	<key>CFBundleName</key>
	<string>Grive한글가드</string>
	<key>CFBundleDisplayName</key>
	<string>Grive한글가드</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIconName</key>
	<string>AppIcon</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>2.2.0</string>
	<key>CFBundleVersion</key>
	<string>9</string>
	<key>CFBundleDevelopmentRegion</key>
	<string>ko</string>
	<key>CFBundleLocalizations</key>
	<array>
		<string>ko</string>
		<string>en</string>
	</array>
	<key>LSMinimumSystemVersion</key>
	<string>13.0</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
EOF

# 4. Create PkgInfo & Clean xattrs
echo -n "APPL????" > "$CONTENTS_DIR/PkgInfo"
xattr -cr "$APP_BUNDLE" 2>/dev/null || true

# 5. Code Signing (Auto-detect Developer ID for Permanent macOS TCC Stability, fallback Ad-hoc)
if command -v codesign >/dev/null 2>&1; then
    SIGN_ID="${GRIVE_CODESIGN_IDENTITY:-}"
    if [[ -z "$SIGN_ID" ]]; then
        if security find-identity -v -p codesigning 2>/dev/null | grep -q "ACD36185D15F5900A601FFDF7D9D65AD081B5F88"; then
            SIGN_ID="ACD36185D15F5900A601FFDF7D9D65AD081B5F88"
        else
            SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/{print $2; exit}')"
        fi
    fi

    if [[ -n "$SIGN_ID" ]]; then
        echo "  -> Apple Developer ID 코드 서명 적용 중 (영구 TCC 식별자 고정)..."
        codesign --force --options runtime --timestamp --identifier "com.grive.hangulguard.daemon" --sign "$SIGN_ID" "$PROJECT_DIR/bin/nfc_watcher"
        codesign --force --options runtime --timestamp --identifier "com.grive.hangulguard.daemon" --sign "$SIGN_ID" "$CONTENTS_DIR/Helpers/nfc_watcher"
        codesign --force --options runtime --timestamp --identifier "com.grive.hangulguard" --sign "$SIGN_ID" "$MACOS_DIR/GriveHangulGuard"
        codesign --force --options runtime --timestamp --identifier "com.grive.hangulguard" --sign "$SIGN_ID" "$APP_BUNDLE"
        echo "  ✔ Developer ID 서명 완료 ($SIGN_ID)"
    else
        echo "  -> Apple Silicon Ad-hoc 코드 서명(codesign) 적용 중..."
        codesign -s - --force --identifier "com.grive.hangulguard.daemon" "$PROJECT_DIR/bin/nfc_watcher" >/dev/null 2>&1 || true
        codesign -s - --force --identifier "com.grive.hangulguard.daemon" "$CONTENTS_DIR/Helpers/nfc_watcher" >/dev/null 2>&1 || true
        codesign -s - --force --identifier "com.grive.hangulguard" "$APP_BUNDLE" >/dev/null 2>&1 || true
    fi
fi

echo "✅ GriveHangulGuard.app 번들 빌드가 완료되었습니다!"
echo "   경로: $APP_BUNDLE"
