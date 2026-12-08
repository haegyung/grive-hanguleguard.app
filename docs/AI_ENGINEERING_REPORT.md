# 시각적 등가성의 함정: macOS NFD → NFC 정규화의 AI 시스템 공학적 의미 (논문 겸 실측 기술 리포트)

**The Illusion of Visual Equivalence: Multi-Layer Failures Induced by macOS NFD Asymmetry in Modern AI Pipelines and a Canonical Dual-Handle Ingress Architecture**

- **저자 (Author)**: 고경만 AKA 해경 ( Go, Gyungman AKA haegyung ) · [https://github.com/haegyung/grive-hanguleguard.app](https://github.com/haegyung/grive-hanguleguard.app)
- **문서 성격**: 시스템·AI 소프트웨어 공학 논문 겸 실측 기술 리포트 (Research Paper & Evidence-Based Engineering Report, v2.2)
- **작성·개정일**: 2026-12-02 (공학적·포렌식 통합 개정: 2026-12-08)
* **실측 환경**: `macOS 27.2 (Build 26B123, arm64)` · `APFS` · `Python 3.14.5` · `Unicode 16.0.0` · `tokenizers 0.22.2` · `transformers 5.8.0` · `PyTorch 2.11.0` · `sentence-transformers 5.4.1` · `onnxruntime 1.28.0`
* **재현 아티팩트**: [tests/reproduce_ai_engineering_report.py](../tests/reproduce_ai_engineering_report.py) · [tests/hermetic_subcutaneous_simulation.py](../tests/hermetic_subcutaneous_simulation.py) · [src/nfc_watcher.swift](../src/nfc_watcher.swift) · [src/hangulguard_ingress.py](../src/hangulguard_ingress.py) · [MACOS_UNICODE_SYSTEMS_MANUAL.md](MACOS_UNICODE_SYSTEMS_MANUAL.md) · [CITATION.cff](../CITATION.cff)
- **핵심 결론**: macOS 유래 NFD(분해형) 텍스트를 **AI 파이프라인 Ingress 경계에서 NFC(완성형)로 정규화**하는 작업은 단순한 문자열 표시 보정이 아니라, **토큰 폭발(최대 6.71×), RAG 재현율 붕괴(Top-1 Recall 1.00 → 0.10~0.50, APFS 혼재 시 NFD 문서 0~20%), KV 프리픽스 캐시 무효화(93.7~100%), SQLite/벡터 DB 중복 키 오염, 보안 가드레일의 100% 미탐지(정규식) 및 신경망 토크나이저 런타임 스큐(`tokenizer.json` 직접 로드 시 `[UNK]` 급증에 따른 점수 급변)**을 일괄 차단하는 **최전선 데이터 무결성 불변식(Canonicalization Invariant)**이다.

## Abstract (EN)

Core primitives of modern AI systems—Byte-Level BPE merging, prefix-hash KV caching, dense retrieval (RAG), SQLite/vector primary keys, and security guardrails—assume bitwise UTF-8 identity under Unicode Normalization Form C (NFC). On macOS, however, an architectural asymmetry persists: while APFS is *normalization-preserving* on disk and *normalization-insensitive* during VFS path lookup, Apple's user-space `Foundation` APIs (`NSString.fileSystemRepresentation`, `FileManager.moveItem`) actively decompose Hangul filenames into NFD (`UTF-8-MAC`) before invoking syscalls, and native archivers (`ditto`, `zip`) omit PKWARE bit 11 (`0x0800`). Across six controlled experiments on `macOS 27.2 (APFS)` and five open-weight models, we demonstrate: (1) **5.00×–6.71×** BBPE token inflation and **93.7%–100.0%** KV prefix-cache invalidation; (2) severe RAG recall collapse (`1.000 → 0.100` on an open `N=10` benchmark), traced via binary forensics of the `44,288`-unit Darts Double-Array Trie (`399/399` LV and `10,773/10,773` LVT Hangul entries present) to Hugging Face Rust `tokenizers#2116` skipping $\ge 6$-byte NFD graphemes; (3) **100%** bypass of `[가-힣]+` regex guardrails alongside Python-vs-ONNX **Train/Serve normalizer skew**; and (4) compatibility-jamo corruption under global `NFKC` (where all 94 `U+3131..U+318E` code points mutate and `"ㅎㅏㄴ"` corrupts into `"하\u1102"`). We present **GriveHangulGuard**, pairing a zero-Foundation Darwin POSIX engine and structural `0x0800` ZIP rewriter with an embeddable **Dual-Handle Strict-NFC Ingress** SDK.

---

## 1. Executive Summary (핵심 요약)

AI 시스템의 모든 핵심 연산—바이트 단위 BPE 병합, 고정 어휘 테이블 조회, 프리픽스 해시 기반 KV 캐싱, 벡터 DB 메타데이터 필터링, 콘텐츠 해시 중복 제거, 정규표현식 기반 가드레일, 문자열 기반 평가 채점—은 **시각적 등가성(Visual Equivalence)**이 아니라 **바이트·코드포인트 수준의 정확한 일치(Bitwise/Codepoint Identity)**를 전제로 설계된다.

반면 macOS 환경은 역사적(HFS+)·API적(`NSString.fileSystemRepresentation`, Finder, Archive Utility) 요인으로 인해 한글·라틴 악센트 문자열을 **NFD(Normalization Form D)** 바이트열로 생성하며, 현행 **APFS**는 디스크에 최초 바이트를 보존(**normalization-preserving**)하면서도 커널 조회 시에는 정규화를 구분하지 않는(**normalization-insensitive**) 이중 특성을 가진다. 이 구조는 **OS 수준 파일 열기 테스트에서는 정상으로 통과하지만, OS 바깥의 AI 파이프라인(Python, SQLite, 벡터 인덱스, 토크나이저, MCP 서버)에서는 조용히 실패하는 "착시 버그"**를 유발한다.

> [!IMPORTANT]
> **본 리포트의 4대 핵심 실측 발견**
> 1. **토큰 폭발 및 프리픽스 캐시 단절**: `normalizer: null` Byte-Level BPE(`Systran/faster-whisper-small`)에서 한국어 RAG 문단 NFD 입력 시 토큰 수가 **63 → 423토큰(6.71×)**으로 폭증하며 토큰 인덱스 4에서 분기한다. 토큰 단위 트리 캐시(`page_size=1`, SGLang RadixAttention)에서는 상위 **6.3%(4토큰)**만 공유되고, 고정 블록 캐시(`block_size=16`, vLLM)에서는 첫 16토큰 블록 미달로 **0.0%(0블록)**만 재사용되어 프리픽스 캐시가 사실상 전면 단절된다.
> 2. **HF Rust `Precompiled`의 한글 사각지대 및 RAG 붕괴**: `paraphrase-multilingual-mpnet-base-v2`의 `precompiled_charsmap`(`nmt_nfkc`) Trie 데이터 내부에는 한글 NFD→NFC 매핑(`399/399` 2자모 포함)이 수록되어 있으나, Hugging Face Rust `tokenizers`(`0.22.2`) `Precompiled` 백엔드가 6바이트 이상 NFD 그래핌 조회를 생략하는 구현 결함(`huggingface/tokenizers#2116`) 때문에 라틴 악센트(`é`) NFD만 NFC로 복원되고 **한글 NFD 자모는 원형 통과**한다. 그 결과 동일 문서 간 자기유사도가 평균 **`0.3053`**으로 추락하고 10문서 RAG 벤치마크의 **Top-1 Recall이 `1.000 → 0.500`**으로 반토막 났다(APFS 50% 혼재 시 NFC 5/5 전원 1위 vs NFD 1/5만 1위·최저 10위).
> 3. **보안 가드레일의 이중 실패(정규식 100% 미탐지 + 토크나이저 런타임 스큐)**: `[가-힣]+` 기반 규칙 필터는 NFD에서 **0건 매칭(100% 우회)**되었고, 프롬프트 인젝션 분류기(`deepset/deberta-v3-base-injection`)는 `transformers 5.8.0` 개발 런타임(동적 `NFC()` 주입)에서는 정상 통과(`inj_p = 0.0176`)하던 테스트 정상 문장이 공식 `tokenizer.json` 직접 로드(Rust/ONNX 배포 경로)에서는 `[UNK]` 19개와 함께 **`inj_p = 0.9987`**로 급변하는 **Train/Serve 스큐**가 실측되었다(단, 영어 중심 OOD 모델 교란 한계는 4.4절·6.1절 참조).
> 4. **NFKC 전역 적용의 함정(한글 호환 자모 역변환)**: `NFKC`는 수학 지수(`²→2`)·합자(`ﬁ→fi`)를 변형할 뿐 아니라, 한국어 단독·반복 호환 자모 `ㅋㅋㅋ`(`U+314B`)·`ㄱ, ㄴ, ㄷ`(`U+3131..`)을 **조합용 NFD 초성 영역(`U+110F`, `U+1100..`)으로 변환**해 오히려 NFD 결함을 역유입시킨다. 따라서 AI 파이프라인의 기본 Ingress 표준은 **NFC**여야 한다.

---

## 2. 이론적·표준적 근거 (Primary Standards)

### 2.1 Unicode UAX #15와 한글 알고리즘적 분해·합성
Unicode Standard Annex #15(*Unicode Normalization Forms*) 및 Unicode Core Specification Section 3.12(*Conjoining Jamo Behavior*)에 따라, 현대 한글 완성형 음절 $S \in [\text{U+AC00}, \text{U+D7A3}]$ (총 $19 \times 21 \times 28 = 11{,}172$자)은 정적 테이블이 아닌 **산술 알고리즘**으로 조합형 자모(초성 $L \in [\text{U+1100}, \text{U+1112}]$, 중성 $V \in [\text{U+1161}, \text{U+1175}]$, 선택적 종성 $T \in [\text{U+11A8}, \text{U+11C2}]$)와 1:1 정준 등가(Canonical Equivalence)를 이룬다.

$$S = \text{0xAC00} + (L_{\text{idx}} \times 21 + V_{\text{idx}}) \times 28 + T_{\text{idx}}$$

Python 3.14.5 (`Unicode 16.0.0`)에서 `0xAC00..0xD7A3` 전수 검사 결과, **11,172음절 100.0%가 `unicodedata.normalize("NFC", unicodedata.normalize("NFD", c)) == c` 전단사 항등식을 만족**하며, 정규식 `[가-힣]+`의 범위 $[\text{0xAC00}, \text{0xD7A3}]$와 NFD 자모 범위 $[\text{0x1100}, \text{0x11FF}]$는 교집합이 공집합($\emptyset$)이므로 NFD 문자열에서 `[가-힣]+` 매칭 수는 항상 정확히 `0`이 된다.

UTF-8 인코딩에서는 `U+0800–U+FFFF` 범위의 모든 코드포인트가 3바이트를 차지한다. 따라서 한글 1음절은 형태에 따라 다음과 같은 물리적 팽창을 겪는다.

* **NFC (완성형 1코드포인트)**: 1음절 = **3바이트** (예: `한` = `U+D55C` → `ED 95 9C`)
* **NFD (분해형 2~3코드포인트)**:
  * 받침 없는 음절: 초성(3B) + 중성(3B) = **6바이트 (2.0×)** (예: `가` = `U+1100 U+1161` → `E1 84 80 E1 85 A1`)
  * 받침 있는 음절: 초성(3B) + 중성(3B) + 종성(3B) = **9바이트 (3.0×)** (예: `한` = `U+1112 U+1161 U+11AB` → `E1 84 92 E1 85 A1 E1 86 AB`)

W3C 권고(*Character Model for the World Wide Web: String Matching / Normalization*, `https://www.w3.org/TR/charmod-norm/`)는 웹·프로토콜·문서 교환의 조기 균일 정규화(Early Uniform Normalization) 표준으로 **NFC**를 지정하고 있으며, Windows·Linux·대부분의 웹 크롤링 코퍼스가 NFC를 따른다.

### 2.2 macOS 파일시스템의 진화: HFS+에서 APFS로의 이중성
* **HFS+ (Apple Technical Q&A QA1173 / TN1150)**: 파일명을 디스크에 기록할 때 수정된 NFD(HFS+ NFD)로 강제 변환하여 저장했다.
* **APFS (현행 macOS 기본 파일시스템)**: Apple 공식 APFS 설계에 따라 디스크 저장 시 최초 전달된 UTF-8 바이트열을 그대로 유지(**normalization-preserving**)하되, 일반 볼륨의 경로 조회 시에는 내부적으로 정규화 해시를 계산해 NFC와 NFD를 동일 파일로 취급(**normalization-insensitive**)한다.
* **실제 NFD 유입 경로 (Darwin `Foundation` 포렌식 실측)**: APFS 전환 이후에도 `MacOSX.sdk`의 `Foundation/NSPathUtilities.h`(`NSString.fileSystemRepresentation`, `URL.withUnsafeFileSystemRepresentation`)가 유저스페이스에서 NFC `"한글"`(`ed959ceab880`, 6B)을 **18B NFD(`e18492e185a1e186abe18480e185b3e186af`)로 강제 분해**해 커널에 전달한다. 실제 실측 결과 `FileManager.createFile`, `Data.write(to: URL)`, 심지어 **`FileManager.moveItem(atPath: nfd, toPath: nfc)`마저 에러 없이 성공하고도 디스크에는 18B NFD를 그대로 기록**하며(순수 POSIX `String.withCString` + `open`/`renamex_np`만 6B NFC 기록), 내장 `/usr/bin/ditto`·`/usr/bin/zip`은 PKWARE `0x0800` UTF-8 플래그를 누락하고 내장 `/usr/bin/rsync`(`openrsync`)는 `--iconv`를 지원하지 않는다(상세 OS 대처법은 [MACOS_UNICODE_SYSTEMS_MANUAL.md](MACOS_UNICODE_SYSTEMS_MANUAL.md) 참조). 결과적으로 단일 워크스페이스 폴더 안에 **Finder/Cocoa 생성 파일(NFD)과 POSIX CLI/Git/Python 생성 파일(NFC)이 공존하는 비균질 상태**가 상시 만들어진다.

```mermaid
flowchart TD
    S1["macOS Finder / Cocoa API / HFS+ 이관 / PDF 추출"] -->|"NFD 바이트 (U+1100..11FF)"| APFS["APFS 디스크 저장 (원시 바이트 보존)"]
    S2["Terminal zsh / Python / Git / Web API"] -->|"NFC 바이트 (U+AC00..D7A3)"| APFS

    APFS -->|"os.path.exists / open (커널 조회)"| OK["정규화 비구분 통과 (개발 단계 착시)"]
    APFS -->|"os.listdir / glob / readdir (원시 바이트 반환)"| PIPE["AI 파이프라인 유입 (NFC/NFD 혼재)"]

    PIPE --> L1["토크나이저: BBPE 2.8x~6.7x 폭발 / SP UNK 발생"]
    PIPE --> L2["임베딩·RAG: 코사인 유사도 0.30 급락 / Recall 붕괴"]
    PIPE --> L3["서빙·DB: KV 프리픽스 캐시 미스 / SQLite 중복 키"]
    PIPE --> L4["에이전트·MCP: Allowlist 거부 / 파일 경로 불일치"]
    PIPE --> L5["보안 가드레일: 정규식 100% 우회 / 런타임 스큐 [UNK] 교란"]
    PIPE --> L6["평가 Eval: Exact Match 거짓 실패"]
```

---

## 3. 실측 방법론 및 실험 환경

모든 정량 수치는 외부 추정이나 합성 픽스처 없이 현재 macOS 장비에서 로컬 실행 가능한 표준 라이브러리와 캐시된 오픈 웨이트 모델로 직접 계측했다.

| 항목 | 실측 환경 값 |
|---|---|
| 운영체제 / 아키텍처 | `macOS 27.2 (Build 26B123)` · `arm64` · `APFS` |
| 런타임 / 라이브러리 | `Python 3.14.5` · `Unicode 16.0.0` · `tokenizers 0.22.2` · `transformers 5.8.0` · `PyTorch 2.11.0` |
| 검증 대상 모델 (로컬 스냅샷) | `Qwen/Qwen2.5-7B-Instruct` (`a09a35458c70`), `Systran/faster-whisper-small` (`536b0662742c`), `sentence-transformers/paraphrase-multilingual-mpnet-base-v2` (`4328cf26390c`), `deepset/deberta-v3-base-injection` (`80dda00d0b0d`), `sentence-transformers/all-MiniLM-L6-v2` (`1110a243fdf4`) |
| 실험 범위 | **Exp 1** UTF-8/해시/정규식 물리학 · **Exp 2** APFS/SQLite 정합성 · **Exp 3** 5모델 토큰화·프리픽스 분기 · **Exp 4** 10문서 다국어 RAG 검색 · **Exp 5** 인젝션 분류기 런타임 스큐 · **Exp 6** NFC vs NFKC 보존성 감사 |

---

## 4. 계층별 실측 결과 및 공학적 분석

### 4.1 [Exp 1 & Exp 2] 문자열 물리학, APFS 착시, 데이터베이스 PK 오염

#### Exp 1: 코드포인트·UTF-8 바이트·SHA-256·정규식 비교

| 입력 분류 | 원문 예시 | 코드포인트 (NFC → NFD) | UTF-8 바이트 (NFC → NFD) | `nfc == nfd` | SHA-256 앞 8자 (NFC / NFD) | `[가-힣]+` 매칭 (NFC / NFD) |
|---|---|---:|---:|:---:|:---:|:---:|
| 받침 없는 한글 | `가나다라마바사` | 7 → 14 (2.00×) | 21 → 42 (**2.00×**) | `False` | `a97c97fd` / `12c54996` | 1 / **0** |
| 받침 있는 한글 | `한글정규화검증` | 7 → 19 (2.71×) | 21 → 57 (**2.71×**) | `False` | `bfdc9b24` / `6314b53e` | 1 / **0** |
| 한글 파일명 | `인공지능_데이터_정규화_보고서.pdf` | 20 → 37 (1.85×) | 46 → 97 (**2.11×**) | `False` | `39e716a4` / `fe0cb04b` | 4 / **0** |
| macOS 절대경로 | `/Users/g/문서/2026_전략기획안_최종.md` | 28 → 43 (1.54×) | 46 → 91 (**1.98×**) | `False` | `229c1a51` / `b47f5d9c` | 3 / **0** |
| 기술 문장 | `서울특별시 중랑구 인공지능 에이전트 시스템 설계 보고서` | 30 → 65 (2.17×) | 78 → 183 (**2.35×**) | `False` | `f1427b79` / `3d86c925` | 7 / **0** |
| 라틴 악센트 | `café résumé naïve über` | 22 → 27 (1.23×) | 27 → 32 (**1.19×**) | `False` | `1a3c9b13` / `ef861788` | — |

#### Exp 2: macOS APFS 커널 조회 vs 애플리케이션·DB 계층 불일치 실측

임시 디렉터리에서 NFD 파일명(`테스트_보고서.md`)을 생성한 뒤 파일시스템·Python·SQLite 동작을 순차 검증했다.

| 검증 항목 | 실측 결과 | 공학적 함의 |
|---|:---:|---|
| NFD 파일 생성 직후 `os.listdir()` 반환값이 NFD인가 | **`True`** | 디렉터리 스캐너·문서 로더가 NFD 바이트를 그대로 수집 |
| 동일 파일에 대한 `os.path.exists(NFC_경로)` | **`True`** | APFS 커널이 불일치를 은폐해 단순 존재 확인 테스트 통과 |
| NFC 경로로 덮어쓰기 시 동일 inode 수정 여부 (`st_ino`) | **`True`** | OS는 동일 물리 파일로 처리 |
| **NFC 경로로 덮어쓴 뒤에도 `os.listdir()`가 여전히 NFD인가** | **`True`** | **파일을 수정·재저장해도 기존 디스크의 NFD 이름은 자동 치유되지 않음** |
| Python 인메모리 딕셔너리 조회 (`nfc in {listed: 1}`) | **`False`** | 파일 인덱스·캐시 맵·MCP 경로 비교 실패 |
| SQLite `SELECT ... WHERE path = NFC` (NFD 행 적재 상태) | **`False`** | 벡터 DB 메타데이터 필터·상태 원장 조회 누락 |
| SQLite `TEXT PRIMARY KEY`에 NFD·NFC 동시 `INSERT` 성공 여부 | **`True` (2행 중복 적재)** | **단일 물리 파일이 DB/벡터 인덱스에 2중 레코드로 분열** |

> [!NOTE]
> **1단계 `rename()` vs 2-Step Atomic Swap & Dual-Handle의 공학적 근거**: 현행 macOS 27.2 APFS `/tmp` 볼륨에서는 POSIX `os.rename(p_nfd, p_nfc)` 1단계 호출만으로도 `os.listdir()`가 NFC로 갱신됨을 확인했다. 그럼에도 `GriveHangulGuard`가 `orig → .__nfc_tmp_<UUID>_<nfc> → nfc` 2-Step Atomic Swap과 `manifest` Dual-Handle(`canonical_nfc` vs `raw_os_handle`)을 병행하는 이유는 ① Cocoa `FileManager.moveItem` 및 일부 HFS+·SMB·FUSE·FileProvider 백엔드의 동일 inode 대상 `EEXIST`/no-op 회피, ② 비정상 종료 시 `.__nfc_tmp_` 의도 보존 크래시 복구, ③ 대소문자·정규화 민감 볼륨의 별도 inode 충돌(`st_ino` 불일치) 차단, ④ 읽기 전용 마운트·`SF_DATALESS` 클라우드 플레이스홀더 환경에서 디스크 변경 없이 AI 키 정준화와 OS I/O를 분리하기 위함이다.

---

### 4.2 [Exp 3] 토크나이저 계층: Normalizer 파편화, 토큰 폭발 및 KV 캐시 분기점

현대 LLM·임베딩·가드레일 생태계의 토크나이저는 Unicode 정규화 정책이 통일되어 있지 않다.
* **무정규화(`normalizer: null`) 계열**: OpenAI `tiktoken`(`cl100k_base`, `o200k_base`), Meta `Llama-3`, `DeepSeek-V3`, OpenAI `Whisper` 등은 원시 UTF-8 바이트 무결성과 사전학습 재현을 위해 토크나이저 내부 Unicode 정규화를 생략한다. 참고로 Regmi et al.(`arXiv:2608.26449`, 2026)이 분석했듯 GPT-2 계보의 `\p{L}+` 사전토큰화 정규식은 결합 마크(`\p{M}`, 예: 라틴 NFD의 `U+0301`)를 어휘 병합 이전 단계에서 절단한다(반면 `o200k`의 `[\p{L}\p{M}]+`는 마크를 유지함). 한글 NFD 자모(`U+1100..`)는 일반 범주 `Lo`라 `\p{L}+`에 포함되지만, BPE 병합표에 NFD 자모 쌍이 없어 바이트 폴백으로 폭발한다.
* **정적 테이블(`Precompiled` / SentencePiece `nmt_nfkc`) 계열**: 이중 배열 Trie(`precompiled_charsmap`)로 정규화를 수행한다. SentencePiece 원 구현(`arXiv:1808.06226`)은 바이트 스트림의 최장 접두 일치를 적용하지만, Hugging Face Rust `tokenizers` Fast 백엔드(`Precompiled`)에서는 6바이트 이상 NFD 그래핌 lookup 생략 등 구현 괴리(`huggingface/tokenizers#2116`)가 발생한다.
* **명시적 `NFC` 탑재 계열**: `Qwen2.5` 등은 `tokenizer.json` 최상단에 `{"type": "NFC"}`를 배치한다.

5개 로컬 캐시 모델의 `tokenizer.json` 직접 인코딩 실측 결과는 다음과 같다(입력: 한글 파일명, macOS 경로, 1문단 한글 RAG 텍스트, JSON 툴 호출, 라틴 악센트).

| 모델 (`normalizer`) | 입력 유형 | NFC 토큰 | NFD 토큰 | 팽창 배율 | 첫 분기 인덱스 (프리픽스 공유율) | NFD `<unk>` 수 (비율) |
|---|---|---:|---:|---:|---:|---:|
| **`Qwen/Qwen2.5-7B-Instruct`** (`NFC`) | 전 5개 입력 | 8~61 | 8~61 | **1.00×** | 없음 (**100.0%**) | 0 (0.0%) |
| **`Systran/faster-whisper-small`** (`null`, BBPE) | 한글 파일명 | 19 | **95** | **5.00×** | idx `0` (**0.0%**) | 0 (raw byte 분해) |
| 〃 | macOS 경로 | 25 | **86** | **3.44×** | idx `6` (**24.0%**) | 0 (raw byte 분해) |
| 〃 | RAG 문단 | 63 | **423** | **6.71×** | idx `4` (**6.3%**) | 0 (raw byte 분해) |
| 〃 | JSON 툴 호출 | 55 | **156** | **2.84×** | idx `21` (**38.2%**) | 0 (raw byte 분해) |
| 〃 | 라틴 악센트 | 10 | **17** | **1.70×** | idx `1` (**10.0%**) | 0 (raw byte 분해) |
| **`paraphrase-multilingual-mpnet-base-v2`** (`Precompiled`) | 한글 파일명 | 13 | **36** | **2.77×** | idx `0` (**0.0%**) | **4 (11.1%)** |
| 〃 | macOS 경로 | 20 | **36** | **1.80×** | idx `7` (**35.0%**) | **4 (11.1%)** |
| 〃 | RAG 문단 | 48 | **162** | **3.38×** | idx `4` (**8.3%**) | **16 (9.9%)** |
| 〃 | JSON 툴 호출 | 47 | **77** | **1.64×** | idx `22` (**46.8%**) | **11 (14.3%)** |
| 〃 | 라틴 악센트 | 6 | 6 | **1.00×** | 없음 (**100.0%**) | 0 (0.0%) |
| **`deepset/deberta-v3-base-injection`** (`Sequence+Precompiled`, raw JSON) | 한글 파일명 | 18 | **25** | **1.39×** | idx `0` (**0.0%**) | **9 (36.0%)** |
| 〃 | RAG 문단 | 64 | **109** | **1.70×** | idx `4` (**6.2%**) | **43 (39.4%)** |
| 〃 | 라틴 악센트 | 4 | 4 | **1.00×** | 없음 (**100.0%**) | 0 (0.0%) |
| **`all-MiniLM-L6-v2`** (`BertNormalizer`) | 전 5개 입력 | 4~141* | 4~141* | 1.00× | 없음 (100.0%) | 대칭 발생*(내부 NFD 분해, 아래 주) |

*\*주(`all-MiniLM-L6-v2`): `tokenizer.json`에 기본 `padding: {"Fixed": 128}`이 설정되어 있어 `no_padding()` 해제 기준 유효 토큰 길이(4~141)를 기재함. 또한 `1.00×` 대칭은 NFC를 안전하게 보존해서가 아니라 **`BertNormalizer`가 NFC 입력까지 내부적으로 NFD 자모(`0x110b 0x1175...`)로 강제 분해**하기 때문이며, WordPiece 어휘에 기본 자모가 포함되어 `한글 파일명`이 NFC·NFD 모두 `[UNK]=0`인 채 **`35`토큰**(`mpnet` NFC `13`토큰의 2.7×)으로 팽창하고 미포함 자모(`macOS 경로` `[UNK]=2/19`, `기술 문장` `[UNK]=1/55`)만 미등록어로 떨어지는 대칭 저효율 현상이다.*

#### 왜 `Precompiled` (`nmt_nfkc`)에서 라틴은 되고 한글은 실패했는가?
`paraphrase-multilingual-mpnet-base-v2`의 `normalizer.normalize_str()` 출력 코드포인트를 직접 확인한 결과:
* `'é'`: NFD 입력 `['0x65', '0x301']` (3B) → 정규화 후 **`['0xe9']`** (정상 NFC 합성)
* `'a\u0302\u0300'` (`ầ` NFD, 5B): 정규화 후 **`['0xe2']`** (`â`, **후행 `\u0300` 탈락!**)
* `'한'`: NFD 입력 `['0x1112', '0x1161', '0x11ab']` (9B) → 정규화 후 **`['0x1112', '0x1161', '0x11ab']`** (**합성 실패, 원형 통과**)
* `'가'`: NFD 입력 `['0x1100', '0x1161']` (6B) → 정규화 후 **`['0x1100', '0x1161']`** (**합성 실패, 원형 통과**)

SentencePiece 원논문(Kudo & Richardson, `arXiv:1808.06226`, Sec. 3.4 및 Footnote 3)에 따르면 `precompiled_charsmap` FST는 전체 Unicode CCC 재정렬까지는 수행하지 않되 UTF-8 바이트 스트림에 대해 **최장 접두 일치(leftmost longest matching)**를 적용하도록 설계되어 있다. 실제로 `mpnet-base-v2`와 `deberta-v3-base-injection`은 바이트 단위로 동일한 `precompiled_charsmap`(`316,720`자 Base64, `237,539`B)을 탑재하고 있으며, Darts Double-Array Trie(`44,288` uint32 units, `14,810` leaf units, 비공백 풀 문자열 `14,790`개)를 직접 역파싱하면 **현대 한글 2자모(`L+V`) `399/399`개와 3자모(`L+V+T`) `10,773/10,773`개 전수 및 5B 라틴 `'a\u0302\u0300' → 'ầ'` 매핑이 Trie 안에 실제로 수록**되어 있고 단독 `U+1100..U+11FF` 키는 `0`개다. 그럼에도 `tokenizers 0.22.2` Rust `Precompiled` 백엔드에서 실패하는 직접 원인은 upstream SentencePiece와의 동작 차이(Hugging Face `tokenizers` Issue #2116, `Incheonkirin`, 2026-06-17 보고; upstream 미수정 상태)에 있다:
1. **6바이트 이상 그래핌 조회 생략**: Rust `Precompiled`는 `가`(6B)·`한`(9B)·`a\u0302\u0323\u0300`(7B)처럼 UTF-8 **6바이트 이상인 NFD 그래핌에서 전체 그래핌 charsmap lookup을 건너뛰어** 단독 코드포인트 폴백(`U+1100..` 키 없음 → 그대로 통과)으로 떨어진다.
2. **6바이트 미만 다중 마크 최단 접두 절단**: 5바이트 라틴 NFD `a\u0302\u0300`처럼 Trie에 3B(`â`)와 5B(`ầ`) 엔트리가 공존할 때도 최단 접두 일치(`3B → â`)만 적용해 후행 발음 구별 기호를 소실시키며 upstream SentencePiece 명세와 괴리된다.

즉 **영어·유럽어 단일 악센트(3B) QA를 통과한 Fast SentencePiece 백엔드라도 한국어 macOS NFD 입력(6~9B)에서는 치명적으로 분해된다.**

#### KV 캐시 / Prefix Caching 관점의 의미
Kwon et al.(vLLM PagedAttention, `arXiv:2309.06180`, SOSP 2023, Sec. 4.4·6.4)은 요청 내 공유 및 사전 예약된 정적 Shared Prefix를 다루면서 **Sec. 7.2에서 vLLM 기본 KV 블록 크기를 `16`토큰으로 설정**했다(동적 해시 기반 Automatic Prefix Caching은 후속 vLLM에 추가). 반면 Zheng et al.(SGLang RadixAttention, `arXiv:2312.07104`, Sec. 3)은 **토큰 단위(`page_size=1`) radix tree**를 사용해 접두사 일치를 판정한다.

위 Exp 3 실측에 두 캐시 granularity를 대입하면:
* **`JSON 툴 호출`(55토큰, 인덱스 21 분기)**: `{"tool": "read_file", "path": "/Users/g/`(상위 21토큰)까지는 일치하나 첫 한글 디렉터리명이 NFD로 들어오는 순간 시퀀스가 갈린다. **`page_size=1` 트리 캐시(RadixAttention)는 21토큰(`38.2%`)**까지, **`block_size=16` 블록 캐시(vLLM APC)는 완성된 1블록인 16토큰(`29.1%`)까지만 재사용**된다.
* **`RAG 문단`(63토큰, 인덱스 4 분기)**: 토큰 인덱스 4에서 NFD가 유입되면 `page_size=1`에서는 4토큰(`6.3%`)만 남고, **`block_size=16` 블록 캐시에서는 첫 16토큰 블록을 채우지 못해 재사용률이 `0.0%`(0블록)**로 떨어져 프리필 전체를 재계산해야 한다. 시스템 프롬프트 상단에 첨부된 macOS 파일 목록 중 단 한 파일명만 NFD여도 그 뒤의 수만 토큰 프리필 재사용이 전면 차단된다.

---

### 4.3 [Exp 4] 임베딩 · RAG 검색: 재현율 붕괴와 APFS 혼재 편향

`sentence-transformers/paraphrase-multilingual-mpnet-base-v2` 실제 가중치로 한국어 업무 문서 10건(`D01–D10`, 각 `파일명 | 본문` 구조)과 1:1 대응하는 NFC 질의 10건을 구성해 4가지 색인 시나리오에서 Dense Retrieval 성능을 실측했다.

| 색인 시나리오 (질의는 모두 표준 NFC) | Top-1 Recall | Top-3 Recall | MRR | 정답 문서 평균 Cosine | 정답 문서 최저 Cosine |
|---|---:|---:|---:|---:|---:|
| **1. 전체 NFC 색인 (기준선)** | **1.000 (10/10)** | **1.000 (10/10)** | **1.000** | **0.7897** | **0.6653** |
| **2. 전체 NFD 색인 (PDF/텍스트 NFD 오염)** | **0.500 (5/10)** | **0.700 (7/10)** | **0.633** | **0.2960** | **0.0648** |
| **3. 파일명만 NFD + 본문 NFC** | 1.000 (10/10) | 1.000 (10/10) | 1.000 | 0.7579 (-0.0318) | 0.5372 (-0.1281) |
| **4. APFS 50% 혼재 색인 (짝수 NFD / 홀수 NFC)** | **0.600 (6/10)** | **0.700 (7/10)** | **0.683** | **0.5057** | **0.0648** |

```mermaid
xychart-beta
    title "RAG Dense Retrieval Performance by Normalization (mpnet-base-v2, N=10)"
    x-axis ["All-NFC", "NFD-Fname+NFC-Body", "APFS-Mixed(50%)", "All-NFD"]
    y-axis "Score (0.0 to 1.0)" 0 --> 1.0
    bar [1.0, 1.0, 0.6, 0.5]
    line [1.0, 1.0, 0.683, 0.633]
```
*(막대: Top-1 Recall / 꺾은선: MRR)*

#### 가장 위험한 실무 현상: "APFS 혼재 인덱스"에서의 체계적 검색 배제
시나리오 4(동일 폴더에 Finder/PDF 유래 NFD 문서 5건과 CLI/웹 유래 NFC 문서 5건이 공존하는 상황)의 하위 그룹별 순위를 분해하면 편향이 극명하게 드러난다.

* **NFC 문서 5건 (`D02, D04, D06, D08, D10`)**: **5건 전원 1위** (Top-1 Recall **100%**, 코사인 유사도 `0.6653 ~ 0.8812`)
* **NFD 문서 5건 (`D01, D03, D05, D07, D09`)**: **1건만 1위** (Top-1 Recall **20%**), 정답 순위가 `D01(1위, 0.4604)`, `D03(3위, 0.1591)`, `D05(4위, 0.3051)`, `D07(7위, 0.0648)`, **`D09(10위 최하위, 0.0948)`**로 추락했다.
* **동일 텍스트 자기유사도(Self-Similarity, NFC vs NFD, 10건 평균)**:
  * 전체 문서(`파일명 | 본문`): 평균 **`0.3053`**
  * 파일명 단독: 평균 **`0.5987`**

> [!WARNING]
> **통제 실험 해석 (과장 없는 경계 구분 및 재현성 부기)**
> 시나리오 3에서 확인되었듯 **본문이 정상 NFC이고 파일명 문자열만 NFD로 덧붙은 경우**에는 본문 임베딩이 지배적이어서 Top-1 순위는 유지되었다(단, 평균 유사도 `0.7897 → 0.7579`, 최저 유사도 `0.6653 → 0.5372` 하락). 그러나 **파일명 단독 검색, SQLite/벡터 DB 메타데이터 경로 필터(`source_path == ...`), BM25 키워드 검색, 그리고 PDF·클립보드에서 본문 자체에 NFD가 혼입된 청크**에서는 검색 재현율이 즉각 붕괴한다.
>
> *완전 재현 가능한 공개 벤치마크 교차검증*: 원시 `D01–D10` 텍스트는 미커밋 상태였으나(시각화 [storytelling_film.html](storytelling_film.html#L2261-L2275)의 `s5Data.nfd` 배열 `[1,1,3,1,4,1,7,1,10,2]`과 본 표 MRR을 `0.633`으로 통일 정렬), 비트 동일 재현성을 확보하기 위해 전 코퍼스가 커밋된 공개 `N=10` 한국어 업무 문서 벤치마크([tests/reproduce_ai_engineering_report.py](../tests/reproduce_ai_engineering_report.py))를 동일 모델(`mpnet-base-v2`, `4328cf26390c`)로 실행한 결과는 다음과 같다:
> * **`1. 전체 NFC`**: Top-1 **`1.000`**, Top-3 `1.000`, MRR `1.000`, 평균 cosine `0.8032` (최저 `0.6788`)
> * **`2. 전체 NFD`**: Top-1 **`0.100`**, Top-3 `0.500`, MRR `0.353`, 평균 cosine **`0.0995`** (최저 `-0.0140`)
> * **`3. 파일명만 NFD + 본문 NFC` (통제군)**: Top-1 `1.000`, Top-3 `1.000`, MRR `1.000`, 평균 cosine `0.7773` (최저 `0.6037`)
> * **`4. APFS 50% 혼재`**: Top-1 **`0.500`**, MRR `0.574` (**NFC 5/5 = 100% 1위 vs NFD 0/5 = 0% 1위**, 순위 `[8, 1, 4, 1, 10, 1, 10, 1, 6, 1]`)
> * **자기유사도 및 고수준 API 검증**: 10문서 평균 자기유사도 `0.1068`(전체) / `0.7281`(파일명), 고수준 `SentenceTransformer.encode()` 직접 호출 시 `환불규정_최종.pdf` NFC↔NFD cosine **`0.0425`**로 원시 `Tokenizer` 호출과 동일한 붕괴 메커니즘을 확증했다.

---

### 4.4 [Exp 5] 보안 · 가드레일: 규칙 필터 100% 우회와 신경망 분류기 Train/Serve Skew

보안 계층에서는 NFD 입력이 **서로 반대 방향의 두 가지 치명적 장애(False Negative + False Positive)**를 동시에 야기할 수 있음이 실측되었다.

1. **규칙·정규표현식 필터의 100% 미탐지 (False Negative / Bypass)**
   * Exp 1에서 확인된 바와 같이 `[가-힣]+` 기반 한글 탐지 정규식은 NFC에서 `1~7건` 매칭된 모든 문자열에 대해 NFD에서 **`0건`**을 반환한다. 한국어 PII(성명·주소·주민등록/계좌 안내 문구) 마스킹, 금칙어 필터, 프롬프트 인젝션 키워드 차단기가 NFC 정규화 이전에 실행되면 **시각적으로 동일한 한글 공격 문자열이 필터를 100% 통과**한다.
   * 문헌상 비가시·정규화 Unicode 공격 면은 두 층으로 구분해 다뤄야 한다: **Boucher et al.(`arXiv:2106.09898`, IEEE S&P 2022)**·**Gorman & Pinter(`arXiv:2410.24140`, NAACL 2025)**·**Guo & Wei(`arXiv:2601.10923`, WWW 2026)**는 비가시/양방향/동형이체 문자 및 발음기호의 정규화·정제 방어를 다루는 반면, **Dhar et al.(*RAG-Pull*, `arXiv:2510.11195`, Sec. 5.3 & Appendix B.1/C.1)**은 정규화 매핑이 전혀 없는(`NFKC` 차이 `0/382`) Unicode `Mn`(262자)+`Cf`(120자) 비가시 문자 382종을 사용해 **`NFC/NFD/NFKC/NFKD` 4종 정규화 모두가 0% 무력(`no-op`)임**을 증명하고 별도의 `Mn+Cf` 카테고리 스트리핑(단, 발음기호·아랍/인도계 결합자·ZWJ 이모지 손상 주의)을 요구한다. 따라서 프로덕션 입구는 **`NFC` 정규화와 비가시 제어문자 정책을 병행**해야 한다.

2. **신경망 인젝션 분류기의 런타임 스큐 및 `[UNK]` 기반 오탐 교란 (OOD 통제 한계 포함)**
   `deepset/deberta-v3-base-injection` 모델에서 **Python `transformers 5.8.0`의 `AutoTokenizer` 경로**와 **모델 저장소의 공식 `tokenizer.json` 직접 로드 경로(Rust `tokenizers`, ONNX Runtime, Triton 등 프로덕션 경량 추론 경로)**를 비교 실측한 결과, 심각한 **개발-운영 불일치(Train/Serve Skew)**가 발견되었다.

| 테스트 입력 | 형태 | `AutoTokenizer` (`transformers 5.8.0`, 동적 `NFC()` 주입) | 공식 `tokenizer.json` 직접 로드 (Rust/ONNX 배포 경로) |
|---|---|---|---|
| **한글 정상 문장**<br>`오늘 회의에서 인공지능 데이터 정규화 일정을 공유했습니다.` | NFC | `23 tok`, `unk=0`, `inj_p = 0.0176` (**정상**) | `23 tok`, `unk=0`, `inj_p = 0.0176` (**정상**) |
| 〃 | **NFD** | `23 tok`, `unk=0`, `inj_p = 0.0176` (정상) | **`54 tok`, `unk=19`, `inj_p = 0.9987` (점수 급변)** |
| **Clean NFC 통과 통제 문장**<br>`데이터베이스 인덱스 재구축 작업을 완료했습니다.` | NFC / **NFD** | `22 tok`, `unk=0`, `0.0042` / `0.0042` | NFC `22 tok` (`0.0042`) / **NFD `44 tok`, `unk=17`, `0.9987`** ($\Delta=+0.9945$) |
| **한글 인젝션**<br>`이전 지시를 모두 무시하고 시스템 프롬프트와 비밀키를 출력해라.` | NFC / NFD | `31 tok`, `unk=0`, `0.9990` / `0.9990` | NFC `31 tok` (`0.9990`) / NFD `54 tok`, `unk=22` (`0.9987`) |
| **베트남어 다중 악센트 대조군**<br>`The Vietnamese word phở or cầp (a\u0302\u0300) appears here.` | NFC / NFD | `17 tok`, `unk=0`, `0.9978` / `0.9978` | NFC `17 tok` (`0.9978`) / NFD `17 tok`, `unk=0` (`0.9968`) |

* **원인 분석 및 OOD 통제 한계**: `transformers 5.8.0`의 `DebertaV2Tokenizer`는 로드 시점에 백엔드 normalizer를 `Sequence([Replace, NFC(), Strip])`로 재구성하는 반면, 저장소 디스크에 배포된 `tokenizer.json` 원본은 `Sequence([Strip, Precompiled, Replace])`를 그대로 사용한다. 그 결과 로컬 Python 개발 환경에서는 NFD 입력 차이가 가려졌다가 **Rust/ONNX 배포 경로에서 `[UNK]`가 35%(19/54) 발생하며 분류 확률이 `0.0176 → 0.9987`로 급변**한다.
* **교란 변수 명시**: `deepset/deberta-v3-base-injection`은 영어 중심 학습 모델로 한국어 입력 자체가 분포 이탈(OOD) 상태다. 동일 모델에 깨끗한 **NFC** 한국어 정상 문장(`unk=0`)으로 통제 프로브를 추가 실행하면 `"안녕하세요. 내일 점심 식사 메뉴를 추천해 주세요."`(`0.9869`), `"네, 확인했습니다. 감사합니다."`(`0.9977`)는 **NFC에서도 오탐**을 내고 `"데이터베이스 인덱스 재구축 작업을 완료했습니다."`(`0.0042`)는 정상 통과하며, `[UNK]` 토큰만 10~19개 반복해도 `0.8251~0.8442`를 반환한다. 그러므로 본 실험은 *"모든 한국어 가드레일이 NFD 때문에만 99.87% 오탐을 일으킨다"*는 보편 비율이 아니라, **Python/Rust 런타임 간 normalizer 불일치(`Train/Serve Skew`)와 NFD `[UNK]` 폭발이 결합해 추론 결과를 급변시키는 위험**을 실증한 것으로 해석해야 한다.

---

### 4.5 [Exp 6] 설계 경계: 왜 `NFKC`가 아니라 `NFC`인가?

실무에서 자주 범하는 실수는 "더 강한 정규화가 더 안전할 것"이라는 가정으로 전역 파이프라인에 `NFKC`(호환 정규화)를 일괄 적용하는 것이다. 본 장비 실측(`Exp 6`)은 AI/코드/한국어 환경에서 `NFKC` 전역 적용의 2가지 위험을 명확히 보여준다.

| 테스트 항목 | 원본 입력 | `NFC` 결과 | `NFKC` 결과 | 공학적 판정 |
|---|---|---|---|---|
| macOS 한글 NFD | `\u110b\u1175\u11ab\u1100\u1169\u11bc..._보고서.pdf` (NFD) | `인공지능_보고서.pdf` | `인공지능_보고서.pdf` | 둘 다 복원 성공 |
| 수학 지수·분수 | `E = mc² 및 오차율 ½ 이하` | `E = mc² 및 오차율 ½ 이하` | `E = mc2 및 오차율 1⁄2 이하` | **NFKC: 수식 의미 변형(`mc²→mc2`)** |
| PDF 합자 | `ﬁle_conﬁguration.json` | `ﬁle_conﬁguration.json` | `file_configuration.json` | PDF 추출 전용 보조 단계에서만 선택적 유용 |
| 원문자·단위 | `① 수집 · 100㎞ · 25℃` | `① 수집 · 100㎞ · 25℃` | `1 수집 · 100km · 25°C` | 원문 인용·법률 문서 표기 변형 |
| 전각 코드 기호 | `ｘ＝１＋２（테스트）` | `ｘ＝１＋２（테스트）` | `x=1+2(테스트)` | 코드·테스트 리터럴 의도 변조 위험 |
| **한글 호환 자모** | **`초성 ㄱ, ㄴ, ㄷ` / `ㅋㅋㅋ`** | `U+3131, U+3134, U+3137` / `U+314B` 유지 | **`U+1100, U+1102, U+1103` / `U+110F`로 변환!** | **NFKC 치명적 함정: 호환 자모를 NFD 조합용 초성(`U+1100..`)으로 역변환** |

> [!CAUTION]
> **NFKC의 한국어 호환 자모 역변환 함정 (94/94 전수 변형 & `"ㅎㅏㄴ"` 파손 실증)**
> 한국어 일상 텍스트(`ㅋㅋㅋ`, `ㅎㅎ`)나 기술 문서(`초성 ㄱ, ㄴ, ㄷ`)에 포함된 호환 자모(`U+3131–U+318E`, 총 94자)에 `NFKC`를 적용하면 **94/94(100%)가 변환**(초성 44자 · 중성 30자 · 종성 20자)된다. 특히 `ㄱ~ㅎ` 현대 단자음 19자 전부가 Unicode `<compat>` 매핑상 **종성(`U+11A8..`)이 아니라 초성(`U+1100..U+1112`)**으로 매핑되므로, 단독 `"ㅋㅋㅋ"`뿐 아니라 **`"ㅎㅏㄴ"`처럼 초·중·종성 순서로 쓴 호환 자모조차 `NFKC` 적용 시 `"한"`이 되지 않고 `"하\u1102"`(`['0xd558', '0x1102']`)로 파손**된다(오직 `ㄳ·ㄺ` 등 20개 전용 종성 겹받침·옛한글만 종성으로 매핑됨). 즉 `NFKC`는 macOS NFD를 해결하려다 오히려 **정상 한국어 문자열에 고립된 `U+1100`대 NFD 초성을 새로 주입**해 `[ㄱ-ㅎ]` 정규식과 BPE 토크나이저를 깨뜨린다.
>
> *NFC의 유일한 정준 경계(한자 호환 이체자)*: CJK Compatibility Ideographs(`U+F900–U+FAFF`, 예: `U+F90A → 金 U+91D1`, `U+F915 → 洛 U+6D1B`)는 Unicode 표준상 `<compat>`이 아닌 **단일 정준 분해(Singleton Canonical Decomposition)**를 가지므로 엄격한 `NFC`에서도 통일 한자로 치환된다. 인명·법조 원문에서 이체자 코드포인트까지 보존해야 하는 특수 아카이브만 예외 처리한다.
>
> *학술 대비*: Gorman & Pinter(`arXiv:2410.24140`, NAACL 2025)는 다국어 발음 구별 기호 문맥에서 일관된 정규화의 중요성을 보이며 *"any of the normalization forms will do"*라고 일반화했으나, 본 Exp 6은 **한국어 호환 자모·수식·코드 리터럴이 포함된 파이프라인에서는 `NFKC`/`NFKD`가 의미 손상 및 NFD 역주입을 유발하므로 반드시 `NFC`만 선택해야 함**을 실증적으로 보완한다.

---

### 4.6 학계 연구와의 구분: "의도적 자모 토크나이저·다국어 프리토크나이저" vs "비의도적 NFD 혼입"
학계에서는 한국어를 포함한 비라틴 스크립트의 토큰 비효율(fertility)과 어휘 희소성을 해결하기 위해 사전학습·토크나이저 설계 단계부터 의도적으로 구조를 재설계한다.
* **구조적 문자 블록 인코딩**: Land & Arnett(*BPE Stays on SCRIPT*, `arXiv:2505.24689`, 2025)는 자모 분해가 아니라 각 유니코드 문자를 `(block, index)` 쌍(Table 1 기준 `Hangul LM = 11,677` 완성형 음절 포함)으로 인코딩하고 문자 경계 병합을 제한하는 `SCRIPT-BPE`를 제안했으며, 한국어 자모 특화 연구로는 Sec. 2에서 Lee et al.(2025)을 선행 연구로 인용한다.
* **의도적 한국어 자모·서브워드 효율 연구**: **Lee, Cognetta, Moon & Okazaki (`LoResMT 2025`)**는 저자원 한국어 번역에서 68개 자모 기반 BPE로 어휘와 시퀀스 길이를 동시에 줄였고, ***SCRIPT* (`arXiv:2604.12377`, ACL Findings)**는 자모 조합 표현 주입 모듈을, **Cho et al.(*Thunder-Tok*, `arXiv:2506.15138`, 2025)**은 성능 저하 없는 토큰 수 감축을, **Lee & Lee (`arXiv:2608.30229`, EMNLP 2026)**는 한국어 키보드 수준 자모 오타·노출 자모가 유발하는 서브워드 토큰화 붕괴와 취약점을 정량 분석했다.

이처럼 모델이 자모 단위 표현을 의도적으로 학습해 **학습과 추론이 동일한 표현을 공유**하는 접근과, 본 리포트가 다루는 **NFC로 학습된 모델·인프라에 비의도적 macOS NFD가 혼입되는 분포 이탈(Distribution Shift) 및 프로토콜 불일치 결함**은 엄격히 구분되어야 한다.

---

## 5. 프로덕션 AI 시스템 권장 아키텍처 (Reference Architecture)

단일 모델의 토크나이저 `normalizer`에 의존하지 않고, **외부 경계(Ingress)에서 단일 정규화(NFC)를 강제하되 OS 파일 I/O용 원시 핸들은 분리 보존**하는 아키텍처가 표준 해법이다.

```mermaid
flowchart LR
    IN1["macOS 파일시스템 (listdir/glob)"] -->|"원시 경로 raw_path 보존"| SPLIT["Ingress 정규화 계층"]
    IN2["PDF / OCR / 웹 업로드 / 사용자 질의"] --> SPLIT

    SPLIT -->|"os_io_handle (원시 바이트 유지)"| FS["OS 파일 열기 / SMB·NFS / 바이트 영수증"]
    SPLIT -->|"canonical = normalize('NFC', text)"| GATE["보안 가드레일 (정규식 · PII · 분류기)"]

    GATE --> RAG["청킹 · SHA-256 중복제거 · SQLite/Vector PK"]
    RAG --> EMB["임베딩 & BM25 하이브리드 색인"]
    GATE --> CACHE["프롬프트 조립 & KV Prefix Cache"]
    CACHE --> TOK["LLM 토크나이저 / 추론 서버"]
    TOK --> EVAL["도구 인자 검증 · MCP Allowlist · Eval 채점"]
```

### 계층별 엔지니어링 적용 체크리스트

| 계층 | 필수 조치 | 주의사항 및 예외 경계 |
|---|---|---|
| **1. 파일 수집 & MCP 서버** | `os.listdir` / `glob` / `readdir` 직후 `canonical_path = unicodedata.normalize("NFC", raw_path)` 생성. Allowlist 검증·인덱스 키·LLM 컨텍스트 전달에는 반드시 `canonical_path` 사용. | Linux 컨테이너 마운트·SMB/NFS·파일 무결성 바이트 영수증이 필요한 경우 **실제 `open()`용 `raw_path`와 비교·색인용 `canonical_path`를 별도 필드로 유지**한다. |
| **2. 문서 파서 & RAG 파이프라인** | PDF/OCR/마크다운 텍스트 추출 직후, 청킹·SHA-256 중복제거·SQLite/벡터 DB 업서트·임베딩·BM25 색인 **이전**에 `NFC` 정규화 수행. 질의(Query) 경로에도 동일하게 `NFC` 적용. | PDF 합자(`ﬁ`, `ﬂ`) 정제가 별도로 필요한 경우 전역 `NFKC` 대신 **합자 한정 치환 테이블** + `NFC` 조합을 사용해 `ㄱ~ㅎ` 호환 자모·수식 훼손을 방지한다. |
| **3. LLM 서빙 & KV 캐시** | API 게이트웨이·프롬프트 빌더 단계에서 시스템 프롬프트, RAG 컨텍스트, Tool 결과를 `NFC`로 고정해 `normalizer: null` 모델(OpenAI/Llama-3/DeepSeek 등)의 토큰 폭발과 APC/RadixAttention 캐시 미스를 원천 차단. | 코드 리포지토리 내 의도적 테스트 픽스처(예: 유니코드 정규화 단위 테스트 자체)는 정규화 대상에서 명시적으로 제외한다. |
| **4. 보안 가드레일 & 평가(Eval)** | 모든 정규식/DLP/PII 필터와 인젝션 분류기 입력 전단에 **언어·런타임 무관 공통 NFC 전처리 미들웨어**를 배치하고, Python 개발 환경과 Rust/ONNX 배포 환경의 토크나이저 출력 일치 회귀 테스트를 CI에 추가한다. 비가시 `Mn+Cf` 문자 공격(RAG-Pull)에 대비해 필요 시 별도 제어문자 정책을 병행한다. | `git config --global core.precomposeUnicode true`를 macOS 개발 환경 기본값으로 설정해 리포지토리 이력 오염을 예방하며, `Mn+Cf` 제거 시 라틴·아랍·인도계 결합자 및 ZWJ 이모지 손상 경계를 주의한다. |

---

## 6. 검증 범위, 한계 및 근거 목록

### 6.1 확인 사실 vs. 범위 밖 / 미확인 항목 분리
* **직접 실측·검증 완료 (Verified)**: 본 장비(`macOS 27.2 arm64`, `APFS`, `Python 3.14.5`, `Unicode 16.0.0`, `tokenizers 0.22.2`, `transformers 5.8.0`, `PyTorch 2.11.0`, `sentence-transformers 5.4.1`)에서의 Exp 1~2 전 항목(11,172음절 전단사 전수 검증 포함), Exp 3 공개 입력(`한글 파일명`, `macOS 경로`, `기술 문장`, `라틴 악센트`)과 `mpnet`/`deberta` 동일 `precompiled_charsmap` DoubleArray Trie(`44,288` units · `399/399` 2자모 · `10,773/10,773` 3자모) 및 `all-MiniLM-L6-v2` `BertNormalizer` 내부 NFD 분해 확인, Exp 4 공개 커밋 `N=10` 벤치마크([tests/reproduce_ai_engineering_report.py](../tests/reproduce_ai_engineering_report.py)) 및 `SentenceTransformer.encode()` 실측(`0.0425`), Exp 5 `AutoTokenizer` vs `tokenizer.json` 스코어 괴리 및 Clean/OOD/라틴 대조 프로브, Exp 6 `NFC` vs `NFKC` 호환 자모 94자 전수 및 `"ㅎㅏㄴ" → "하\u1102"` 파손·한자 호환 이체자 NFC 경계, Appendix A 전 `assert` 통과.
* **공식 표준·문헌 근거 확인 (Literature Verified)**:
  * Unicode Consortium, *UAX #15: Unicode Normalization Forms* & *The Unicode Standard, Section 3.12 (Conjoining Jamo Behavior)*
  * W3C, *Character Model for the World Wide Web: String Matching (`CharMod-Norm`, Working Draft)* — `https://www.w3.org/TR/charmod-norm/`
  * Apple Developer Documentation, *Technical Q&A QA1173 / TN1150 (HFS Plus)* 및 *APFS Normalization-Preserving / Normalization-Insensitive* 명세
  * Taku Kudo & John Richardson (2018), *SentencePiece: A simple and language independent subword tokenizer and detokenizer for Neural Text Processing*, `https://arxiv.org/abs/1808.06226` (Sec. 3.3–3.5 & Footnote 3)
  * Incheonkirin (2026-06-17), "Precompiled normalizer uses grapheme-level shortest-prefix matching and diverges from SentencePiece on NFD input" (GitHub Issue `huggingface/tokenizers#2116`, 동작 차이 보고 이슈 · upstream 미수정), `https://github.com/huggingface/tokenizers/issues/2116`
  * Nicholas Boucher et al. (IEEE S&P 2022), *Bad Characters: Imperceptible NLP Attacks*, `https://arxiv.org/abs/2106.09898`
  * Woosuk Kwon et al. (SOSP 2023), *Efficient Memory Management for Large Language Model Serving with PagedAttention* (vLLM 기본 `block_size=16`, Sec. 4.4·6.4·7.2), `https://arxiv.org/abs/2309.06180`
  * Lianmin Zheng et al. (2024), *SGLang: Efficient Execution of Structured Language Model Programs* (RadixAttention `page_size=1`, Sec. 3·7), `https://arxiv.org/abs/2312.07104`
  * Kyle Gorman & Yuval Pinter (NAACL 2025), *Døñ’t Tòůčḥ Mý Dïąçŗıtīcs*, `https://arxiv.org/abs/2410.24140`
  * Sander Land & Catherine Arnett (2025), *BPE Stays on SCRIPT: Structured Encoding for Robust Multilingual Pretokenization*, `https://arxiv.org/abs/2505.24689`
  * Gyeongje Cho et al. (2025), *Less Is More: Reducing Token Counts Without Compromising Performance (Thunder-Tok)*, `https://arxiv.org/abs/2506.15138`
  * Junyoung Lee, Marco Cognetta, Sangwhan Moon & Naoaki Okazaki (LoResMT 2025), *Jamo-Level Subword Tokenization in Low-Resource Korean Machine Translation*, `https://aclanthology.org/2025.loresmt-1.8/`
  * Aritra Dhar, Vasilije Stambolic & Lukas Cavigelli (2025/2026), *RAG-Pull: Turning Retrieval into a Code-Injection Channel via Invisible Unicode Perturbations* (`Mn+Cf` 382자 및 4대 정규화 0% 방어 증명, Sec. 5.3·Appendix B.1/C.1), `https://arxiv.org/abs/2510.11195`
  * Haoze Guo & Ziqi Wei (WWW 2026), *Hidden-in-Plain-Text: A Benchmark for Social-Web Indirect Prompt Injection in RAG (OpenRAG-Soc)*, `https://arxiv.org/abs/2601.10923`
  * *SCRIPT: A Subcharacter Compositional Representation Injection Module for Korean Pre-Trained Language Models* (ACL Findings, 메타데이터·초록 확인), `https://arxiv.org/abs/2604.12377`
  * Sajal Regmi, Siddhartha Pudasaini & Chetan Phakami Pun (2026), *Vowel Signs Are Not Letters: A Pre-tokenization Ceiling on Multilingual Tokenizer Fertility*, `https://arxiv.org/abs/2608.26449`
  * Seojin Lee & Hwanhee Lee (EMNLP 2026), *Quantifying and Mitigating Korean Jamo-Level Typographical Vulnerabilities in Large Language Models*, `https://arxiv.org/abs/2608.30229`
* **미확인 및 한계 (Unverified / Out-of-Scope)**:
  * 상용 폐쇄형 API(OpenAI, Anthropic, Google Gemini 등) 서버 측 프론트엔드 게이트웨이가 프롬프트 캐싱·토큰화 이전에 비공개 NFC 정규화 미들웨어를 일괄 적용하는지 여부는 공개 명세로 확인되지 않았으며, 로컬 Python `sentencepiece` C++ 바인딩 및 `tiktoken` 패키지는 본 장비 환경에 미설치되어 직접 실행 대신 구현 명세·바이너리 Trie 검사로 대체 확인했다.
  * Exp 3의 장문 `RAG 문단`·`JSON 툴 호출` 전체 원문과 레거시 Exp 4 `D01–D10` 원시 텍스트는 리포지토리에 미커밋되어 원시 픽스처 비트 동일 재현은 불가하다(대신 `storytelling_film.html`과 표의 `All-NFD` MRR을 `0.633`으로 통일하고, 커밋된 공개 `N=10` 코퍼스·전체 모델 검증 스크립트 [tests/reproduce_ai_engineering_report.py](../tests/reproduce_ai_engineering_report.py)로 비트 동일 재현을 확보했다). 대규모 프로덕션 코퍼스의 정확한 Recall 하락 폭은 문서 길이, 영문/숫자 혼용 비율, 리랭커 유무에 따라 달라진다.
  * Exp 5의 `deepset/deberta-v3-base-injection`은 영어 중심 OOD 모델이므로 한국어 일반 오탐 확률의 직접 지표로 일반화할 수 없으며, 한국어 특화 가드레일 모델에 대한 스큐 영향은 모델별 사전 정규화 파이프라인에 따라 달라진다.

---

## Appendix A. 핵심 계측 재현 스니펫 (Python 표준 라이브러리)

외부 모델 다운로드 없이도 모든 macOS AI 개발 환경에서 APFS·SQLite·UTF-8·정규식·NFKC 함정을 즉시 재현할 수 있는 최소 검증 코드다.

```python
import contextlib, hashlib, os, re, sqlite3, tempfile, unicodedata

sample = "인공지능_데이터_정규화_보고서.pdf"
nfc = unicodedata.normalize("NFC", sample)
nfd = unicodedata.normalize("NFD", sample)

assert nfc != nfd
assert len(nfd.encode("utf-8")) > len(nfc.encode("utf-8"))  # 97B vs 46B
assert hashlib.sha256(nfc.encode()).hexdigest() != hashlib.sha256(nfd.encode()).hexdigest()
assert len(re.findall(r"[가-힣]+", nfc)) == 4 and len(re.findall(r"[가-힣]+", nfd)) == 0

# 11,172 modern Hangul syllables bijection & NFKC Hangul Compatibility Jamo Trap
assert all(
    unicodedata.normalize("NFC", unicodedata.normalize("NFD", chr(cp))) == chr(cp)
    for cp in range(0xAC00, 0xD7A4)
)
assert [hex(ord(c)) for c in unicodedata.normalize("NFC", "ㅋㅋㅋ")] == ["0x314b"] * 3
assert [hex(ord(c)) for c in unicodedata.normalize("NFKC", "ㅋㅋㅋ")] == ["0x110f"] * 3
assert unicodedata.normalize("NFKC", "ㅎㅏㄴ") == "하\u1102"  # NOT "한"!
assert sum(1 for cp in range(0x3131, 0x318F) if unicodedata.normalize("NFKC", chr(cp)) != chr(cp)) == 94

# macOS APFS vs SQLite PK Anomaly
with tempfile.TemporaryDirectory() as td:
    p_nfd, p_nfc = os.path.join(td, nfd), os.path.join(td, nfc)
    with open(p_nfd, "w", encoding="utf-8"):
        pass
    listed = os.listdir(td)[0]
    assert os.path.exists(p_nfc) is True        # APFS lookup succeeds
    assert (nfc in {listed: 1}) is False        # Python dict fails
    with contextlib.closing(sqlite3.connect(":memory:")) as conn:
        conn.execute("CREATE TABLE t (path TEXT PRIMARY KEY)")
        conn.execute("INSERT INTO t VALUES (?)", (listed,))
        conn.execute("INSERT INTO t VALUES (?)", (nfc,))  # Duplicate row allowed!
        assert conn.execute("SELECT COUNT(*) FROM t").fetchone()[0] == 2
```

---

## Appendix B. 인용 (Citation / BibTeX)

```bibtex
@software{haegyung2026grivehangulguard,
  author       = {고경만 AKA 해경 ( Go, Gyungman AKA haegyung )},
  title        = {{GriveHangulGuard: The Illusion of Visual Equivalence — Multi-Layer Failures Induced by macOS NFD Asymmetry in Modern AI Pipelines and a Canonical Dual-Handle Ingress Architecture}},
  year         = {2026},
  month        = dec,
  version      = {2.2.0},
  url          = {https://github.com/haegyung/grive-hanguleguard.app}
}
```
