<p align="center">
  <img src="app/Resources/AppIcon.svg" alt="GriveHangulGuard v2.2 App Icon" width="128" height="128" />
</p>

<h1 align="center">Grive한글가드 (GriveHangulGuard) v2.2</h1>

<p align="center">
  <strong>macOS APFS 한글 자모 분리(<code>ㅂㅗㄱㅗㅅㅓ</code>) 방지 · AI 파이프라인(토크나이저·KV 캐시·RAG·보안) NFC 입구 정화 올인원 솔루션</strong><br/>
  Pure Swift 6.4 네이티브 POSIX 엔진(<code>nfc_watcher</code>) · gRive × xsDesignSystems 네이티브 SwiftUI 앱(<code>GriveHangulGuard.app</code>) · Developer ID 영구 TCC 서명 · Finder 빠른 동작 · AI 위생 CLI
</p>

<p align="center">
  <a href="docs/AI_ENGINEERING_REPORT.md"><strong>논문 &amp; AI 공학 실측 리포트 (Exp 1–6)</strong></a> ·
  <a href="docs/MACOS_UNICODE_SYSTEMS_MANUAL.md">macOS 시스템 &amp; SW 공학 매뉴얼</a> ·
  <a href="docs/storytelling_film.html">8편 스토리텔링 필름</a> ·
  <a href="docs/brand_identity_kit.html">브랜드 아이덴티티 키트</a>
</p>

---

## 🧠 왜 AI 시대에 macOS NFD → NFC 정규화가 치명적인가?

기존에는 macOS NFD 자모 분리를 주로 "윈도우로 보낼 때 파일명이 깨지는 UI 불편"으로만 보았습니다. 그러나 `macOS 27.2 APFS / Python 3.14.5 / Unicode 16.0.0` 실측 검증([AI 공학 리포트 원문](docs/AI_ENGINEERING_REPORT.md) · [인터랙티브 스토리텔링 필름](docs/storytelling_film.html)) 결과, macOS NFD는 현대 AI 시스템 전 계층에서 **조용한 5중 장애**를 일으킵니다.

