#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# GriveHangulGuard — Mac App Store (MAS) Universal Build & Signed .pkg Pipeline
# - Output App: dist/mas/GriveHangulGuard.app (NEVER touches /Applications!)
# - Output Pkg: dist/GriveHangulGuard-MAS.pkg
# - Archs: Universal Binary (arm64 + x86_64, macOS 13.0+)
# - Entitlements: App Sandbox + Security-Scoped Bookmarks (Guideline 2.4.5)
# - Privacy Manifest: Contents/Resources/PrivacyInfo.xcprivacy (ITMS-91053)
# ==============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="GriveHangulGuard"
MAS_BUILD_DIR="$ROOT_DIR/dist/mas"
APP_BUNDLE="$MAS_BUILD_DIR/${APP_NAME}.app"
PKG_OUT="$ROOT_DIR/dist/${APP_NAME}-MAS.pkg"
TMP_ARCH_DIR="$MAS_BUILD_DIR/.arch_tmp"

MAS_APP_CERT="${GRIVE_MAS_APP_IDENTITY:-C94E584021C5859F47DCFBD2792FACF497040F60}"
MAS_PKG_CERT="${GRIVE_MAS_PKG_IDENTITY:-95C5C07195FC14E28FD81983DC6CE38ACA52E2EF}"

echo "========================================================================"
echo "  Grive한글가드 v2.2.0 (Build 9) — Mac App Store (MAS) Release Builder"
echo "========================================================================"

rm -rf "$APP_BUNDLE" "$TMP_ARCH_DIR" "$PKG_OUT"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$TMP_ARCH_DIR"

COMMON_SWIFT_FLAGS=(
    -O
    -parse-as-library
    -framework SwiftUI
    -framework AppKit
    -framework CoreServices
    -framework ServiceManagement
    -framework UniformTypeIdentifiers
    -lsqlite3
)

echo "[1/7] Apple Silicon (arm64-apple-macos13.0) 컴파일 중..."
swiftc "${COMMON_SWIFT_FLAGS[@]}" \
    -target arm64-apple-macos13.0 \
    "$ROOT_DIR/app/src/MASSandboxApp.swift" \
    -o "$TMP_ARCH_DIR/${APP_NAME}_arm64"

echo "[2/7] Intel (x86_64-apple-macos13.0) 컴파일 중..."
swiftc "${COMMON_SWIFT_FLAGS[@]}" \
    -target x86_64-apple-macos13.0 \
    "$ROOT_DIR/app/src/MASSandboxApp.swift" \
    -o "$TMP_ARCH_DIR/${APP_NAME}_x86_64"

echo "[3/7] Universal Binary (arm64 + x86_64) 병합 중..."
lipo -create \
    "$TMP_ARCH_DIR/${APP_NAME}_arm64" \
    "$TMP_ARCH_DIR/${APP_NAME}_x86_64" \
    -output "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
rm -rf "$TMP_ARCH_DIR"
chmod 755 "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

ARCHS_FOUND="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/${APP_NAME}")"
echo "      Universal 아키텍처 확인: ${ARCHS_FOUND}"

echo "[4/7] MAS 번들 리소스 · Info.plist · PrivacyInfo.xcprivacy 패키징 중..."
cp "$ROOT_DIR/appstore/Info-MAS.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/appstore/PrivacyInfo.xcprivacy" "$APP_BUNDLE/Contents/Resources/PrivacyInfo.xcprivacy"
cp "$ROOT_DIR/app/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
if [ -f "$ROOT_DIR/app/Resources/AppIcon_1024.png" ]; then
    cp "$ROOT_DIR/app/Resources/AppIcon_1024.png" "$APP_BUNDLE/Contents/Resources/AppIcon.png"
fi
printf "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

# Optional embedded.provisionprofile auto-detection
shopt -s nullglob
PROFILES=( "$ROOT_DIR"/appstore/profiles/*.provisionprofile )
shopt -u nullglob
if [ "${#PROFILES[@]}" -gt 0 ]; then
    cp "${PROFILES[0]}" "$APP_BUNDLE/Contents/embedded.provisionprofile"
    echo "      Mac App Store Provisioning Profile 내장 완료: $(basename "${PROFILES[0]}")"
else
    echo "      [안내] appstore/profiles/*.provisionprofile 미감지 — Xcode Automatic Signing Archive 시 자동 생성·내장됩니다."
fi

echo "[5/7] Apple App Review 2.4.5 금지 심볼 정적 감사 및 xattr 정리 중..."
FORBIDDEN_PATTERNS=("launchctl" "LaunchAgents" "Privacy_AllFiles" "/bin/bash" "install.sh" ".gitconfig" ".zshrc")
for pat in "${FORBIDDEN_PATTERNS[@]}"; do
    if strings "$APP_BUNDLE/Contents/MacOS/${APP_NAME}" | grep -Fq "$pat"; then
        echo "❌ [MAS 감사 실패] 금지된 비샌드박스 문자열 감지됨: $pat"
        exit 1
    fi
done
echo "      비샌드박스 금지 문자열 0건 검증 통과"

# Strip AppleDouble / Finder quarantine / extended attributes (prevents ITMS-91109)
xattr -cr "$APP_BUNDLE"

echo "[6/7] Apple Distribution 인증서 및 App Sandbox Entitlements 서명 중..."
if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$MAS_APP_CERT"; then
    codesign --force --timestamp \
        --entitlements "$ROOT_DIR/appstore/GriveHangulGuard-MAS.entitlements" \
        --sign "$MAS_APP_CERT" \
        "$APP_BUNDLE"
    codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
    echo "      Apple Distribution 코드 서명 검증 완료"
else
    echo "⚠️ Apple Distribution 인증서를 찾을 수 없어 로컬 Ad-hoc 샌드박스 서명으로 대체합니다."
    codesign --force -s - \
        --entitlements "$ROOT_DIR/appstore/GriveHangulGuard-MAS.entitlements" \
        "$APP_BUNDLE"
fi

echo "[7/7] Mac App Store 제출용 Installer Package (.pkg) 생성 중..."
if security find-identity -v 2>/dev/null | grep -Fq "$MAS_PKG_CERT"; then
    productbuild \
        --component "$APP_BUNDLE" /Applications \
        --sign "$MAS_PKG_CERT" \
        "$PKG_OUT"
    pkgutil --check-signature "$PKG_OUT"
    echo "========================================================================"
    echo "  ✅ MAS 빌드 및 서명 완료!"
    echo "  • App Bundle : $APP_BUNDLE"
    echo "  • Signed PKG : $PKG_OUT"
    echo "  • Xcode Proj : $ROOT_DIR/appstore/GriveHangulGuard.xcodeproj"
    echo "========================================================================"
else
    productbuild \
        --component "$APP_BUNDLE" /Applications \
        "$PKG_OUT"
    echo "⚠️ 3rd Party Mac Developer Installer 인증서 미감지로 미서명 .pkg가 생성되었습니다: $PKG_OUT"
fi
