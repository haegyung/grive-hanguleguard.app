# macOS (OS X) NFD/NFC 시스템 공학 매뉴얼 및 소프트웨어 공학 기반 대처 가이드

- **저자 (Author)**: 고경만 AKA 해경 ( Go, Gyungman AKA haegyung ) · [https://github.com/haegyung/grive-hanguleguard.app](https://github.com/haegyung/grive-hanguleguard.app)
- **기준 환경 및 검증 근거**: `macOS 27.2 (Build 26B123, arm64)` · `Xcode MacOSX.sdk` 시스템 헤더(`<sys/stat.h>`, `<sys/attr.h>`, `<sys/stdio.h>`, `<sys/fcntl.h>`, `Foundation/NSPathUtilities.h`) · BSD `man` 매뉴얼(`rename(2)`, `fcntl(2)`, `iconv(1)`, `rsync(1)`, `git-config(1)`, `zshoptions(1)`, `nsmb.conf(5)`) · Apple `QA1173` / `TN1150` / `APFS` 명세 실측 검증
- **연관 참조**: [AI_ENGINEERING_REPORT.md](AI_ENGINEERING_REPORT.md) · [src/nfc_watcher.swift](../src/nfc_watcher.swift) · [tests/reproduce_ai_engineering_report.py](../tests/reproduce_ai_engineering_report.py)

---

## 1. macOS 시스템 계층별 근본 원인 해부 (Kernel vs. Foundation 포렌식)

흔히 *"macOS가 HFS+에서 APFS로 바뀌었으니 이제 NFD 문제가 사라졌다"*고 오해하지만, 실제 Darwin 시스템은 **커널(VFS/APFS)과 유저스페이스(`Foundation`/Cocoa)가 서로 다른 정규화 정책으로 동작**하기 때문에 NFD가 상시 재생산된다.

```mermaid
flowchart TD
    subgraph UserSpace["User Space (App / CLI / Runtime)"]
        A1["Cocoa / SwiftUI / Finder\nNSString.fileSystemRepresentation\nFileManager · Data.write(to: URL)"]
        A2["POSIX Direct\nSwift String.withCString · Python os.*\nRust std::fs · C open/rename"]
    end

    subgraph KernelVFS["Darwin XNU Kernel (VFS & APFS)"]
        V1["APFS On-Disk Catalog\n(Normalization-Preserving: 전달된 바이트 원형 저장)"]
        V2["APFS Lookup Hash Index\n(Normalization-Insensitive: NFC/NFD 동일 vnode 매칭)"]
    end

    A1 -->|"유저스페이스에서 강제 NFD(UTF-8-MAC) 분해!\n'한글' 6B → 18B (e18492...)"| V1
    A2 -->|"원시 UTF-8 그대로 전달\n'한글' 6B (ed959ceab880)"| V1
    V1 -->|"readdir(3) / fcntl(F_GETPATH)"| R1["실제 디스크 바이트 노출 (NFD/NFC 혼재)"]
    V2 -->|"stat(2) / access(2) / open(2)"| R2["정규화 무관 성공 (개발자 착시 유발)"]
```

### 1.1 실측으로 증명된 `Foundation` 프레임워크의 NFD 강제 분해
`MacOSX.sdk`의 `Foundation/NSPathUtilities.h:129`에 정의된 `NSString.fileSystemRepresentation`(및 `URL.withUnsafeFileSystemRepresentation`)은 하위 파일시스템이 APFS임에도 레거시 HFS+ 호환 규격(`UTF-8-MAC`)에 따라 **유저스페이스에서 NFC 문자열을 NFD로 분해한 뒤 시스템 콜을 호출**한다. 본 장비(`macOS 27.2`, APFS)에서 NFC `"한글"`(`ed959ceab880`, 6B)을 각 API로 기록한 뒤 `readdir(3)`로 디스크 원시 바이트를 실측한 결과는 다음과 같다.

| 호출 API (입력은 모두 순수 NFC `"한글"`, `ed959ceab880`) | 반환 결과 | 실제 APFS 디스크 기록 바이트 (`readdir`) | 판정 |
|---|---|---|---|
| `FileManager.default.createFile(atPath: nfc, ...)` | `true` | `e18492e185a1e186abe18480e185b3e186af` (**18B NFD**) | ❌ NFD 오염 생성 |
| `Data.write(to: URL(fileURLWithPath: nfc))` | 성공 | `e18492e185a1e186abe18480e185b3e186af` (**18B NFD**) | ❌ NFD 오염 생성 |
| **`FileManager.default.moveItem(atPath: nfd, toPath: nfc)`** | **성공 (무에러)** | `e18492e185a1e186abe18480e185b3e186af` (**18B NFD**) | ❌ **치명적 착시 (NFC 변환 실패)** |
| **`nfcPath.withCString { open($0, O_CREAT\|O_WRONLY, 0o644) }`** | `fd >= 0` | **`ed959ceab880` (6B NFC)** | ✅ **순수 NFC 기록** |

> [!WARNING]
> **기존 인터넷 가이드의 3대 시스템 오개념 (실측 반증)**
> 1. **`FileManager.moveItem`으로 NFC 변환이 가능하다는 오해**: `toPath`가 내부에서 다시 `fileSystemRepresentation`(NFD)으로 변환되어 커널에 전달되므로, 에러 없이 성공하고도 디스크에는 NFD가 그대로 남는다. 반드시 C 문자열 포인터(`String.withCString`)와 POSIX `rename(2)` / `renamex_np(2)`를 직접 호출해야 한다.
> 2. **macOS 기본 `/usr/bin/rsync --iconv=UTF-8-MAC,UTF-8` 사용 안내**: 현행 macOS의 `/usr/bin/rsync`는 GPL `rsync`가 아닌 BSD **`openrsync` (protocol 29)**로 교체되어 `--iconv` 실행 시 `unrecognized option` (`rc=1`)으로 즉시 실패한다. `--iconv`가 필요하면 Homebrew GNU `rsync` 3.x를 별도 설치하거나 사전 NFC 정규화 도구를 써야 한다.
> 3. **`/usr/bin/ditto -c -k` 또는 `/usr/bin/zip`만 쓰면 한글 ZIP이 해결된다는 오해**: 본 장비 실측 결과, 순수 NFC 파일(`한글파일.txt`)을 압축해도 `ditto`(`flag_bits=0x8`)와 `/usr/bin/zip`(`flag_bits=0x0`) 모두 **PKWARE General Purpose Bit 11 (`0x0800`, UTF-8 플래그)을 기록하지 않는다**. 그 결과 Python `zipfile` 및 Windows 탐색기가 CP437/OEM 코드페이지로 해석해 `'φò£Ω╕Çφîî∞¥╝.txt'` 모지바케(Mojibake)를 일으킨다.

---

## 2. macOS 공식 매뉴얼(`man` · Tech Notes) 기반 운영·개발 환경 대처법

### 2.1 Git 버전 관리 (`man git-config`)
macOS용 Git은 디렉터리 스캔(`readdir`)이 반환한 NFD 경로가 리포지토리 트리에 커밋되거나 `untracked`로 중복 인식되는 문제를 막기 위해 전용 옵션을 제공한다.

```bash
# 1. 워킹 트리 스캔 시 macOS NFD 파일명을 Git 인덱스 진입 전에 NFC로 재합성 (필수)
git config --global core.precomposeUnicode true

# 2. git status / diff에서 한글 UTF-8 바이트를 \355\225\234 같은 8진수 이스케이프로 가리지 않고 출력
git config --global core.quotepath false
```
* **주의 경계**: `core.precomposeUnicode=true`는 **Git이 추적하는 파일 경로(Path)**만 NFC로 보호할 뿐, **파일 본문(Markdown, JSON, 코드 리터럴) 내부의 NFD 바이트**나 이미 원격 저장소에 NFD로 커밋된 과거 트리 엔트리는 자동 변환하지 않는다.

### 2.2 Zsh 터미널 및 클립보드 (`man zshoptions`, `man iconv`)
macOS 기본 셸 `/bin/zsh`는 `combiningchars` 옵션이 기본 해제(`unset`)되어 있어, NFD 파일명 탭 완성 시 커서 폭이 어긋나거나 `<1100><1161>` 형태로 깨져 보일 수 있다.

```bash
# ~/.zshrc 권장 설정: 기본 문자 뒤에 오는 Unicode 결합 자모·발음기호를 단일 화면 글리프로 렌더링
setopt COMBINING_CHARS
export LANG="ko_KR.UTF-8"
export LC_CTYPE="ko_KR.UTF-8"
```

### 2.3 `UTF-8-MAC` (`iconv`) vs 표준 `UAX #15 NFC`의 정확한 구분 (`Apple QA1173`)
macOS 내장 `/usr/bin/iconv`는 Apple 전용 인코딩 이름인 **`UTF-8-MAC`**(HFS+ 수정 NFD 규격, `QA1173` / `TN1150`)을 지원한다.

```bash
# 클립보드(pbpaste)나 텍스트 스트림의 macOS NFD를 NFC로 정화 (호환 자모 'ㅋㅋㅋ' 및 한자 이체자 보존)
pbpaste | /usr/bin/iconv -f UTF-8-MAC -t UTF-8
```

| 구분 기준 | `/usr/bin/iconv -f UTF-8-MAC -t UTF-8` | 표준 `UAX #15 Strict NFC` (`Python`/`Swift`/`ICU`) | 표준 `UAX #15 NFKC` |
|---|---|---|---|
| 현대 한글 NFD (`\u1112\u1161\u11ab\u1100\u1173\u11af`) | `한글` (NFC 합성) | `한글` (NFC 합성) | `한글` (합성) |
| 한글 호환 자모 (`ㅋㅋㅋ`, `ㅎㅏㄴ`) | **`ㅋㅋㅋ`, `ㅎㅏㄴ` 원형 보존** | **`ㅋㅋㅋ`, `ㅎㅏㄴ` 원형 보존** | ❌ **`\u110f..`, `"하\u1102"` 파손!** |
| 수식·원문자 (`E=mc²`, `①`) | **원형 보존** | **원형 보존** | ❌ `E=mc2`, `1` 의미 변형 |
| 한자 호환 이체자 (`U+F90A` → `金`, `U+F915` → `洛`) | **`U+F90A`, `U+F915` 보존 (`QA1173` 제외 구간)** | `金 U+91D1`, `洛 U+6D1B`로 정준 통합 | `金`, `洛`으로 통합 |
| **권장 사용처** | **한자 이체자(인명·고문헌) 보존이 필요한 macOS 로컬 텍스트/파일 이관** | **웹(W3C)·AI 파이프라인(토크나이저·RAG·DB·가드레일) 전역 표준** | **전역 사용 금지** |

### 2.4 네트워크 볼륨(SMB/NFS) 및 컨테이너 마운트 (`man nsmb.conf`)
* **Linux Docker / VirtioFS / NFS / ZFS(normalization=none)**: 정규화 민감(normalization-sensitive) 파일시스템이므로 macOS 호스트에 NFD로 저장된 파일을 컨테이너 내부 Python/Node 서버에서 NFC 문자열로 `open()`하면 즉시 **`ENOENT` (`FileNotFoundError`)**가 발생한다. 호스트 파일명을 사전에 NFC로 수복하거나 후술할 **Dual-Handle 패턴**을 써야 한다.
* **SMB (`man 5 nsmb.conf`)**: macOS SMB 클라이언트는 리소스 포크·Finder 메타데이터 전송을 위해 `._*`(AppleDouble) 또는 NTFS Alternate Data Streams(`streams=yes`)를 생성한다. Windows/Linux 파일 서버와 한글 파일을 주고받을 때는 아카이브·공유 전 `.DS_Store`, `._*`, `__MACOSX/` 제거 및 파일명 NFC 정규화를 선행해야 한다.

---

## 3. 소프트웨어 공학(Software Engineering) 기반 5대 핵심 설계 원칙

단발성 셸 스크립트 땜질이 아니라, macOS 클라이언트·서버·AI 파이프라인에서 NFD 장애를 구조적으로 종식시키는 소프트웨어 공학 아키텍처 원칙이다.

### 원칙 1. 경계 반부패 계층(Anti-Corruption Layer)과 `Parse, Don't Validate` (Dual-Handle 패턴)
외부 입력(파일시스템 `readdir`, PDF 추출, 클립보드, HTTP 멀티파트 업로드, 사용자 프롬프트)을 원시 `str`/`String`으로 도메인 계층에 바로 흘려보내지 않고, **시스템 진입 경계(Ingress)에서 즉시 정규화된 도메인 타입으로 파싱**한다.

* **논리 식별자 (`CanonicalNFC`)**: DB Primary Key, SHA-256 콘텐츠/경로 해시, 벡터·BM25 색인, 프롬프트 조립, 정규표현식 가드레일, MCP 경로 Allowlist 비교에 **유일하게 허용되는 표현**.
* **물리 I/O 핸들 (`RawOSHandle`)**: 읽기 전용 볼륨, Linux 원격 마운트, 파일 바이트 영수증 검증처럼 디스크의 원래 바이트로 `open(2)`해야 할 때만 사용하는 불투명(Opaque) 바이트 핸들.

### 원칙 2. VFS 조회 착시를 우회하는 Ground-Truth 관측 (`readdir` & `F_GETPATH`)
APFS의 `normalization-insensitive` 해시 조회 때문에 `stat(2)`, `access(2)`, `os.path.exists()`, `FileManager.fileExists(atPath:)`는 **디스크 정규화 상태를 판별하는 테스트 오라클(Test Oracle)로 사용할 수 없다**.

1. **디렉터리 일괄 검증**: POSIX `opendir(3)` / `readdir(3)`가 반환하는 `dirent.d_name` 원시 UTF-8 바이트열을 직접 읽고 `lstat(2)`의 `st_ino`로 대조한다.
2. **단일 열린 파일 디스크립터 `O(1)` 검증 (`man 2 fcntl`)**: 파일을 NFC 경로로 열었더라도 Darwin 커널의 `fcntl(fd, F_GETPATH, buffer)` (`F_GETPATH = 50`, `<sys/fcntl.h>`)를 호출하면 VFS vnode 캐시에 기록된 **실제 디스크 카탈로그 바이트(NFD 여부)**를 부모 디렉터리 전체 스캔 없이 즉시 역조회할 수 있다(실측 확인 완료).
3. **클라우드 축출 파일(`SF_DATALESS`) 및 심볼릭 링크 선제 방어 (`<sys/stat.h>`)**: iCloud Drive·FileProvider(`Library/CloudStorage`) 환경에서는 `open(2)` 호출만으로도 수 기가바이트 원격 파일의 강제 다운로드와 I/O 블로킹이 발생한다. 반드시 `lstat(2)`(심볼릭 링크 비추적)를 먼저 호출해 `(st.st_flags & SF_DATALESS) != 0` (`0x40000000`) 및 `(st.st_mode & S_IFMT) == S_IFLNK`를 선제 스킵해야 한다.

### 원칙 3. TOCTOU 없는 원자적 이름 변환(`renamex_np`)과 크래시 저널링
디스크 상의 NFD 파일명을 NFC로 실제 수복하는 시스템 도구를 설계할 때는 다음 3가지 불변식을 지켜야 한다.

1. **Cocoa `FileManager` 우회**: 반드시 `String.withCString` + POSIX C 심볼을 직접 호출해 `Foundation`의 NFD 재분해를 차단한다.
2. **원자적 충돌 방어 (`man 2 rename`, `<sys/stdio.h>`)**:
   * **APFS 전용 고속 경로**: Darwin 고유 시스템 콜 `renamex_np(nfd_cstr, nfc_cstr, RENAME_EXCL)` (`RENAME_EXCL = 0x00000004`)은 동일 inode의 NFD→NFC 카탈로그 갱신은 원자적으로 허용(`rc=0`)하면서, 정규화 민감 볼륨에 별도 inode 파일이 존재할 때는 커널 락 내부에서 즉시 `EEXIST`(`errno=17`)로 차단해 TOCTOU 경쟁 조건을 제거한다.
   * **이종 파일시스템(HFS+·SMB·FUSE) 호환 및 전원 차단 복구 경로 (2-Step Journaling)**: 일부 비-APFS 볼륨의 동일 파일명 변경 무작동(no-op)을 우회하고 크래시 복구성을 얻기 위해 `원본(NFD) → .__nfc_tmp_<UUID>_<NFC목표명> → 최종(NFC)` 2단계 원자적 스왑과 재시작 시 고아 임시 파일 복구 루틴을 결합한다.
3. **바텀업 후위 순회(Bottom-Up Post-Order Traversal)**: 중첩 디렉터리 트리(`폴더_NFD/하위_NFD/파일_NFD.md`)에서 상위 폴더를 먼저 변경하면 하위 큐에 담긴 경로가 무효화된다. 반드시 경로 깊이(`/` 개수) 내림차순으로 정렬해 **최하위 리프 파일 → 하위 폴더 → 최상위 폴더** 순으로 수복한다.

### 원칙 4. 바이트 스트림 휴리스틱 금지 · 구조적 포맷 재작성 (ZIP `0x0800`)
아카이브 호환성 확보 시 파일 전체에서 `PK\x03\x04` 시그니처를 선형 검색해 바이트를 덮어쓰면, 압축 페이로드 내부의 우연한 바이트 일치 지점이 파손된다.
* **구조적 파싱**: 파일 끝의 `EOCD (PK\x05\x06)` → `Central Directory (PK\x01\x02)` → 정확한 `Local File Header (PK\x03\x04)` 오프셋만 역추적해 **압축 페이로드는 1바이트도 건드리지 않고** 헤더의 파일명만 NFC UTF-8로 교체한 뒤 General Purpose Bit Flag에 **`0x0800` (Bit 11: Language encoding flag UTF-8)**을 명시적으로 OR 연산(`flags |= 0x0800`)한다.
* Python에서 ZIP을 생성할 때는 `zipfile.ZipFile`에 반드시 `unicodedata.normalize("NFC", arcname)`을 넘기면 Python 표준 라이브러리가 비-ASCII 파일명에 대해 자동으로 `0x0800` 비트를 세팅한다.

### 원칙 5. 데이터 저장소 스키마 제약과 다중 런타임 CI 적합성 게이트 (Fitness Functions)
인간의 주의력에 의존하지 않도록 아키텍처 불변식을 자동화된 게이트로 강제한다.

1. **DB 스키마 & 해시 계층**: SQLite(`BINARY` 기본 collation)·PostgreSQL·벡터 DB의 경로/문서 키 컬럼은 애플리케이션 DAO 계층에서 `NFC` 변환 후 바인딩하며, 콘텐츠 해시(`SHA-256`) 역시 `normalize("NFC", text).encode("utf-8")`에 대해서만 계산하도록 단일 헬퍼 함수로 캡슐화한다.
2. **Train/Serve 토크나이저 패리티 테스트**: Python `transformers`(`AutoTokenizer`)와 프로덕션 추론 엔진(Rust `tokenizers`, ONNX Runtime, Triton, vLLM)에 **동일한 한글 NFC 및 NFD 테스트 벡터**를 주입해 토큰 ID 배열과 분류 로짓 편차(`max |Δp| < 1e-4`)를 검증하는 회귀 테스트를 CI에 포함한다.
3. **CI/Pre-commit 정적 위생 게이트**: 빌드 파이프라인에서 파일명 및 RAG/프롬프트 텍스트 본문의 조합용 자모(`U+1100..U+11FF`) 유입과 `NFKC` 역오염(고립 초성 `U+1100..U+1112`)을 스캔해 실패 코드(`Exit Code 2`)로 머지를 차단한다(예: `nfc_watcher ai-audit --content --strict`).

---

## 4. 프로덕션 표준 참조 구현 코드 (Reference Implementations)

### 4.1 Swift / Darwin 시스템 계층: Foundation 우회 · `SF_DATALESS` 방어 · `F_GETPATH` 검증 · `renamex_np`

```swift
import Foundation
import Darwin

/// 1. UAX #15 Strict NFC (호환 자모 'ㅋㅋㅋ' U+314B 및 수식 '²' 100% 보존, NFKC 금지)
@inline(__always)
public func strictNFC(_ s: String) -> String {
    return (s as NSString).precomposedStringWithCanonicalMapping
}

/// 2. 열린 파일 디스크립터에서 APFS 실제 디스크 바이트를 O(1) 역조회 (exists() 착시 우회)
public func trueOnDiskPath(fd: Int32) -> String? {
    var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(fd, F_GETPATH, &buf) == 0 else { return nil }
    return String(cString: buf)
}

/// 3. CloudStorage SF_DATALESS·심볼릭 링크 방어 및 TOCTOU-Free 원자적 NFC 수복
public enum NFCRepairOutcome {
    case normalized(String)
    case alreadyNFC
    case skippedDatalessOrSymlink
    case collisionOrError(Int32)
}

public func atomicNormalizeFilenameOnAPFS(rawPath: String) -> NFCRepairOutcome {
    var st = stat()
    guard rawPath.withCString({ lstat($0, &st) }) == 0 else {
        return .collisionOrError(errno)
    }
    // 클라우드 축출 파일 다운로드 유발 차단 및 심볼릭 링크 보호
    if (st.st_flags & UInt32(SF_DATALESS)) != 0 || (st.st_mode & S_IFMT) == S_IFLNK {
        return .skippedDatalessOrSymlink
    }

    let fd = rawPath.withCString { open($0, O_RDONLY | O_SYMLINK) }
    guard fd >= 0 else { return .collisionOrError(errno) }
    defer { close(fd) }

    guard let diskPath = trueOnDiskPath(fd: fd) else {
        return .collisionOrError(EIO)
    }
    let nsDisk = diskPath as NSString
    let parent = nsDisk.deletingLastPathComponent
    let rawName = nsDisk.lastPathComponent
    let nfcName = strictNFC(rawName)

    if rawName.utf8.elementsEqual(nfcName.utf8) {
        return .alreadyNFC
    }

    let targetPath = (parent == "/") ? "/\(nfcName)" : "\(parent)/\(nfcName)"
    // Foundation FileManager.moveItem 절대 사용 금지! 순수 C 문자열 + renamex_np(RENAME_EXCL) 호출
    let rc = diskPath.withCString { src in
        targetPath.withCString { dst in
            renamex_np(src, dst, UInt32(RENAME_EXCL))
        }
    }
    return (rc == 0) ? .normalized(targetPath) : .collisionOrError(errno)
}
```

### 4.2 Python AI / 백엔드 파이프라인 계층: Dual-Handle Ingress & Clean `0x0800` ZIP

```python
from dataclasses import dataclass
import fcntl
import hashlib
import os
import stat
import unicodedata
import zipfile

F_GETPATH = 50
SF_DATALESS = 0x40000000


@dataclass(frozen=True)
class DualHandleEntry:
    canonical_nfc: str       # DB PK, Vector/BM25 Index, Regex Guardrail, LLM Prompt, Allowlist 전용
    raw_os_path: str         # 실제 OS open() I/O 전용 (Linux 마운트 / 읽기 전용 볼륨 호환)
    inode: int
    sha256_canonical_key: str
    is_nfd_on_disk: bool


def canonicalize_ingress_text(text: str) -> str:
    """AI 파이프라인 표준 텍스트 정화기: Strict NFC만 적용 (NFKC 절대 금지)."""
    return unicodedata.normalize("NFC", text)


def scan_directory_dual_handle(root_dir: str) -> list[DualHandleEntry]:
    """APFS exists() 착시 및 SF_DATALESS 블로킹 없이 디렉터리를 Dual-Handle로 수집."""
    results: list[DualHandleEntry] = []
    with os.scandir(root_dir) as it:  # POSIX readdir() 원시 바이트 직접 반환
        for entry in it:
            st = entry.stat(follow_symlinks=False)
            if getattr(st, "st_flags", 0) & SF_DATALESS:
                continue
            if stat.S_ISLNK(st.st_mode):
                continue
            raw_name = entry.name
            nfc_name = canonicalize_ingress_text(raw_name)
            results.append(
                DualHandleEntry(
                    canonical_nfc=nfc_name,
                    raw_os_path=entry.path,
                    inode=st.st_ino,
                    sha256_canonical_key=hashlib.sha256(nfc_name.encode("utf-8")).hexdigest(),
                    is_nfd_on_disk=(raw_name.encode("utf-8") != nfc_name.encode("utf-8")),
                )
            )
    return results


def create_clean_utf8_zip(entries: list[DualHandleEntry], output_zip: str) -> None:
    """macOS ditto/zip의 0x0800 누락 결함을 피해 NFC + UTF-8 플래그(0x0800) 보장 ZIP 생성."""
    with zipfile.ZipFile(output_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for item in entries:
            # raw_os_path로 안전하게 읽고, ZIP 헤더 아카이브 이름은 반드시 canonical_nfc로 기록
            zf.write(item.raw_os_path, arcname=item.canonical_nfc)
```

---

## 5. 실무 적용 요약 체크리스트 (Quick Action Matrix)

| 대상 영역 | 즉시 적용할 표준 조치 | 검증 명령 (Exit Criteria) |
|---|---|---|
| **개인·팀 macOS 개발 환경** | `git config --global core.precomposeUnicode true` · `core.quotepath false` · `~/.zshrc` 내 `setopt COMBINING_CHARS` | `git config --get core.precomposeUnicode` == `true` |
| **로컬 폴더·ZIP 상시 위생** | 사용자 전체 영역(`$HOME` + `~/Library/CloudStorage` 내부; `~/Library` 시스템·`$HOME/.*` 숨김 캐시·FileProvider 마운트 루트 자동 보호) 및 배포용 ZIP에 POSIX 기반 NFC 데몬·재작성기(`GriveHangulGuard v2.1` 등) 적용 | `nfc_watcher self-test` 및 `nfc_watcher ai-audit --content --strict` Exit `0` |
| **macOS 네이티브 앱 개발** | 파일명 NFC 변환·생성 시 `FileManager` / `URL` 대신 `String.withCString` + POSIX `renamex_np` / `open` 사용, `SF_DATALESS` 선제 필터링 | `readdir(3)` 또는 `fcntl(fd, F_GETPATH)` 바이트가 `ed 95 9c...`(NFC)와 일치 |
| **AI·RAG·가드레일 서버** | Ingress 미들웨어에서 Strict `NFC`(`NFKC` 금지) 강제, OS I/O용 `raw_os_path`와 논리 키 `canonical_nfc` 분리, Python↔Rust/ONNX 토크나이저 일치 CI 게이트 운영 | `make verify-report` (`Exp 1–6`) 전 항목 통과 |
