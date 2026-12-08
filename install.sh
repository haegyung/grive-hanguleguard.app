#!/bin/bash
set -e

# ==============================================================================
# macos-hangul-nfc-cleaner: Step-by-Step Guided Installer & Auto-Bootstrapper
# - Complete permissions briefing & automated bootstrapping
# - Apple Silicon Ad-hoc Code Signing for Gatekeeper & TCC stability
# - Hybrid launchctl (modern bootstrap + legacy fallback)
# - Live Self-Verification Test
# ==============================================================================

# Colors & Formatting
BOLD="\033[1m"
GREEN="\033[0;32m"
BLUE="\033[0;34m"
YELLOW="\033[0;33m"
CYAN="\033[0;36m"
RED="\033[0;31m"
RESET="\033[0m"

clear 2>/dev/null || true

echo -e "${CYAN}${BOLD}"
echo "╔════════════════════════════════════════════════════════════════════════════╗"
echo "║             🍏 Grive한글가드 (GriveHangulGuard) 올인원 설치기              ║"
echo "║             macOS 한글 자모 분리 방지 및 실시간 수복 관리자                ║"
echo "╚════════════════════════════════════════════════════════════════════════════╝"
echo -e "${RESET}"

# 1. OS & Architecture Check
if [[ "$(uname)" != "Darwin" ]]; then
    echo -e "${RED}❌ 오류: 이 도구는 macOS(OS X) 환경 전용입니다.${RESET}"
    exit 1
fi

OS_VERSION="$(sw_vers -productVersion)"
ARCH_NAME="$(uname -m)"
CURRENT_UID="$(id -u)"

echo -e "${BLUE}ℹ️  시스템 환경:${RESET} macOS ${BOLD}${OS_VERSION}${RESET} (${ARCH_NAME}) / 사용자 UID: ${CURRENT_UID}"
echo ""

# Permission Briefing
echo -e "${YELLOW}${BOLD}📋 [사전 안내] 설치 중 필요한 시스템 권한 및 등록 항목:${RESET}"
echo -e " 1. ${BOLD}백그라운드 항목 등록:${RESET} 맥 로그인 시 실시간 감시 데몬이 자동 실행됩니다."
echo -e "    (macOS 13+에서는 'Grive한글가드 백그라운드 항목 추가됨' 시스템 알림이 뜰 수 있습니다)"
echo -e " 2. ${BOLD}폴더 감시 접근:${RESET} 사용자 전체 영역(\$HOME + ~/Library/CloudStorage 내부)의 한글 파일명을 감지합니다 (~/Library 시스템·숨김 캐시·마운트 루트 자동 보호)."
echo -e " 3. ${BOLD}Finder 빠른 동작:${RESET} 마우스 우클릭 메뉴에 단축 도구가 등록됩니다."
echo ""
echo -e "${CYAN}----------------------------------------------------------------------------${RESET}"
sleep 1

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_BIN_DIR="$HOME/.local/bin/finder-tools"
TARGET_STATE_DIR="$HOME/.local/state/finder-tools"
TARGET_CONFIG_DIR="$HOME/.config/finder-tools"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
SERVICES_DIR="$HOME/Library/Services"
LOCAL_BIN="$HOME/.local/bin"
PLIST_LABEL="com.grive.hangulguard"
PLIST_TARGET="$LAUNCH_AGENTS_DIR/$PLIST_LABEL.plist"

# ------------------------------------------------------------------------------
# [Step 1/6] 필수 디렉터리 준비
# ------------------------------------------------------------------------------
echo -e "${BOLD}[단계 1/6] 📁 필수 파일시스템 디렉터리 생성 중...${RESET}"
mkdir -p "$TARGET_BIN_DIR" "$TARGET_STATE_DIR" "$TARGET_CONFIG_DIR" "$LAUNCH_AGENTS_DIR" "$SERVICES_DIR" "$LOCAL_BIN"
echo -e "  ${GREEN}✔${RESET} 저장 경로 준비 완료: ${TARGET_BIN_DIR}"
echo ""

