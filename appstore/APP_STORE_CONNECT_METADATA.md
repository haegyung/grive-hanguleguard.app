# App Store Connect 등록 메타데이터 정본 (KO / EN)

이 문서는 Apple App Store Connect에 **Grive한글가드 (`com.grive.hangulguard`, v2.2.0, Build 9)** 를 등록할 때 그대로 복사·붙여넣기 할 수 있도록 글자 수 제한과 심사 규격에 맞춰 검증한 공식 리스팅 메타데이터입니다.

---

## 1. 공통 앱 정보 (General App Information)

| 항목 | 입력값 | 비고 |
| --- | --- | --- |
| **Bundle ID** | `com.grive.hangulguard` | Team ID `XYCW3PC8W6` |
| **SKU** | `GRIVE-HANGULGUARD-MAC-2026` | 내부 식별 코드 |
| **Version / Build** | `2.2.0` / `9` | Universal (`arm64` + `x86_64`), macOS 13.0 이상 |
| **Primary Language** | 한국어 (`Korean`) | 보조 언어: 영어 (`English - U.S.`) |
| **Primary Category** | 개발자 도구 (`Developer Tools`) | `public.app-category.developer-tools` |
| **Secondary Category** | 생산성 (`Productivity`) | 문서·압축 호환 유틸리티 |
| **Age Rating** | `4+` | 제한 콘텐츠 없음 |
| **Export Compliance** | `No` (아니요) | `ITSAppUsesNonExemptEncryption = false` |
| **App Privacy** | **데이터 수집 안 함 (`Data Not Collected`)** | 네트워크 권한 없음 · 외부 전송 0 바이트 |
| **Copyright** | `2026 Gyungman Go (ThePrometheus)` | 저작권자 표기 |
| **Support URL** | `https://github.com/haegyung/grive-hanguleguard.app/issues` | 공개 이슈 및 기술 지원 |
| **Marketing URL** | `https://github.com/haegyung/grive-hanguleguard.app` | 공식 오픈 문서 및 기술 백서 |
| **Privacy Policy URL** | `https://haegyung.github.io/grive-hanguleguard.app/privacy_policy.html` | `docs/privacy_policy.html` 정본 |

---

## 2. 한국어 스토어 리스팅 (`ko`)

### 앱 이름 (30자 제한 — 현재 10자)
```text
Grive한글가드
```

### 부제 / Subtitle (30자 제한 — 현재 26자)
```text
한글 자모 분리(NFD) · ZIP 깨짐 방어
```

### 프로모션 텍스트 / Promotional Text (170자 제한 — 현재 137자)
```text
macOS 한글 파일명 자모 분리(ㅎㅏㄴㄱㅡㄹ), Windows 전달용 ZIP 압축 한글 깨짐, AI·RAG 파이프라인 토큰 비용 팽창(+94%)을 외부 네트워크 전송 없이 100% 온디바이스 POSIX 엔진으로 실시간 방어합니다.
```

### 키워드 / Keywords (100자 제한, 쉼표 구분·공백 없음 — 현재 66자)
```text
한글,자모분리,NFD,NFC,유니코드,파일명,자소분리,윈도우,압축,ZIP,깨짐,인코딩,클라우드,개발자,RAG,토크나이저
```

