<div align="center">
  <img src="app/Resources/AppIcon.svg" alt="GriveHangulGuard App Icon" width="104" height="104" />

  <h1>Grive한글가드 (GriveHangulGuard) v2.2</h1>

  <p>
    <strong>macOS APFS 한글 자모 분리(<code>ㅂㅗㄱㅗㅅㅓ</code>) 상시 수복 및 AI 파이프라인 Strict NFC 입구 정화 엔진</strong><br/>
    Pure Swift 6.4 Darwin POSIX 데몬 · 네이티브 SwiftUI 관제 앱 · Python AI Ingress SDK · Apple 공증(Notarized) 서명
  </p>

  <p>
    <a href="#1-빠른-시작--설치-직후-권한-승인부터-전체-영역-정규화까지"><strong>빠른 시작</strong></a> ·
    <strong>한국어 논문</strong> (<a href="paper/GriveHangulGuard_Korean_Paper.pdf">PDF</a> / <a href="paper/GriveHangulGuard_Korean_Paper.html">HTML</a>) ·
    <strong>영문 논문</strong> (<a href="paper/GriveHangulGuard_arXiv_Preprint_Preview.pdf">PDF</a> / <a href="paper/GriveHangulGuard_English_Paper.html">HTML</a>) ·
    <strong>통계 검증 리포트</strong> (<a href="docs/STATISTICAL_VERIFICATION_REPORT.md">MD</a> / <a href="docs/statistical_verification_report.html">HTML</a>) ·
    <a href="docs/AI_ENGINEERING_REPORT.md">공학 리포트</a> ·
    <a href="docs/MACOS_UNICODE_SYSTEMS_MANUAL.md">시스템 매뉴얼</a> ·
    <a href="docs/storytelling_film.html">8편 필름</a> ·
    <a href="docs/brand_identity_kit.html">브랜드 키트</a> ·
    <a href="#학술-인용-bibtex">BibTeX</a>
  </p>
</div>