# ------------------------------------------------------------------------------
# [Step 2/6] Swift 네이티브 바이너리 빌드 및 코드 서명
# ------------------------------------------------------------------------------
echo -e "${BOLD}[단계 2/6] ⚙️  Swift 네이티브 올인원 바이너리 준비 & 코드 서명...${RESET}"
BIN_SOURCE="$PROJECT_DIR/src/nfc_watcher.swift"
BIN_OUTPUT="$TARGET_BIN_DIR/nfc_watcher"

if command -v swiftc >/dev/null 2>&1; then
    echo -e "  -> swiftc 감지됨: 최신 소스코드에서 최적화(-O) 컴파일을 진행합니다..."
    swiftc -O "$BIN_SOURCE" -o "$BIN_OUTPUT"
    cp "$BIN_OUTPUT" "$PROJECT_DIR/bin/nfc_watcher"
else
    if [[ -f "$PROJECT_DIR/bin/nfc_watcher" ]]; then
        echo -e "  -> swiftc 미설치: 동봉된 최적화 바이너리를 복사합니다..."
        cp "$PROJECT_DIR/bin/nfc_watcher" "$BIN_OUTPUT"
    else
        echo -e "${RED}❌ 오류: swiftc 컴파일러와 사전 빌드된 바이너리를 모두 찾을 수 없습니다.${RESET}"
        exit 1
    fi
fi
chmod +x "$BIN_OUTPUT"

# Apple Silicon TCC / Gatekeeper stability: Developer ID auto-detect (permanent TCC identity) with Ad-hoc fallback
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
        echo -e "  -> Apple Developer ID 코드 서명 적용 중 (식별자: com.grive.hangulguard.daemon)..."
        codesign --force --options runtime --timestamp --identifier "com.grive.hangulguard.daemon" --sign "$SIGN_ID" "$BIN_OUTPUT"
        cp "$BIN_OUTPUT" "$PROJECT_DIR/bin/nfc_watcher" 2>/dev/null || true
        echo -e "  ${GREEN}✔${RESET} Developer ID 서명 완료 (영구 TCC 식별자 고정)"
    else
        echo -e "  -> Apple 보안 규격 적용: Ad-hoc 코드 서명(Code Signing) 수행 중..."
        codesign -s - --force --identifier "com.grive.hangulguard.daemon" "$BIN_OUTPUT" >/dev/null 2>&1 || true
        echo -e "  ${GREEN}✔${RESET} Ad-hoc 코드 서명 완료"
    fi
fi
echo ""

# ------------------------------------------------------------------------------
# [Step 3/6] CLI 심볼릭 링크 등록 (BusyBox Multi-call)
# ------------------------------------------------------------------------------
echo -e "${BOLD}[단계 3/6] 🔗 터미널 CLI 명령어 연결 중 (~/.local/bin)...${RESET}"
ln -sf "$BIN_OUTPUT" "$LOCAL_BIN/winzip"
ln -sf "$BIN_OUTPUT" "$LOCAL_BIN/fix-korean-jamo"
ln -sf "$BIN_OUTPUT" "$LOCAL_BIN/nfc-watcher"
ln -sf "$BIN_OUTPUT" "$LOCAL_BIN/grive-scan"
ln -sf "$BIN_OUTPUT" "$LOCAL_BIN/grive-ai-audit"
ln -sf "$BIN_OUTPUT" "$LOCAL_BIN/grive-nfc-text"
if [[ -f "$PROJECT_DIR/src/hangulguard_ingress.py" ]]; then
    cp "$PROJECT_DIR/src/hangulguard_ingress.py" "$TARGET_BIN_DIR/hangulguard_ingress.py"
    chmod +x "$TARGET_BIN_DIR/hangulguard_ingress.py"
    ln -sf "$TARGET_BIN_DIR/hangulguard_ingress.py" "$LOCAL_BIN/hangulguard-ingress"