### 앱 설명 / Description (4,000자 제한)
```text
Mac에서 저장한 한글 파일이 Windows 동료에게 전달되거나 웹·클라우드·Git·AI 파이프라인으로 넘어갈 때 'ㅎㅏㄴㄱㅡㄹ.pdf'처럼 자모가 흩어지거나 외계어로 깨진 경험이 있으신가요?

macOS 파일시스템(APFS/HFS+)은 한글 파일명을 초성·중성·종성으로 해체한 NFD(9바이트/음절) 규격으로 기록하는 반면, Windows·Linux·웹 표준·LLM 토크나이저는 완성형 NFC(3바이트/음절)를 기대합니다. Grive한글가드는 이 근본적인 운영체제 간 유니코드 단절을 커널 수준에서 투명하게 해결하는 네이티브 macOS 유틸리티입니다.

[주요 기능]

1. 보안 범위 보호 금고 & 실시간 FSEvents 자모 결합
• 작업 폴더나 클라우드 동기화 폴더를 열기 패널(⌘O) 또는 드래그 앤 드롭으로 등록하면, macOS 재부팅 후에도 Security-Scoped Bookmark로 안전하게 실시간 감시합니다.
• 파일이 생성·이름 변경되는 즉시 POSIX 원시 카탈로그(opendir/readdir) 바이트를 검증하여, 자모가 분리된 NFD 파일명을 원자적 2단계 저널링으로 완성형(NFC)으로 결합합니다.
• iCloud·클라우드 드라이브의 미다운로드 스텁(SF_DATALESS) 파일을 사전 식별하여 불필요한 강제 다운로드를 유발하지 않습니다.

2. 재압축 없는 초고속 Windows 호환 Clean ZIP (0x0800) 수복
• macOS 기본 압축으로 생성된 ZIP 파일은 UTF-8 언어 인코딩 플래그(Bit 11, 0x0800)가 누락되어 Windows 탐색기에서 한글이 깨집니다.
• Grive한글가드는 내부 압축 페이로드를 단 1바이트도 재압축하거나 훼손하지 않고, ZIP 구조(EOCD -> Central Directory -> Local File Header)만 정밀 파싱하여 0x0800 UTF-8 플래그 주입, 내부 파일명 NFC 변환, __MACOSX 및 .DS_Store 정크 제거를 즉시 수행합니다.

3. AI 엔지니어링 파이프라인 위생 감사 & 비파괴 Strict NFC 본문 정화
• NFD 자모 분리는 LLM 바이트 수준 BPE 토크나이저에서 한글 토큰 수를 부풀리고, RAG 벡터 검색 재현율 저하와 [가-힣]+ 정규식 필터 우회를 일으킵니다.
• Grive한글가드는 NFKC의 부작용(한국어 호환자모 'ㅋㅋㅋ' 파괴 및 수학 위첨자 'E=mc²' 손상)을 원천 배제하고 오직 표준 Strict NFC만 적용하여 마크다운·코드·데이터셋 본문을 안전하게 정화합니다.
• 데이터 엔지니어링을 위한 Dual-Handle JSON 매니페스트(SHA-256 정규 경로 + 원시 POSIX 헥사 핸들) 내보내기를 지원합니다.

4. 컨테이너 안전 POSIX 자가진단 & 로컬 SQLite3 감사 원장
• 첫 실행 즉시 폴더 추가 없이도 5단계 POSIX·APFS·ZIP·유니코드 무결성을 검증할 수 있는 자가진단 엔진과 실시간 유니코드 바이트 실험실을 내장하고 있습니다.
• 모든 변환 영수증은 외부 전송 없이 로컬 SQLite3 감사 원장에만 투명하게 기록됩니다.

5. 완벽한 프라이버시 (Zero Network · App Sandbox)
• 네트워크 권한 요청 0건, 외부 서버 전송 0바이트, 광고·추적 SDK 0개로 설계된 순수 온디바이스 네이티브 Swift 애플리케이션입니다.
```

### 새로운 기능 / What's New in This Version (`2.2.0`)
```text
• Apple App Sandbox 보안 범위 북마크 금고(Security-Scoped Vault) 및 드래그 앤 드롭 폴더·ZIP 즉시 수복 지원
• 실시간 유니코드 UTF-8 바이트(NFC vs NFD) 및 NFKC 비파괴 검증 실험실 탑재
• 재압축 없는 구조적 Clean ZIP (0x0800 UTF-8 플래그 + 내부 파일명 NFC + __MACOSX 제거) 엔진 고도화
• 메뉴 막대 상주 가드('한') 및 macOS 로그인 시 자동 시작(SMAppService) 지원
```

---

## 3. English Store Listing (`en-US`)

### App Name (30 chars max — 16 chars)
```text
GriveHangulGuard
```

### Subtitle (30 chars max — 29 chars)
```text
Fix macOS Hangul NFD & ZIPs
```

### Promotional Text (170 chars max — 158 chars)
```text
Eliminate broken Korean NFD filenames, unreadable macOS-to-Windows ZIP archives, and +94% AI tokenizer byte inflation with a 100% offline POSIX native engine.
```

### Keywords (100 chars max — 89 chars)
```text
hangul,korean,nfd,nfc,unicode,filename,zip,windows,encoding,mojibake,rag,tokenizer,devops
```