> **gRive 상위 생태계 하위 프로젝트**: `GriveHangulGuard`는 무자격증명 AI 안전 클라우드 드라이브 [**gRive**](https://grive.vibeworkplace.net/) (로컬 상위 프로젝트 [`../grive`](../grive/README.md) · `grive.vibeworkplace.net`)의 독립 하위 프로젝트로 개발·유지되며, gRive의 macOS 네이티브 앱(`Project/grive-swift`), MCP 컴패니언(`grive-companion`), Python AI 입구 계층과 동일한 UAX #15 Strict NFC 불변식을 공유합니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme-hero-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme-hero-light.svg" />
    <img alt="GriveHangulGuard Empirical Forensics: On-Disk NFD vs NFC and 5-Layer AI Pipeline Cascade" src="docs/assets/readme-hero-light.svg" width="1120" />
  </picture>
</p>

---

## 왜 AI에게 gRive의 Strict NFC가 중요한가 — 3가지 핵심 이유

1. **에이전트 경로 미스매치 · 중복 파일 생성 · Git/S3 키 충돌 방지**
   LLM이 생성하는 한국어 경로는 사실상 100% NFC(`계획서.md`)인 반면, macOS(Finder·ZIP 해제·외부 드라이브)에서 들어온 파일명은 NFD(`ㄱㅖㅎㅗㅣㄱㅅㅓ.md`)로 저장된 경우가 흔합니다. `git`, `ripgrep`, Python `os.listdir()` 문자열 비교, MCP JSON 경로 매칭, Linux 서버·S3/RustFS 오브젝트 키는 바이트 단위로 비교하기 때문에, 에이전트가 기존 파일을 못 찾거나(`ENOENT`) 같은 이름의 NFC 파일을 하나 더 만들어 파일이 조용히 이중화됩니다([§2 실측 참고](#2-문제-실측--왜-시각적으로-같은-한글이-ai-파이프라인을-붕괴시키는가)).
2. **토큰 낭비와 RAG·검색의 조용한 누락(Silent Retrieval Failure) 차단**
   NFD로 자소가 풀린 한글은 토크나이저에서 정상 NFC 한글 대비 토큰 수가 크게 늘어 컨텍스트와 비용을 소모합니다(`faster-whisper-small` `6.71×`, `mpnet-base-v2` `3.38× / 16 <unk>`, SGLang `93.7%`·vLLM `100%` KV 프리픽스 캐시 미스). 또한 사용자가 NFC로 `"회의록"`을 질의해도 로컬 인덱스(FTS/BM25/임베딩)에 NFD로 들어가 있으면 키워드 매칭이 통째로 빠지거나 임베딩 유사도가 떨어집니다(`mpnet-base-v2` 50% 혼재 시 Finder NFD `5/5` 최하위 `#10`, 정규식 `[가-힣]+` `100%` 우회).
3. **일반 정규화 스크립트와 다른 Strict NFC Only (NFKC 금지) 불변식**
   단순 스크립트들이 흔히 쓰는 `NFKC`는 `ㅋㅋㅋ`(`U+314B`→`U+110F`), `ㅎㅏㄴ`, `E=mc²`(`mc2`), `①`(`1`), 코드·수식 기호까지 변형해 원문과 코드를 훼손합니다. gRive의 `GriveHangulGuard`는 UAX #15 Strict NFC만 적용(NFKC 영구 금지)하고, 클라우드 스텁(`SF_DATALESS`)·심볼릭 링크·OS 경계 보호, inode 충돌 시 fail-closed(`renamex_np(RENAME_EXCL)`), `plan_sha256` 검증 및 `0600` Undo 원장까지 갖추어 AI 에이전트 앞단의 안전한 파일시스템 전처리 계층으로 쓸 수 있습니다([§3 해결 아키텍처](#3-해결-아키텍처--커널-격리-실시간-수복과-dual-handle-strict-nfc) 참고).

---

## 1. 빠른 시작 — 설치 직후 권한 승인부터 전체 영역 정규화까지

사용자 환경에 따라 **트랙 A — macOS 데스크톱 전체 영역 상시 보호** 또는 **트랙 B — Python AI·RAG·MCP 서버 입구 방어**를 30초 안에 적용할 수 있습니다.

### 트랙 A · macOS 데스크톱 및 클라우드 워크스페이스 상시 보호

`GriveHangulGuard.app`을 실행하거나 `make install`을 호출하면 **권한 승인 감지 ➔ 환경 부트스트래핑 ➔ 기존 전체 영역(`$HOME` + `~/Library/CloudStorage` 내부) 초기 전수 NFC 수복 ➔ 실시간 감시 데몬 가동**까지 단일 절차로 완료됩니다.

```bash
# 1) 빌드 + Developer ID 서명 + 시스템 설치 + 초기 전체 영역 NFC 정규화 + 상주 데몬 가동
git clone https://github.com/haegyung/grive-hanguleguard.app.git
cd grive-hanguleguard.app
make install

# 2) 네이티브 SwiftUI 관제 앱 실행 (첫 실행 시 권한 승인 & 부트스트래핑 마법사 자동 표시)
open /Applications/GriveHangulGuard.app
```

> **Apple 공증(Notarized) 설치 패키지**: 소스 빌드 없이 바로 설치하려면 [GitHub Releases](https://github.com/haegyung/grive-hanguleguard.app/releases) 배포본을 내려받거나 로컬에서 `./scripts/notarize_app.sh`로 스테이플링된 `dist/GriveHangulGuard.dmg`를 생성할 수 있습니다(`spctl --assess` 기준 `Notarized Developer ID`).

### 트랙 B · Python AI · RAG · MCP 서버 입구 반부패 계층 (`src/hangulguard_ingress.py`)

외부 패키지 의존성 없이(`Zero-Dependency`, Python 표준 라이브러리 전용) 모든 AI 인제스천 서버와 토크나이저 앞단에 즉시 내장할 수 있습니다.

```python
from src.hangulguard_ingress import (
    strict_nfc,                 # UAX #15 Strict NFC (ㅋㅋㅋ·ㅎㅏㄴ·E=mc² 원형 보존)
    scan_dual_handle,           # POSIX scandir + SF_DATALESS 방어 Dual-Handle 스캐너
    atomic_normalize_filename,  # Darwin renamex_np(RENAME_EXCL) 원자적 디스크 파일명 NFC 수복
    write_clean_utf8_zip,       # NFC 파일명 + PKWARE Bit 11(0x0800) 보장 클린 ZIP 생성
    verify_tokenizer_parity,    # Python AutoTokenizer vs Rust/ONNX tokenizer.json CI 스큐 게이트
)

# 1. 텍스트·프롬프트·RAG 청크 입구 정화 (NFKC 역오염 원천 차단)
clean_query = strict_nfc(raw_user_query)

# 2. OS 파일 핸들(raw_os_path)과 AI 정규 키(canonical_nfc) 분리 수집
for item in scan_dual_handle("./knowledge_base"):
    doc_key = item.canonical_nfc      # 벡터 DB PK · 임베딩 · 정규식 가드레일 키
    raw_bytes = open(item.raw_os_path, "rb").read()
```

---

## 2. 문제 실측 — 왜 시각적으로 같은 한글이 AI 파이프라인을 붕괴시키는가

기존에는 macOS 한글 자모 분리(NFD)를 주로 "윈도우 PC로 파일을 보낼 때 제목이 깨지는 화면상의 불편"으로만 다루었습니다. 그러나 `macOS 27.2 APFS · Python 3.14.5 · Unicode 16.0.0` 환경에서 오픈웨이트 5종 모델을 직접 구동해 계측한 결과([논문 & AI 공학 리포트 전문](docs/AI_ENGINEERING_REPORT.md) · [8편 인터랙티브 필름](docs/storytelling_film.html)), macOS NFD는 현대 AI 시스템 전 계층에서 **조용한 5중 연쇄 장애**를 일으킵니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme-empirical-matrix-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme-empirical-matrix-light.svg" />
    <img alt="5-Model Empirical Tokenizer Forensics Matrix: Latin NFD vs Hangul NFD" src="docs/assets/readme-empirical-matrix-light.svg" width="1120" />
  </picture>
</p>

| 계층 | 실측 현상 (NFC 기준선 ➔ macOS NFD 유입 시) | AI 파이프라인 실전 장애 |
| :--- | :--- | :--- |
| **APFS & SQLite 착시** | `os.path.exists(NFC) == True`이나 `readdir()`/`os.listdir()`는 NFD 바이트를 그대로 반환 | 로컬 단위 테스트는 통과하지만 Python `dict` 키 매칭 실패(`False`), SQLite·벡터 DB `PRIMARY KEY` 중복 적재 |
| **토크나이저 폭발** | `faster-whisper-small` **`63 ➔ 423 토큰 (6.71×)`**, `mpnet-base-v2` **`3.38× (16 <unk>)`** | 컨텍스트 한도 조기 소진 및 추론 비용 급증. HF Rust `Precompiled`(#2116)가 3바이트 라틴어(`é`)만 재결합해 영어 QA는 통과하고 한국어 실전에서만 붕괴 |
| **추론 KV 캐시 단절** | `Token #4`에서 최초 분기 ➔ SGLang(`page=1`) **`93.7%`**, vLLM(`block=16`) **`100%`** 미스 | 시스템 프롬프트·문서 프리픽스 캐시가 무효화되어 GPU Prefill 재연산 및 TTFT 지연 급증 |
| **다국어 RAG 실종** | `mpnet-base-v2` APFS 50% 혼재(`N=10`) 시 Terminal(NFC) `5/5` 1위, **Finder(NFD) `5/5` 최하위(`#10`)** | 동일 본문이라도 업로드 경로(Finder vs CLI)만으로 코사인 자기유사도가 `0.3053`(벤치마크 `0.1068`)으로 추락해 검색에서 실종 |
| **보안 가드레일 붕괴** | 정규식 `[가-힣]+` **`10/10 ➔ 0/10` (`100%` 우회)** · `DeBERTa-v3` ONNX 스큐 **`0.42% ➔ 99.87%`** | 규칙 기반 필터는 금지어를 놓치고, Python 학습(`NFC`) 대 Rust/ONNX 서빙(`tokenizer.json`) 불일치는 `17~19 [UNK]` 폭발로 판정을 왜곡 |
| **성급한 NFKC의 역설** | 전역 `NFKC`는 `E=mc² ➔ mc2` 변조 + **`ㅋㅋㅋ (U+314B)`를 조합용 초성 `U+110F`로 역오염** | 수식·인용 원문 비가역 훼손 및 `NFKC("ㅎㅏㄴ") ➔ "하+U+1102"` 파손 발생 (**반드시 Strict NFC만 적용**) |

### 2.1 왜 파일 이름이 곧 프롬프트인가 — 모델 내부 메커니즘과 실증 증명

AI 코딩 에이전트(`ls`/`find`/`glob`/`tool_result`)와 RAG(`Source: <파일명>` 청크 헤더) 환경에서는 **파일 이름이 매 턴 모델 입력 프롬프트로 직접 주입**됩니다. 모델은 글자 모양이 아니라 UTF-8 바이트만 보기 때문에, NFD 파일명이 프롬프트에 섞이면 내부 순전파 6단계 전체가 연쇄 왜곡됩니다([`tests/prove_filename_as_prompt.py`](tests/prove_filename_as_prompt.py)).

```text
[UTF-8 바이트 (+71%)] ➔ [1. Normalizer 뚫림] ➔ [2. Tokenizer 폭발 / <unk>] ➔ [3. W_E[id] 잡음 벡터] ➔ [4. KV 캐시·Attention 붕괴] ➔ [5. Pooling·RAG·도구 오작동]
```

* **1~3단계 (입력·토크나이저·임베딩)**: NFC `"한글"`(`6B`)이 NFD(`18B`)로 들어오면 `normalizer: null` BBPE나 HF Rust `Precompiled`(#2116) 사각지대를 통과한 뒤, 학습 코퍼스(NFC) 어휘 병합에 실패해 **1~2바이트 조각 토큰이나 `<unk>` ID**로 치환되고 임베딩 행렬 $W_E$의 비학습 잡음·상수 벡터를 조회하게 됩니다.
* **4~5단계 (KV 캐시·Attention·출력/도구)**: 첫 한글 파일명 토큰(`Token #29~31`)에서 ID 시퀀스가 갈라져 앞부분 KV 프리픽스 캐시가 무효화되고, 시퀀스 길이 팽창으로 Attention 거리가 늘어나며 `512`토큰 모델에서는 **뒤쪽 사용자 질문 자체가 절단**됩니다. 이어 LLM이 출력한 NFC 파일명 인자가 디스크의 NFD 목록과 바이트 불일치를 일으켜 도구 호출이 연쇄 실패합니다.

한국어 작업 폴더 20개 파일명을 실제 에이전트 프롬프트(`System + Workspace files + User`), RAG 헤더(`Source: <파일명>`), live APFS 도구 왕복에 투입해 실측(`python3 -B tests/prove_filename_as_prompt.py --with-models`)한 결과입니다.

| 실증 유입 경로 (20개 파일명만 NFC ➔ NFD 변경) | NFC 기준선 (정상) | macOS NFD 유입 시 (실측 악영향) |
| :--- | :--- | :--- |
| **1. `tool_result` 프롬프트 바이트 & BBPE** (`faster-whisper-small`) | `1,171 B` · **`534 토큰`** (`0 unk`) | **`2,005 B` (`+71.22%`)** · **`1,710 토큰` (`3.20×`)** — 파일명만으로 1,176토큰 낭비 |
| **2. `512`토큰 컨텍스트 한도 초과 & `<unk>` 오염** (`mpnet-v2` / `DeBERTa` ONNX) | `mpnet`: `424토큰` (`0 <unk>`, 한도 내)<br>`DeBERTa`: `457토큰` (`0 [UNK]`, 한도 내) | `mpnet`: **`732토큰` (`1.73×`, `62 <unk>`, 512 초과 절단)**<br>`DeBERTa tokenizer.json`: **`539토큰` (`139 [UNK]`, 512 초과)** |
| **3. KV 프리픽스 캐시 재사용률 급락** (`Token #29~31` 분기) | `100.0%` 캐시 적중 | SGLang(`page=1`): **`5.8% ~ 6.8%`** 적중 (`~94%` 미스)<br>vLLM(`block=16`): **`3.0% ~ 3.8%`** 적중 (`~97%` 미스) |
| **4. RAG 청크 헤더 (`Source: <파일명>`) 검색 실패** (`mpnet-base-v2`, `N=20`) | 코사인 `1.0000` · Top-1 **`20/20 (100%)`** | 평균 코사인 **`0.8734`** (`최저 0.7407`) · Top-1 **`14/20 (70.0%)`** (`30%` 누락) |
| **5. 에이전트 도구 왕복 · 메타데이터 · 가드레일 불일치** (`live APFS`, `N=20`) | `dict/SQLite/정규식` **`20/20 (100%)`** | `os.path.exists`: **`20/20` (APFS 착시)** vs `Python dict`/`SQLite WHERE`/`[가-힣]+`: **`0/20 (0%)`** |

### 2.2 실사용 파일시스템 · 3대 AI 에이전트 세션 통계 검증 (`7,069,577`회 스캔 · `122,407`턴)

실제 운영 중인 macOS 워크스테이션(`hangul_guard.db` `31`개 세션 · `3,101`건)과 타 프로젝트 실제 AI 에이전트 세션 `240`개 파일(`122,407`턴, 한글 포함 `30,504`턴; 한글가드 개발 스레드 제외)을 개입 완료 시점(`12/08 14:59:33 KST`) 전후로 교차 검정한 결과입니다([통계 검증 리포트 MD](docs/STATISTICAL_VERIFICATION_REPORT.md) · [순수 벡터 HTML](docs/statistical_verification_report.html) · [재현 스크립트](tests/verify_statistical_report.py)).

| 검증 축 | 실측 모수 | 개입 전 → 후 변화 | 통계 검정 ($p$-value · 효과 크기) |
| :--- | :--- | :--- | :--- |
| **전역 멱등 수렴 (H1)** | 3대 영역 `10`회 스캔 (`7,069,577`회) | `$HOME` `75→0`, `CloudStorage` `2,013→0`, `iCloud` `11→0` | `CloudStorage` $\log_{10} p = -593.39$, `HOME` $p = 2.64 \times 10^{-23}$ |
| **폴더 내 선택 판별 (H2)** | `iBooks` 한글 파일 `82`개 (`POSIX readdir`) | NFD `5/5` 수복 · 기존 NFC `77/77` `ctime` 무접촉 보존 | 민감도/특이도 `100%` ($p_{\text{Fisher}} = 3.67 \times 10^{-8}$) |
| **UTF-8 바이트 압축 (H3)** | 파일명 수복 `3,040`건 (`21,908`음절) | `220,709 B` → `122,906 B` (**`-44.31%`** · `-97,803 B`) | 평균 `42.49%` (SD `9.65%`) · Clean ZIP `53/53` (`100%`) |
| **AI 세션 NFD · 오류 감소 (H4)** | `Antigravity`·`Codex`·`Claude` (`122,407`턴) | 노출 `2.571% → 0.409%` · **동반 오류 `42 → 0건`** | 노출 `p = 4.09e-26` (CMH `p = 1.08e-20`) · 오류 `p = 0.00306` |

---

## 3. 해결 아키텍처 — 커널 격리 실시간 수복과 Dual-Handle Strict NFC

Grive한글가드 v2.2는 macOS `Foundation`의 고수준 경로 API가 가진 정규화 은폐 착시를 우회하고, 커널 이벤트 필터링부터 POSIX 저수준 원자적 수복, ZIP 바이너리 재작성, AI 서버 입구 감사까지 단일 무결성 파이프라인으로 연결합니다([macOS 시스템 & SW 공학 매뉴얼](docs/MACOS_UNICODE_SYSTEMS_MANUAL.md)).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme-architecture-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme-architecture-light.svg" />
    <img alt="GriveHangulGuard 4-Stage Systems and AI Ingress Architecture" src="docs/assets/readme-architecture-light.svg" width="1120" />
  </picture>
</p>

### 3.1 설치 직후 TCC 권한 진단과 5단계 원클릭 부트스트래핑 (`check-permissions` · `bootstrap`)
* **독립 `.app` 첫 실행 자동 온보딩 시트**: 앱을 `/Applications`에 배치하고 처음 실행하면 온보딩 마법사가 열려 전체 디스크 접근 권한(FDA) 및 보호 폴더 권한을 2초 주기로 실측하고, 승인 즉시 ① CLI 심볼릭 링크 7종 ② Finder 빠른 동작 2종 ③ Git `core.precomposeUnicode=true` 및 Zsh `COMBINING_CHARS` ④ `Interactive` QoS `LaunchAgent` 등록 ⑤ 기존 사용자 전체 영역 초기 전수 NFC 정규화를 일괄 수행합니다.
* **번들 자립형 배포**: `GriveHangulGuard.app/Contents/Helpers/nfc_watcher` 및 `Contents/Resources/` 내부에 빠른 동작 템플릿, `launchd` 템플릿, `hangulguard_ingress.py`를 모두 내장하여 저장소 클론 없이 `.app` 단독으로도 전체 부트스트래핑이 동작합니다.

### 3.2 사용자 전체 영역 기본 보호와 커널 0-노이즈 격리 (`0.0%` 유휴 CPU · `~9.5 MB` RAM)
* **`$HOME` + `~/Library/CloudStorage` 기본 포괄**: 기존 `Desktop`·`Downloads`·`Documents` 3개 폴더 제한을 넘어 사용자 홈 전체와 모든 클라우드·워크스페이스 스토리지 내부를 기본 감시·스캔 대상으로 보호합니다.
* **분할 `FSEvents` + 루트 `kqueue` 하이브리드 감시**: `$HOME` 직속 사용자 폴더별 분할 `FSEvents` 스트림과 `$HOME` 루트 디렉터리 `kqueue`(`O_EVTONLY`)를 결합해 백그라운드 캐시 I/O 폭풍을 커널 경계에서 차단합니다.
* **3ns ASCII 무할당 필터 & `O(1)` inode 매칭 & `NAME_MAX` 직결**: `UAX #15` 불변식에 기반한 `< 0x80` 바이트 즉시 스킵, `dirent.d_ino` 단일 패스 매칭, `208~255B` 장문 파일명용 `renamex_np(RENAME_EXCL)` 1단계 고속 경로로 시스템 부하를 제로에 수렴시켰습니다.

### 3.3 APFS `exists()` 착시 배제 및 OS 안전 경계 보호
* **순수 POSIX 카탈로그 검증**: `FileManager.fileExists`를 배제하고 `opendir()` / `readdir()` / `lstat()` 원시 UTF-8 바이트와 `st_ino` 대조만으로 실제 디스크 상태를 판정합니다.
* **다중 안전 경계(`isProtectedOSBoundary`)**: `~/Library/*` 시스템 컨테이너(`CloudStorage` 내부 제외), `$HOME/.*` 최상위 런타임 캐시(`.cache`, `.local`, `.config`, `.cargo` 등), `~/Applications`, `~/VM`, `fileproviderd` 마운트 루트 디렉터리 자체, 심볼릭 링크, `SF_DATALESS`(`0x40000000`) 클라우드 축출 스텁은 절대 건드리지 않습니다.

### 3.4 페이로드 무접촉 구조적 클린 ZIP 재작성기 (`rewriteZipToCleanNFC`)
* 선형 시그니처 검색 대신 `EOCD(PK\x05\x06) ➔ Central Directory(PK\x01\x02) ➔ Local File Header(PK\x03\x04)` 오프셋을 역추적합니다.
* 압축 데이터 페이로드는 단 1바이트도 재압축하거나 변형하지 않고, 내부 NFD 엔트리 파일명을 **순수 NFC UTF-8**로 치환하며 PKWARE `Bit 11 (0x0800)` 플래그 각인과 `__MACOSX/` · `.DS_Store` 제거를 원자적으로 처리합니다.

### 3.5 Strict NFC 전용 불변식과 무오염 SQLite3 감사 장부
* 모든 파일명·ZIP 엔트리·텍스트 정화는 오직 `UAX #15 Strict NFC`만 적용하며, `ㅋㅋㅋ (U+314B)`, `E = mc² (U+00B2)`, `①`의 원형 보존을 `self-test`로 상시 단언합니다.
* 모든 수복·보류·충돌 이력은 `SQLITE_TRANSIENT` 바인딩과 `busy_timeout(3000)`이 적용된 로컬 SQLite3 감사 장부에 기록되며, 허메틱 테스트는 환경변수 격리로 실사용 DB 오염 `0`건을 보장합니다.

---

## 4. 인터페이스 — 네이티브 SwiftUI 앱과 BusyBox 멀티콜 CLI

### 4.1 네이티브 macOS 관제 앱 (`GriveHangulGuard.app` v2.2)

`gRive × xsDesignSystems` 토큰([브랜드 아이덴티티 키트](docs/brand_identity_kit.html))을 기반으로 라이트·다크 모드에 자동 적응하며, 절제된 곡률(`2pt / 4pt / 6pt`), 무이모지(`I_ai == 0.0`), APCA 고대비 타이포그래피를 적용했습니다.

| 모듈 | 주요 제공 기능 |
| :--- | :--- |
| **온보딩 & 권한 진단** | 첫 실행 자동 부트스트래핑 시트, FDA·보호 폴더 TCC 실시간 감지, 데몬 헬스 영수증(`daemon_health.json`) |
| **실시간 보호 & 클린 ZIP** | 상주 데몬 토글, Finder 압축 시 클린 NFC ZIP 자동 변환, 감시 대상 폴더 관리 및 기본값 복원 |
| **AI 파이프라인 위생 카드** | 임의 AI/RAG 저장소의 파일명·본문 NFD 오염, 정규식 우회, NFKC 민감 파일 진단 및 원클릭 본문 NFC 정화 |
| **POSIX 실측 자가 진단** | APFS 착시를 배제한 실제 `readdir()` 바이트 라운드트립 및 NFKC 함정 면역 검증 |
| **SQLite3 감사 장부** | 실시간 파일명 수복·ZIP 패치·충돌 보호 내역 조회 및 영구 Developer ID 서명(`com.grive.hangulguard`) 유지 |

### 4.2 BusyBox 멀티콜 CLI 레퍼런스 (`nfc_watcher` · `~/.local/bin/grive-*`)

단일 `nfc_watcher` 바이너리는 실행 파일명(`argv[0]`)과 서브커맨드를 모두 인식합니다. `make install` 완료 시 `~/.local/bin/` 아래에 `grive-ai-audit`, `grive-normalize-text`, `grive-manifest`, `grive-self-test`, `grive-scan`, `grive-clean-zip` 심볼릭 링크가 함께 등록됩니다.

```bash
# 1. TCC 권한 진단 및 전체 영역 원클릭 부트스트래핑 (초기 전수 NFC 정규화 포함)
nfc_watcher check-permissions --json
nfc_watcher bootstrap

# 2. AI 파이프라인 위생 감사 (--strict 지정 시 오염 발견 즉시 Exit Code 2 반환 -> CI/CD 게이트)
grive-ai-audit --content .
grive-ai-audit --content --json --strict ./docs

# 3. RAG 청크·프롬프트·마크다운 본문 Strict NFC 정화 (ㅋㅋㅋ·E=mc² 보존, stdin 파이프 지원)
grive-normalize-text --dry-run ./docs
grive-normalize-text --in-place ./docs
cat raw_prompt.txt | grive-normalize-text -

# 4. Dual-Handle Ingress 매니페스트 방출 (canonical_nfc + raw_os_handle_hex)
grive-manifest ./docs --json

# 5. 기존 폴더 바텀업 전수 NFC 수복 · Finder ZIP 구조적 패치 · POSIX 자가 진단
grive-scan --dry-run ~/Documents
grive-clean-zip ~/Desktop/파인더_압축본.zip
grive-self-test

# 6. Git 한글 경로 표준화 및 사용자 전체 영역 기본 감시 범위 재적용
nfc_watcher config fix-git
nfc_watcher config reset-default
nfc_watcher config add-path ~/Projects
```

---

## 5. 공학적 검증 — 13-Act 밀폐 시뮬레이션과 5모델 재현 스위트

모든 변경 사항은 실사용 홈 디렉터리를 건드리지 않는 밀폐 샌드박스(`Zero-Live-Touch`)와 실제 오픈웨이트 모델 재현 스크립트로 검증됩니다.

| 검증 명령 | 검증 범위 및 합격 기준 |
| :--- | :--- |
| `make icon` | 순수 벡터 `app/Resources/AppIcon.svg` ➔ Chrome Headless 래스터화 ➔ 10종 해상도 `AppIcon.icns` 생성 |
| `make all` | Swift 6.4 `bin/nfc_watcher` 컴파일 + `GriveHangulGuard.app` 번들 조립 + Developer ID 자동 서명 |
| `make sim` | **13/13 Acts · 12/12 Invariants**: 245B `NAME_MAX` 경계, 심볼릭 링크·별도 inode 보호, 구조적 ZIP, `.app` 독립 부트스트랩, OS 경계 방어 |
| `make verify-report` | **Exp 1–6 완전 재현**: Unicode 16.0 표준 불변식, APFS 카탈로그 실측, 5대 모델 토크나이저·KV 캐시·RAG·가드레일 수치 검증 |
| `python3 -B tests/prove_filename_as_prompt.py --with-models` | **파일명=프롬프트 실증 재현**: `tool_result` 바이트(`+71.2%`)·토큰(`3.20×`)·`512` 초과·KV 캐시 미스·RAG 헤더(`70%`)·도구 불일치(`0/20`) 검증 |
| `python3 -B tests/verify_statistical_report.py` | **실사용 통계 원장 재검산**: `Fisher`·`Wilson 95% CI`·`Haldane OR`·`CMH` 층화 검정 및 JSON 해시 검증 |
| `make audit` | 현재 저장소 전체 파일명 및 문서·코드 본문 조합용 자모 오염 `0`건(`--content --strict`) 검증 |
| `make test` | 허메틱 시뮬레이션 + 라이브 FSEvents 상주 데몬 `POSIX readdir()` 엔드투엔드 스모크 테스트 |

```bash
# 전체 빌드 및 무결성 검증 일괄 실행
make all && make sim && make verify-report && make audit
```

---

## 6. 저장소 구조 · 학술 인용 · 라이선스

### 저장소 구조

```text
grive-hanguleguard.app/
├── README.md                                  # 프로젝트 아키텍처·실측·인터페이스 종합 문서 (v2.2.0)
├── CITATION.cff                               # 학술 인용 메타데이터 (GitHub Cite this repository 연동)
├── Makefile                                   # icon / build / app / mas / sim / verify-report / audit / test / install
├── install.sh / uninstall.sh                  # 권한 진단·부트스트래핑·초기 전수 수복 설치기 및 제거기
├── app/
│   ├── build_app.sh                           # Direct 에디션 SwiftUI 앱 번들 + 내장 헬퍼·Developer ID 서명
│   ├── Resources/AppIcon.svg                  # gRive × HangulGuard 스위스 격자 벡터 아이콘 정본
│   ├── src/main.swift                         # Direct 에디션 SwiftUI 앱 & 첫 실행 온보딩 마법사
│   └── src/MASSandboxApp.swift                # Mac App Store (MAS) 전용 100% App Sandbox 인프로세스 엔진
├── appstore/
│   ├── GriveHangulGuard.xcodeproj             # Xcode 2클릭 Archive & App Store Connect 배포 프로젝트
│   ├── Info-MAS.plist                         # MAS 번들 메타데이터 (Developer Tools · 비암호화 수출 규정)
│   ├── GriveHangulGuard-MAS.entitlements      # App Sandbox + Security-Scoped Bookmarks 최소 권한
│   ├── PrivacyInfo.xcprivacy                  # Apple 필수 프라이버시 매니페스트 (Zero Tracking · ITMS-91053 대응)
│   ├── APP_STORE_CONNECT_METADATA.md          # 국·영문 App Store Connect 등록 텍스트 & 심사관 안내문
│   ├── MAS_RELEASE_GUIDE.md                   # Mac App Store 패키징 아키텍처 및 업로드 가이드
│   └── screenshots/                           # 2880x1800 24-bit RGB(무알파) Retina 스크린샷 (국·영문 6종)
├── src/
│   ├── nfc_watcher.swift                      # Darwin POSIX 데몬 · 구조적 ZIP · AI 감사/정화/매니페스트 엔진
│   └── hangulguard_ingress.py                 # Zero-Dependency Python AI Ingress SDK & CLI
├── paper/
│   ├── GriveHangulGuard_Korean_Paper.html     # 독립형 한국어 웹 학술 논문 (라이트·다크 적응형 도표 + 실시간 바이트 실험기)
│   ├── GriveHangulGuard_English_Paper.html    # 독립형 영문 웹 학술 논문 (arXiv HTML / Distill 스타일)
│   ├── GriveHangulGuard_Korean_Paper.pdf      # 11페이지 2단 한국어판 학술 논문 PDF (국·영문 초록 및 한국어 벡터 도표)
│   ├── GriveHangulGuard_arXiv_Preprint_Preview.pdf # 11페이지 2단 영문 학술 논문 프리뷰 PDF
│   ├── grive-hangulguard-arxiv-source.tar.gz  # arXiv AutoTeX(pdflatex) 업로드 전용 평면 소스 패키지
│   ├── ARXIV_SUBMISSION_GUIDE.md              # arXiv 제출용 순수 ASCII 메타데이터 & 분류 가이드
│   ├── ko/                                    # 한국어 논문 LaTeX 정본 (main_ko.tex · 벡터 도표 PDF 3종)
│   └── arxiv/                                 # 영문 논문 LaTeX 정본 (main.tex · main.bbl · 벡터 도표 PDF 3종)
├── docs/
│   ├── STATISTICAL_VERIFICATION_REPORT.md     # 실사용 파일시스템(7.07M)·3대 AI 세션(122K턴) 통계 검증 정본
│   ├── statistical_verification_report.html   # xsDesignSystems 순수 벡터 도표 내장 통계 검증 웹 리포트
│   ├── AI_ENGINEERING_REPORT.md               # 논문 겸 AI 공학 실측 리포트 정본 (KO/EN Abstract · Exp 1–6)
│   ├── MACOS_UNICODE_SYSTEMS_MANUAL.md        # macOS 커널·파일시스템 매뉴얼 및 SW 공학 대처 가이드
│   ├── privacy_policy.html                    # 국·영문 개인정보 처리방침 (Zero Data Collection · On-Device)
│   ├── brand_identity_kit.html                # gRive × xsDesignSystems 브랜드 아이덴티티 키트
│   ├── storytelling_film.html                 # 8편 인터랙티브 스토리텔링 필름
│   └── assets/                                # GitHub README SVG 스테이지(6종) 및 통계 검증 JSON 영수증
├── tests/
│   ├── hermetic_subcutaneous_simulation.py    # 15/15 Acts · 14/14 Invariants 밀폐 시뮬레이션 (Direct + MAS + 범용 환경)
│   ├── reproduce_ai_engineering_report.py     # Exp 1–6 표준·APFS·5대 오픈웨이트 모델 재현 스위트
│   ├── prove_filename_as_prompt.py            # 파일명=프롬프트 토큰·512초과·KV캐시·RAG헤더·APFS 도구왕복 증명기
│   ├── verify_statistical_report.py           # Fisher·Wilson·CMH 통계 검증 영수증 단일 명령 재현기
│   └── live_daemon_smoke.py                   # 라이브 FSEvents 데몬 POSIX readdir() 실측 검증
├── services/                                  # Finder 우클릭 빠른 동작 (.workflow 2종)
├── scripts/
│   ├── build_mas.sh                           # Universal(arm64+x86_64) MAS 앱 번들 및 서명 .pkg 빌더
│   ├── generate_mas_screenshots.py            # 2880x1800 24-bit RGB Retina 스토어 스크린샷 생성기
│   ├── generate_icns.py                       # AppIcon.svg -> Chrome Headless -> iconutil 변환기
│   └── notarize_app.sh                        # Apple Developer ID 공증(notarytool) 및 스테이플링 자동화
└── launchd/
    └── com.grive.hangulguard.plist.template   # Interactive QoS 상시 보호 LaunchAgent 템플릿
```

### 학술 인용 (BibTeX)

이 소프트웨어 또는 macOS NFD의 AI 파이프라인 실측 분석([`docs/AI_ENGINEERING_REPORT.md`](docs/AI_ENGINEERING_REPORT.md))을 연구·기술 문서에 인용할 때 아래 서지 정보를 사용할 수 있습니다.

```bibtex
@software{go2026grivehangulguard,
  author       = {고경만 AKA 해경 ( Go, Gyungman AKA haegyung )},
  title        = {{GriveHangulGuard: Canonical NFC Ingress Hygiene and Empirical Analysis of macOS NFD Failures Across Modern AI Pipelines}},
  version      = {2.2.0},
  year         = {2026},
  month        = dec,
  url          = {https://github.com/haegyung/grive-hanguleguard.app},
  license      = {CC-BY-NC-SA-4.0}
}
```

### 라이선스

이 프로젝트는 **Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International (CC BY-NC-SA 4.0)** 라이선스를 따릅니다.

* **비영리 목적 허용**: 출처와 원작자를 명시하는 조건으로 자유롭게 복제, 배포, 전시 및 2차적 저작물 작성이 가능합니다.
* **저작자 표시**: 원작자(`고경만 AKA 해경 ( Go, Gyungman AKA haegyung )`) 및 저장소 출처를 명시해야 합니다.
* **동일조건변경허락 (ShareAlike)**: 본 저작물을 수정·변형·기반으로 한 2차적 저작물을 배포할 경우 반드시 동일한 **CC BY-NC-SA 4.0** 라이선스를 유지해야 합니다.
* **상업적 이용 제한**: 영리 목적의 상업적 이용 및 유상 재판매는 별도 허가 없이 허용되지 않습니다.
