# arXiv.org Submission Package & Metadata Guide

이 폴더는 `https://arxiv.org/user/` (**START NEW SUBMISSION**)에서 **AutoTeX (`pdflatex`, TeX Live 2025 기본값)** 및 **ar5iv HTML5 변환기** 에러 없이 단 한 번에 컴파일·통과되도록 설계된 영문 논문 제출 패키지입니다.

---

## 1. 업로드할 소스 아카이브 파일 (단 1개 파일 업로드)

arXiv 제출 화면의 **Add Files / Upload Source** 단계에서 아래 `.tar.gz` 파일 **하나만** 업로드합니다(arXiv 정책상 로컬 프리뷰 PDF는 업로드하지 않고 TeX 소스 압축본만 업로드합니다):

- **제출 전용 아카이브**: `paper/grive-hangulguard-arxiv-source.tar.gz`
  - 평면 최상위 구조(`main.tex`, `main.bbl`, `references.bib`, `fig1_cascade.pdf`, `fig2_trie_forensics.pdf`, `fig3_architecture.pdf`)
  - `main.tex` · `main.bbl` · `references.bib` **100% 순수 7-bit ASCII** 검증 완료 (`inputenc` / 한글 폰트 누락 컴파일 실패 위험 `0%`)
  - 도표 내 한글 예시(`"한글"`, `ㅎ+ㅏ+ㄴ+ㄱ+ㅡ+ㄹ`, `ㅋㅋㅋ`, `ㅎㅏㄴ → 하+U+1102`)는 `fig1`–`fig3.pdf` 내부에 **임베디드 벡터 글리프**로 수록
  - macOS `._*` (AppleDouble), `.DS_Store`, `.aux`, `.log` 완전 배제 (`PAX` 클린 아카이브)
- **로컬 사전 열람용 프리뷰 PDF (업로드 제외)**: `paper/GriveHangulGuard_arXiv_Preprint_Preview.pdf`

---

## 2. arXiv 단계별 선택 옵션

1. **Agreements & License**:
   - 소프트웨어·레퍼런스 저장소와 동일하게 비영리·동일조건변경허락 조건을 유지하려면 **`CC BY-NC-SA 4.0`** (*Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International*)을 선택합니다(학술 오픈액세스 범용 배포를 원할 경우 `CC BY 4.0` 또는 `arXiv.org perpetual, non-exclusive license` 선택 가능).
2. **Subject Category (분류 추천)**:
   - **Primary Category**: **`cs.CL`** (*Computation and Language*) 또는 **`cs.SE`** (*Software Engineering*)
   - **Cross-List Categories (권장 2–3개 추가)**:
     - `cs.AI` (*Artificial Intelligence*)
     - `cs.SE` (*Software Engineering* — Primary가 `cs.CL`일 때)
     - `cs.OS` (*Operating Systems* — Darwin VFS / APFS / POSIX 분석 포함)
     - `cs.CR` (*Cryptography and Security* — 프롬프트 인젝션 가드레일 우회 및 스큐 포함)
3. **Process TeX**:
   - 업로드 후 **Process** 클릭 시 arXiv AutoTeX(`pdflatex`)가 `main.tex` + `main.bbl` + `fig1..3.pdf`를 자동 컴파일해 최종 PDF를 생성합니다. **View PDF**로 도표 3종과 참고문헌 21건 렌더링을 확인합니다.

---

## 3. 복사·붙여넣기용 순수 ASCII 메타데이터 (arXiv Metadata Step)

> arXiv 메타데이터 입력창은 유니코드 특수문자(`—`, `“ ”`, `×`, `→`) 붙여넣기 시 `"Bad character(s) in field"` 오류를 발생시키며 초록을 [1,920자 이내](https://info.arxiv.org/help/prep.html#abstract-required)로 제한합니다. 아래 블록들은 모두 **100% 순수 ASCII 및 MathJax 호환** (`1,852`자)으로 사전 검증되어 그대로 복사해 붙여넣으면 됩니다.

### Title
```text
The Illusion of Visual Equivalence: Multi-Layer Failures Induced by macOS NFD Asymmetry in Modern AI Pipelines and a Canonical Dual-Handle Ingress Architecture
```

### Authors
```text
Gyungman Go
```
*(소속/병기 표기는 논문 본문 저자란 및 각주에 `Gyungman Go (haegyung), ThePrometheus, Seoul, Republic of Korea` · `Go, Gyungman (pen name: haegyung)`로 수록되어 있습니다.)*

### Abstract (1,852 characters — Pure ASCII & MathJax Ready, < 1,920 limit)
```text
Core primitives of modern AI pipelines--Byte-Level BPE subword merging, prefix-hashed KV caching, dense retrieval-augmented generation (RAG), relational and vector primary keys, and prompt-injection guardrails--presuppose bitwise UTF-8 identity under Unicode Normalization Form C (NFC). On macOS, however, a pervasive user-space/kernel asymmetry persists even after migrating from HFS+ to APFS: while APFS is normalization-preserving on disk and normalization-insensitive during VFS lookup, Apple's Foundation APIs (NSString.fileSystemRepresentation, FileManager.moveItem) decompose Hangul filenames into Normalization Form D (NFD, UTF-8-MAC) before syscalls, and native archivers (ditto, zip) omit PKWARE Bit 11 (0x0800). Because VFS stat(2) masks this divergence, OS-level tests pass while raw readdir(3) streams leak NFD bytes into downstream AI stacks.

Across six controlled experiments on macOS 27.2 (APFS) spanning five open-weight models, we quantify a five-layer failure cascade: (1) $5.00\times$--$6.71\times$ BBPE token inflation and 93.7%--100.0% KV prefix-cache invalidation; (2) severe dense RAG recall collapse (Top-1 Recall $1.000 \to 0.100$, self-cosine 0.0425), traced via binary forensics of the 44,288-unit Darts Double-Array Trie to Hugging Face Rust Precompiled (tokenizers#2116) skipping $\ge 6$-byte Hangul NFD graphemes despite all 399 LV and 10,773 LVT mappings existing in the binary map; (3) 100% evasion of [U+AC00-U+D7A3]+ regex guardrails alongside Python-vs-ONNX Train/Serve normalizer skew; and (4) systematic corruption under global NFKC, which mutates all 94/94 Hangul Compatibility Jamo (U+3131..U+318E) and corrupts "h-a-n" into "ha+U+1102". We present GriveHangulGuard, pairing a zero-Foundation Darwin POSIX engine and structural 0x0800 ZIP rewriter with an embeddable Dual-Handle Strict-NFC Ingress architecture.
```

### Comments
```text
11 pages, 3 figures, 6 tables, 1 code listing. Open-source Darwin POSIX engine, Dual-Handle Python Ingress SDK, and reproducible benchmark suite available at https://github.com/haegyung/grive-hanguleguard.app
```

### ACM-class
```text
D.4.3; I.2.7; H.3.3; D.2.11
```