### Description
```text
Have your Korean filenames ever broken into detached Jamo characters when shared from macOS to Windows, Linux, Git, cloud drives, or AI/RAG pipelines?

macOS stores filenames in canonically decomposed NFD UTF-8 (9 bytes per Hangul syllable), whereas Windows, Linux, web servers, and modern LLM tokenizers expect precomposed NFC UTF-8 (3 bytes per syllable). GriveHangulGuard bridges this cross-platform Unicode gap with a zero-network, in-process Darwin POSIX engine built natively in Swift.

[Key Features]

1. Security-Scoped Protected Vault & Real-Time FSEvents Guard
• Add project or cloud-synced folders via Open Panel (Cmd+O) or drag-and-drop. Persistent Security-Scoped Bookmarks protect your folders across restarts inside the Apple App Sandbox.
• Direct POSIX opendir/readdir byte inspection bypasses Cocoa path illusions, atomically normalizing NFD filenames to strict NFC while skipping cloud-evicted SF_DATALESS placeholders.

2. Zero-Recompression Clean ZIP (0x0800) Structural Repair
• Standard macOS ZIP archives omit General Purpose Bit 11 (0x0800), causing mojibake on Windows Explorer.
• GriveHangulGuard parses EOCD -> Central Directory -> Local File Headers directly—injecting the 0x0800 UTF-8 flag, normalizing internal filenames to NFC, and stripping __MACOSX / .DS_Store clutter without touching or recompressing a single payload byte.

3. AI Pipeline Unicode Hygiene & Non-Destructive Strict NFC Purifier
• Decomposed NFD text inflates Byte-Level BPE token counts, degrades RAG retrieval recall, and bypasses [가-힣]+ syllable regex filters.
• Uses Strict NFC only (never destructive NFKC), preserving Korean expressive Compatibility Jamo ('ㅋㅋㅋ' U+314B) and mathematical superscripts ('E=mc²') while exporting SHA-256 Dual-Handle JSON manifests.

4. Instant On-Device Self-Test, Byte Forensics Lab & SQLite3 Ledger
• Test 5-stage POSIX NFD->NFC, APFS lookup illusion, 0x0800 ZIP patching, and NFKC immunity immediately on first launch inside the sandbox container.
• Menu Bar status guard ('한'), SMAppService Launch-at-Login, and 100% offline privacy (Zero network entitlements, zero analytics).
```

---

## 4. App Review 심사관 안내문 (App Review Notes — Copy & Paste)

```text
Thank you for reviewing GriveHangulGuard (native macOS developer & file-compatibility utility).

GriveHangulGuard operates 100% locally inside the Apple App Sandbox with ZERO network access and ZERO account sign-in required.

How to verify core functionality in under 30 seconds:

1. Instant Zero-Setup Engine Verification (No external folders needed):
   - Launch the app and select the 3rd sidebar item: "POSIX 자가진단 · 감사 원장" (POSIX Self-Test & Audit Ledger).
   - Click "POSIX 왕복 자가진단 실행" (Run POSIX Round-Trip Self-Test).
   - The app immediately creates a genuine decomposed NFD Korean filename and a test .zip archive inside its own sandbox temporary container, normalizes them to NFC + UTF-8 0x0800, verifies Strict NFC preservation of 'ㅋㅋㅋ' and 'E=mc²', and logs the receipt in the local SQLite3 table.

2. Live Unicode Byte & NFKC Forensics Lab:
   - Select the 2nd sidebar item: "AI 위생 감사 · 본문 정화".
   - Type or edit Korean text in the bottom forensics playground to inspect real-time NFC vs. NFD UTF-8 hex bytes and syllable counts.

3. User-Selected Folder & ZIP Protection (Guideline 2.4.5 App Sandbox):
   - Select the 1st sidebar item: "보호 금고 · 실시간 감시".
   - Click "보호 폴더 추가" (Cmd+O) or drag-and-drop any test folder or .zip file to grant user-selected NSOpenPanel / Security-Scoped Bookmark access and run real-time FSEvents NFC protection or instant 0x0800 ZIP repair.
   - Closing the main window (Cmd+W) keeps the lightweight "한" Menu Bar Guard accessible in the macOS status bar; click the Dock icon or choose "대시보드 열기" to reopen.
```