| 계층 | 실측 현상 (NFC ➔ NFD) | AI 파이프라인 실전 영향 |
|---|---|---|
| **APFS & DB 착시** | `os.path.exists(NFC) == True`, 그러나 `readdir()/os.listdir()`는 NFD 영구 보존 | 로컬 테스트 통과 착시, Python `dict` 조회 실패(`False`), SQLite/벡터 DB `PRIMARY KEY` 2행 중복 적재 |
| **토크나이저 (BBPE/SP)** | `faster-whisper-small` **`63 → 423` (`6.71×`)**, `mpnet-v2` **`3.38×` (`16 <unk>`)** | 컨텍스트 한도·비용 폭증, HF Rust `Precompiled`(#2116)가 라틴어 `é`만 합성해 영어 QA는 통과하고 한국어 실전에서만 붕괴 |
| **추론 KV 프리픽스 캐시** | `Token #4`에서 최초 분기 → SGLang(`page=1`) **`93.7%`** · vLLM(`block=16`) **`100%`** 무효화 | 프리픽스 캐시 미스 연쇄, GPU Prefill 재연산 및 TTFT 지연 폭증 |
| **다국어 RAG 검색** | `mpnet-base-v2` APFS 50% 혼재(`N=10`) 시 Terminal(NFC) 5/5 `#1`, **Finder(NFD)만 `#10` 추락** (자기유사도 `0.3053`, 공개 재현 벤치마크 `0.1068`) | 파일 업로드 경로(Finder vs Terminal)만으로 사내 핵심 문서가 검색 결과에서 실종 |
| **보안 가드레일 양면 붕괴** | 정규식 `[가-힣]+` **`10/10 → 0/10` (100% 우회)** · `DeBERTa-v3` Rust/ONNX 스큐 **`0.42%/1.76% → 99.87%` (`17~19 [UNK]`, OOD 통제 포함)** | 규칙 필터는 공격자를 통과시키고, 배포 `tokenizer.json` 스큐는 `[UNK]` 폭발로 분류기 판정을 전복 |
| **NFKC 성급한 처방의 함정** | `NFKC`는 `E = mc² → mc2` 변조 + **`ㅋㅋㅋ (U+314B)`를 NFD 조합용 초성(`U+110F`)으로 역변환** | 수식·인용 원문 비가역 손실 + 한국어 호환 자모 정규식 `/[ㄱ-ㅎ]/` 전면 파괴 (**반드시 Strict NFC만 사용**) |

---

## 🎯 v2.2 핵심 개선 및 엔지니어링 원리

```mermaid
flowchart LR
    S["앱 첫 실행 / install.sh\n(권한 승인 & 자동 부트스트래퍼)"] -->|"check-permissions\n+ bootstrap"| A["맥 사용자 전체 영역\n($HOME + ~/Library/CloudStorage 내부)"]
    A --> B["Grive한글가드 v2.2\nPOSIX opendir/readdir + 분할 FSEvents + kqueue\n(OS·캐시·마운트 루트 커널 격리)"]
    B -->|"1. 초기 전수 수복 & 실시간 수복\n(SF_DATALESS·심볼릭·NAME_MAX 방어)"| C["순수 NFC 파일명\n(APFS 카탈로그 바이트 검증)"]
    B -->|"2. 구조적 ZIP 재작성\n(EOCD→CD→LFH)"| D["클린 NFC ZIP\n(내부 파일명 NFC + 0x0800 + 찌꺼기 소거)"]
    B -->|"3. AI 입구 정화\n(ai-audit · normalize-text · manifest)"| E["AI 파이프라인 투입 안전\n(RAG·KV 캐시·SQLite·보안·Git)"]
```

### 0-A. 설치 직후 권한 승인 · 원클릭 부트스트래핑 · 초기 전수 NFC 정규화 (`bootstrap` & 첫 실행 마법사)
* **독립 `.app` 첫 실행 자동 온보딩 시트**: `GriveHangulGuard.app`을 `/Applications`에 설치하고 처음 열면 **권한 승인 및 부트스트래핑 마법사**가 자동 실행되어 ① 전체 디스크 접근 권한(FDA)·보호 폴더 권한을 2초 주기로 실시간 감지하고, ② 원클릭으로 CLI 7종·Finder 빠른 동작 2종·Git `core.precomposeUnicode=true`·Zsh `COMBINING_CHARS`·`LaunchAgent` 상주 데몬을 자동 등록한 뒤, ③ **설치 직후 기존 전체 사용자 영역(`$HOME` + `~/Library/CloudStorage` 내부)의 분리된 한글 파일명을 즉시 전수 NFC로 정규화**하고 향후 생성 파일의 상시 실시간 보호까지 한 번에 완료합니다.
* **터미널 원클릭 설치(`make install` / `./install.sh` / `nfc_watcher bootstrap`)**: CLI 설치 시에도 동일하게 권한 점검 ➔ 부트스트래핑 ➔ 기존 전체 영역 초기 전수 NFC 수복 ➔ 상주 데몬 `POSIX readdir()` 자가 진단까지 자동 수행합니다.

### 0. 사용자 전체 영역 기본 보호 (`$HOME` + `~/Library/CloudStorage` 내부) & OS 안전 경계 자동 격리
* **v2.1 기본 감시·스캔 범위 확장**: 기존 `Desktop/Downloads/Documents` 3개 폴더 한정을 넘어, **사용자 홈 전체(`$HOME`)와 모든 클라우드·워크스페이스 스토리지(`~/Library/CloudStorage/*` 내부)**를 기본값으로 상시 보호합니다(`nfc_watcher config reset-default`).
* **커널 `FSEventStreamSetExclusionPaths` + POSIX 이중 경계 방어**:
  * `~/Library/*` 시스템 컨테이너(Mail·Messages·Safari·Containers·Caches·TCC DB 등 — 단 `~/Library/CloudStorage` 내부는 허용), `$HOME/.*` 최상위 숨김 런타임 캐시(`~/.cache`, `~/.local`, `~/.config`, `~/.codex`, `~/.claude`, `~/.cargo`), `~/Applications`, `~/VM`, `/System` 등은 커널 이벤트 제외 및 POSIX 경계 필터(`isProtectedOSBoundary`)로 원천 격리합니다.
  * `fileproviderd`가 관리하는 `~/Library/CloudStorage/<마운트명>` 및 `/Volumes/<볼륨명>` **마운트 루트 디렉터리 자체**는 절대 이름 변경하지 않고 내부 파일·하위 폴더(프로젝트 내부 `.claude/worktrees` 포함)만 안전하게 NFC로 수복합니다.

### 1. APFS `exists()` 착시 제거 ➔ 순수 POSIX `opendir()` / `readdir()` / `lstat()` 직결
* **v1.x의 숨은 결함 교정**: APFS는 조회 시 정규화 무관(`exists(NFC) == True`)이므로, `FileManager.fileExists`나 `Path(nfc).name`으로는 디스크의 실제 NFC 여부를 판정할 수 없습니다.
* **v2.0 해결**: 탐색·수복·자가 진단 전 구간에서 **POSIX `opendir()`/`readdir()` + inode 대조**로 디스크 카탈로그 원시 UTF-8 바이트를 직접 검증합니다.
* **CloudStorage `SF_DATALESS` (`0x40000000`) 선제 필터**: iCloud Drive·gRive 축출 플레이스홀더를 `lstat().st_flags`로 사전 감지해 불필요한 클라우드 다운로드나 I/O 정지를 원천 차단합니다.
* **심볼릭 링크·별도 inode 충돌 방어**: 심볼릭 링크를 무단 변경하지 않으며, 대소문자/정규화 민감 볼륨에서 동일 NFC 이름의 별도 파일(`st_ino` 불일치)이 이미 존재할 경우 덮어쓰기를 차단하고 감사 장부에 기록합니다.

### 2. 구조적 ZIP 파서/재작성기 (`rewriteZipToCleanNFC`) ➔ 내부 NFD 파일명까지 NFC 변환
* **v1.x의 한계 교정**: 기존 선형 바이트 스캔(`PK\x03\x04`)은 기존 Finder 압축 ZIP 내부의 NFD 파일명을 그대로 두었고, 압축 데이터 내부에 우연히 `PK\x03\x04` 시그니처가 들어 있을 때 페이로드 오염 위험이 있었습니다.
* **v2.0 해결**: `EOCD(PK\x05\x06) → Central Directory(PK\x01\x02) → Local File Header(PK\x03\x04)` 오프셋을 구조적으로 파싱해 **압축 페이로드는 단 1바이트도 건드리지 않으면서** 내부 NFD 파일명을 **순수 NFC UTF-8**로 재작성하고, `0x0800` 플래그 각인 및 `.DS_Store` / `__MACOSX/` 제거를 원자적으로 수행합니다.

### 3. 엄격한 NFC 전용 불변식 (Strict NFC-Only — NFKC 금지)
* 모든 파일명·ZIP 엔트리·텍스트 본문 정화는 UAX #15 **NFC (`precomposedStringWithCanonicalMapping`)**만 적용합니다.
* `ㅋㅋㅋ (U+314B)`, `E = mc² (U+00B2)`, `①`이 NFKC에 의해 `U+110F`나 `mc2`로 변조되지 않음을 `self-test`와 허메틱 테스트에서 상시 단언합니다.

### 4. AI 파이프라인 위생 CLI & 감사 도구 4종 신규 추가 (Zero-Dependency)
* **`ai-audit [paths...] [--content] [--json] [--strict]`**: 파일명 NFD·UTF-8 바이트 팽창률·`[가-힣]+` 정규식 우회 위험·문서 본문(MD/JSON/코드) 조합용 자모 오염·NFKC 민감/역오염 파일·Git `core.precomposeUnicode` 상태를 일괄 진단합니다. `--strict`는 오염 감지 시 `Exit Code 2`를 반환해 CI/CD 게이트로 즉시 사용할 수 있습니다.
* **`normalize-text [--in-place] [--dry-run] [--json] <paths... | ->`**: RAG 청크·Markdown·JSON·프롬프트 본문의 NFD 자모를 엄격 NFC로 원자적 정화합니다. `-` 파이프 모드로 셸/에이전트 파이프라인에 직결할 수 있습니다.
* **`manifest <dir> [--json]`**: `canonical_nfc`(AI/DB/보안 키용)와 `raw_os_handle_hex`(OS `open()`/SMB I/O용)를 분리한 **Dual-Handle Ingress 매니페스트** JSON을 방출합니다.
* **`self-test [--dir <path>] [--json]`**: APFS `exists()` 착시에 속지 않는 POSIX `readdir()` 라운드트립과 NFKC 함정 면역(`ㅋㅋㅋ`, `E=mc²`)을 즉시 실측 검증합니다.

### 5. SQLite3 감사 장부 안정성 보강
* `sqlite3_bind_text`의 임시 C 문자열 바인딩을 모두 `SQLITE_TRANSIENT`로 교정하고 `sqlite3_busy_timeout(3000)`을 적용했습니다.
* `GRIVE_HANGUL_GUARD_STATE_DIR` / `GRIVE_HANGUL_GUARD_CONFIG_DIR` / `GRIVE_HANGUL_GUARD_NO_NOTIFY=1` 환경변수로 테스트 시 라이브 SQLite DB 오염 `0`회를 보장합니다.

---

## 네이티브 GUI 앱 (`GriveHangulGuard.app` v2.2) & 브랜드 아이덴티티

* **gRive × xsDesignSystems 브랜드 통합 ([브랜드 아이덴티티 키트](docs/brand_identity_kit.html))**: `gRive` macOS 공증 드라이브와 동일한 세라믹 스쿼클·옵시디언 볼트·페트롤 틸/셀라돈 에메랄드 구조 프레임을 공유하고, 순수 스위스 격자 벡터로 설계한 완성형 **`한`(NFC)** 글리프와 우하단 검증 실 배지로 앱 아이콘(`app/Resources/AppIcon.svg` ➔ Chrome Headless ➔ `AppIcon.icns`)을 재구축했습니다.
* **라이트/다크 자동 적응 SwiftUI (`GriveBrandTheme`)**: 절제 곡률(`2pt / 4pt / 6pt`), 무이모지(`I_ai == 0.0`), 고대비 APCA 토큰으로 전면 리디자인했습니다.
* **AI 파이프라인 위생 감사 카드**: 기본 폴더 또는 임의 AI/RAG 프로젝트 폴더를 선택해 파일명·본문 NFD 오염, 정규식 우회, NFKC 민감 파일, `SF_DATALESS` 건너뜀 수치를 즉시 확인하고 원클릭으로 **본문 NFC 안전 정화** 및 **Git `core.precomposeUnicode = true`**를 설정합니다.
* **POSIX 실측 자가 진단**: APFS `exists()` 착시 없이 실제 디스크 카탈로그(`readdir`) 바이트가 NFD → NFC로 전환되었는지 정직하게 검증합니다.
* **독립 번들 헬퍼 내장 & 영구 Developer ID 서명**: `GriveHangulGuard.app/Contents/Helpers/nfc_watcher`를 번들에 포함하며, 빌드·설치 스크립트가 Apple Developer ID 인증서를 자동 탐지해 고정 TCC 식별자(`com.grive.hangulguard` / `com.grive.hangulguard.daemon`)로 서명합니다(재빌드 후에도 전체 디스크 접근 권한 유지).
* **실시간 보호 · Auto-Clean ZIP · Deep Scan HUD · SQLite3 감사 장부 · 권한 점검** 통합 제공.

```bash
open GriveHangulGuard.app
```

---

## 💻 CLI 사용법 (BusyBox 멀티콜 지원)

```bash
# 0. 설치 직후 권한 승인 상태 진단 및 원클릭 전체 영역 부트스트래핑 (초기 전수 NFC 정규화 포함)
./bin/nfc_watcher check-permissions
./bin/nfc_watcher bootstrap

# 1. AI 파이프라인 위생 감사 (파일명 + 본문 + Git precompose + CI 엄격 게이트)
./bin/nfc_watcher ai-audit --content .
./bin/nfc_watcher ai-audit --content --json --strict ./docs

# 2. RAG/프롬프트 텍스트 엄격 NFC 정화 (ㅋㅋㅋ·E=mc² 보존, stdin 파이프 지원)
./bin/nfc_watcher normalize-text --dry-run ./docs
./bin/nfc_watcher normalize-text --in-place ./docs
cat prompt.txt | ./bin/nfc_watcher normalize-text -

# 3. Dual-Handle Ingress 매니페스트 생성 (canonical_nfc + raw_os_handle)
./bin/nfc_watcher manifest ./docs --json

# 4. POSIX readdir() 기반 자가 진단 & NFKC 함정 검증
./bin/nfc_watcher self-test

# 5. 기존 폴더 POSIX 바텀업 전수 수복 & 기존 Finder ZIP 구조적 NFC 패치
./bin/nfc_watcher scan --dry-run ~/Documents
./bin/nfc_watcher patch-zip ~/Desktop/파인더_압축본.zip

# 6. Git macOS 한글 경로 설정 및 사용자 전체 영역 기본 감시 경로 적용
./bin/nfc_watcher config fix-git
./bin/nfc_watcher config reset-default
./bin/nfc_watcher config add-path ~/Projects
```

### Python AI / RAG / MCP 서버 내장용 Ingress SDK (`src/hangulguard_ingress.py`)
외부 의존성 없이 모든 Python 백엔드에 즉시 임베딩할 수 있는 반부패 계층(Anti-Corruption Layer)을 함께 제공합니다.

```python
from src.hangulguard_ingress import (
    strict_nfc,              # UAX #15 Strict NFC (ㅋㅋㅋ·ㅎㅏㄴ·E=mc² 보존, preserve_cjk_compat 옵션)
    scan_dual_handle,        # POSIX scandir + SF_DATALESS 방어 Dual-Handle(canonical_nfc / raw_os_path)
    atomic_normalize_filename,  # Darwin renamex_np(RENAME_EXCL) 원자적 NFC 수복
    write_clean_utf8_zip,    # NFC 파일명 + PKWARE 0x0800 UTF-8 플래그 보장 ZIP 생성
    verify_tokenizer_parity, # Python AutoTokenizer vs Rust/ONNX tokenizer.json CI 스큐 게이트
)
```

---

## 🚀 빌드 · 테스트 · 설치

### 로컬 빌드 · 아이콘 생성 · 12-Act 허메틱 테스트 (Zero Live Touch)
```bash
# 순수 SVG 마스터 -> Chrome Headless -> 10종 iconset -> AppIcon.icns 재생성
make icon

# Swift v2.2 바이너리 + GriveHangulGuard.app 번들 빌드 및 자동 Developer ID(또는 Ad-hoc) 서명
make all

# 12-Act 밀폐형 시뮬레이션 테스트 (13/13 Acts · 12/12 Invariants · 독립 .app 부트스트랩 + OS 경계 보호 + Python 3.14 ResourceWarning 게이트)
make sim

# AI 공학 리포트 표준·APFS·NFKC 및 로컬 캐시 모델(Exp 1–6) 재현 검증
make verify-report

# 현재 저장소 자체 AI 위생 감사
make audit

# 허메틱 테스트 + 라이브 바탕화면 FSEvents 데몬 POSIX readdir() 실측 테스트
make test
```

### 시스템 설치 및 제거
```bash
# 원클릭 설치 (bin/nfc_watcher, 심볼릭 링크 6종, Finder 빠른 동작 2종, launchd 데몬)
make install

# 완전 제거
make uninstall
```

> 공식 Apple Developer ID 서명·공증(Notarized)·티켓 스테이플링(Stapled)이 완료된 최신 설치 파일(`GriveHangulGuard.dmg`, `GriveHangulGuard-v2.0.0-notarized.zip`, `SHA256SUMS.txt`)은 **[GitHub Releases (v2.0.0)](https://github.com/haegyung/grive-hanguleguard.app/releases/tag/v2.0.0)**에서 바로 다운로드해 Gatekeeper 경고 없이 실행할 수 있습니다. 소스에서 직접 공증 패키지를 재생성하려면 `scripts/notarize_app.sh`를 실행합니다.

---

## 프로젝트 구조

```text
grive-hanguleguard.app/
├── README.md                                  # v2.2 프로젝트 문서
├── CITATION.cff                               # GitHub 학술 인용 메타데이터 (BibTeX / APA 자동 생성)
├── Makefile                                   # icon / build / app / sim / verify-report / audit / test / install
├── install.sh / uninstall.sh                  # Developer ID 서명 및 POSIX 자가 진단 설치·제거기
├── GriveHangulGuard.app/                      # 네이티브 SwiftUI 앱 (Helpers/nfc_watcher 내장)
├── app/
│   ├── build_app.sh                           # SwiftUI 번들 + 헬퍼 통합 빌더 & Developer ID 서명
│   ├── Resources/
│   │   ├── AppIcon.svg                        # gRive × HangulGuard 벡터 아이콘 정본
│   │   ├── AppIcon_1024.png / AppIcon.icns    # Chrome Headless + iconutil 10종 해상도 아이콘
│   │   └── AppIcon.iconset/
│   └── src/main.swift                         # gRive × xsDesignSystems SwiftUI GUI
├── bin/
│   └── nfc_watcher                            # 컴파일된 Swift 6.4 arm64 단일 바이너리 (v2.2.0)
├── src/
│   ├── nfc_watcher.swift                      # POSIX 데몬 + 구조적 ZIP + AI 감사/정화/매니페스트 엔진
│   └── hangulguard_ingress.py                 # Zero-Dependency Python AI Ingress SDK & CLI (manifest/nfc-stdin/fix/zip)
├── docs/
│   ├── AI_ENGINEERING_REPORT.md               # 학술 논문 겸 AI 공학 실측 리포트 정본 (KO/EN Abstract · Exp 1–6 · BibTeX)
│   ├── MACOS_UNICODE_SYSTEMS_MANUAL.md        # macOS(OS X) 커널·매뉴얼 및 SW 공학 대처 가이드
│   ├── brand_identity_kit.html                # /visual-authoring 브랜드 아이덴티티 & 디자인 시스템 키트
│   └── storytelling_film.html                 # 8편 스토리텔링·기억 각인 인터랙티브 필름
├── tests/
│   ├── hermetic_subcutaneous_simulation.py    # 12-Act (13/13 Acts) Zero-Live-Touch 허메틱 시뮬레이션
│   ├── reproduce_ai_engineering_report.py     # Exp 1–6 표준·APFS·로컬 5모델 완전 재현 스위트
│   └── live_daemon_smoke.py                   # 라이브 FSEvents 데몬 POSIX readdir() 검증
├── services/                                  # Finder 우클릭 빠른 동작 (.workflow 2종)
├── scripts/
│   ├── generate_icns.py                       # AppIcon.svg -> Chrome Headless -> sips/iconutil 생성기
│   └── notarize_app.sh                        # Apple Developer ID 공증·스테이플링 스크립트
└── launchd/
    └── com.grive.hangulguard.plist.template
```

## 🛡️ 라이선스

이 프로젝트는 **Creative Commons Attribution-NonCommercial 4.0 International (CC BY-NC 4.0)** 라이선스를 따릅니다.

* **비영리 목적**: 자유롭게 복제, 배포, 전시, 공연 및 2차적 저작물 작성이 가능합니다.
* **저작자 표시**: 원작자(`고경만 AKA 해경 ( Go, Gyungman AKA haegyung )`) 및 프로젝트 출처를 명시해야 합니다.
* **상업적 이용 불가**: 영리 목적의 상업적 이용 및 재판매는 허용되지 않습니다.