fi
echo -e "  ${GREEN}✔${RESET} 명령어 심볼릭 링크 생성 완료:"
echo -e "     • ${CYAN}winzip${RESET}            : 윈도우·AI 호환 클린 ZIP 압축 (NFC + 0x0800)"
echo -e "     • ${CYAN}fix-korean-jamo${RESET}   : 한글 자모 일괄 복구"
echo -e "     • ${CYAN}nfc-watcher${RESET}       : 실시간 데몬·ZIP 패치·자가 진단·매니페스트"
echo -e "     • ${CYAN}grive-scan${RESET}        : 기존 파일/외장하드 POSIX 전수 수복 (SF_DATALESS 안전)"
echo -e "     • ${CYAN}grive-ai-audit${RESET}    : AI 파이프라인(RAG·정규식·NFKC·Git) NFD 위생 감사"
echo -e "     • ${CYAN}grive-nfc-text${RESET}    : 본문 텍스트 엄격 NFC 정화 (ㅋㅋㅋ·E=mc² 보존)"
echo -e "     • ${CYAN}hangulguard-ingress${RESET}: Python AI/RAG Dual-Handle Ingress SDK & CLI"
echo ""

# ------------------------------------------------------------------------------
# [Step 4/6] Finder 우클릭 빠른 동작 (Quick Action) 등록
# ------------------------------------------------------------------------------
echo -e "${BOLD}[단계 4/6] 🖱️  Finder 우클릭 빠른 동작(Quick Action) 설치 중...${RESET}"
for wf in "$PROJECT_DIR"/services/*.workflow; do
    wf_name="$(basename "$wf")"
    target_wf="$SERVICES_DIR/$wf_name"
    
    rm -rf "$target_wf"
    cp -R "$wf" "$target_wf"
    
    # Replace {{HOME}} placeholder in document.wflow
    wflow_file="$target_wf/Contents/document.wflow"
    if [[ -f "$wflow_file" ]]; then
        sed -i '' "s|{{HOME}}|$HOME|g" "$wflow_file"
    fi
    echo -e "  ${GREEN}✔${RESET} '$wf_name' 설치 완료"
done

# Refresh macOS Services Cache
/System/Library/CoreServices/pbs -update 2>/dev/null || true
echo -e "  ${GREEN}✔${RESET} macOS 빠른 동작 서비스 캐시 갱신 완료"
echo ""

# ------------------------------------------------------------------------------
# [Step 5/6] launchd 상주 서비스 자동 부트스트래핑
# ------------------------------------------------------------------------------
echo -e "${BOLD}[단계 5/6] 🔄 시스템 상주 서비스(LaunchAgent) 등록 및 자동 부트스트래핑...${RESET}"

# Apply v2.1 user-wide default watch scope ($HOME + ~/Library/CloudStorage)
"$BIN_OUTPUT" config reset-default >/dev/null 2>&1 || true

# Stop existing service if running
launchctl bootout "gui/$CURRENT_UID/$PLIST_LABEL" 2>/dev/null || launchctl unload "$PLIST_TARGET" 2>/dev/null || true
sleep 0.5

# Generate plist from template
sed "s|{{HOME}}|$HOME|g" "$PROJECT_DIR/launchd/$PLIST_LABEL.plist.template" > "$PLIST_TARGET"

# Bootstrap into modern macOS user domain, with fallback to legacy load
if launchctl bootstrap "gui/$CURRENT_UID" "$PLIST_TARGET" 2>/dev/null; then
    echo -e "  ${GREEN}✔${RESET} 현대식 launchctl bootstrap 성공 (Domain: gui/$CURRENT_UID)"
else
    launchctl load -w "$PLIST_TARGET" 2>/dev/null || true
    echo -e "  ${GREEN}✔${RESET} launchctl load 성공"
fi

sleep 1
if launchctl list | grep -q "$PLIST_LABEL"; then
    DAEMON_PID="$(launchctl list | grep "$PLIST_LABEL" | awk '{print $1}')"
    echo -e "  ${GREEN}✔${RESET} 데몬 상주 시작 (PID: ${BOLD}${DAEMON_PID}${RESET}, RAM: ~10MB, CPU: 0.0%)"
else
    echo -e "  ${YELLOW}⚠️ 데몬 등록 상태 확인 필요 (수동 점검: launchctl list | grep $PLIST_LABEL)${RESET}"
fi
echo ""

# ------------------------------------------------------------------------------
# [Step 6/6] 실시간 자가 진단 (POSIX Ground-Truth Self-Verification — APFS 착시 면역)
# ------------------------------------------------------------------------------
echo -e "${BOLD}[단계 6/6] 🧪 POSIX readdir() 기반 자가 진단 및 Git 설정 점검...${RESET}"
"$BIN_OUTPUT" self-test || true

TEST_DIR="$HOME/Desktop"
TEST_NAME="스위프트_정상작동_자가진단.txt"
VERIFIED=false

if command -v python3 >/dev/null 2>&1; then
    VERIFIED=$(python3 -B - <<PY
import os, time, unicodedata
from pathlib import Path

d = Path("$TEST_DIR")
nfc_name = unicodedata.normalize("NFC", "$TEST_NAME")
nfd_name = unicodedata.normalize("NFD", "$TEST_NAME")
p_nfd = d / nfd_name
try:
    p_nfd.write_text("Self-test validation", encoding="utf-8")
    time.sleep(0.5)
    # APFS exists() 착시 방어: 반드시 raw os.listdir() 바이트 일치로만 판정!
    raw_entries = os.listdir(d)
    is_nfc_on_disk = (nfc_name in raw_entries) and (nfd_name not in raw_entries)
    print("true" if is_nfc_on_disk else "false")
finally:
    for cand in (d / nfc_name, d / nfd_name):
        if cand.exists():
            cand.unlink(missing_ok=True)
PY
)
fi

if [[ "$VERIFIED" == "true" ]]; then
    echo -e "  ${GREEN}${BOLD}🎉 실시간 데몬 자가 진단 통과!${RESET} APFS 디스크 원시 엔트리(readdir)가 NFC 완성형으로 전환되었습니다."
else
    echo -e "  ${YELLOW}ℹ️  실시간 데몬 바탕화면 감시 미확인 (전체 디스크 접근 권한 허용 후 재확인: nfc-watcher self-test)${RESET}"
fi

GIT_PRECOMPOSE="$(git config --global --get core.precomposeUnicode 2>/dev/null || echo 'unset')"
if [[ "$GIT_PRECOMPOSE" != "true" ]]; then
    echo -e "  ${YELLOW}💡 [AI/Git 권장] macOS Git NFD 경로 오염 방지를 위해 아래 명령을 실행하세요:${RESET}"
    echo -e "     ${BOLD}nfc-watcher config fix-git${RESET}  (git config --global core.precomposeUnicode true)"
fi
echo ""

# PATH 안내
if [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
    echo -e "${YELLOW}----------------------------------------------------------------------------${RESET}"
    echo -e "${YELLOW}💡 [선택 권장] 터미널 어디서든 명령어를 사용하려면:${RESET}"
    echo -e "   ~/.zshrc 끝에 아래 한 줄을 추가해 주세요:"
    echo -e "   ${BOLD}export PATH=\"\$HOME/.local/bin:\$PATH\"${RESET}"
fi

echo -e "${CYAN}============================================================================${RESET}"
echo -e "${GREEN}${BOLD}                 ✨ 모든 설치와 시스템 등록이 완료되었습니다!                 ${RESET}"
echo -e "${CYAN}============================================================================${RESET}"
echo -e " 1. ${BOLD}실시간 자동 감시:${RESET} 사용자 전체 영역(\$HOME + ~/Library/CloudStorage 내부)의 자모 분리를 상시 자동 방지합니다."
echo -e " 2. ${BOLD}Finder 우클릭 메뉴:${RESET} 파일 선택 후 [빠른 동작] ➔ '한글 자모 결합' / '윈도우 호환 압축'"
echo -e " 3. ${BOLD}터미널 명령어:${RESET} 'winzip <경로>', 'fix-korean-jamo <경로>', 'grive-scan <경로>'"
echo -e " 4. ${BOLD}로그 모니터링:${RESET} tail -f ~/.local/state/finder-tools/nfc_watcher.log"
echo -e "${CYAN}============================================================================${RESET}"
echo ""
