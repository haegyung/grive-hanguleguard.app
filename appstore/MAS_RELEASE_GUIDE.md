# Mac App Store (MAS) 출시 및 제출 가이드

이 가이드는 **Grive한글가드 (`com.grive.hangulguard`, Team `XYCW3PC8W6`, v2.2.0 Build 9)** 의 Mac App Store 패키징 아키텍처, 사전 검증 결과, 그리고 최종 App Store Connect 업로드 절차를 안내합니다.

---

## 1. Direct 에디션 vs Mac App Store (MAS) 에디션 이원화 구조

기존 로컬 전체 영역 데몬(`/Applications/GriveHangulGuard.app`, Developer ID 공증 에디션)을 전혀 덮어쓰지 않고 두 배포 채널을 완벽히 분리하여 유지합니다.

| 구분 | Direct Developer ID 에디션 (`make app`) | Mac App Store 에디션 (`make mas`) |
| --- | --- | --- |
| **소스 엔트리** | `src/nfc_watcher.swift` + `app/src/main.swift` | `app/src/MASSandboxApp.swift` (단일 인프로세스 엔진) |
| **산출물 위치** | `dist/GriveHangulGuard.app` | `dist/mas/GriveHangulGuard.app` · `dist/GriveHangulGuard-MAS.pkg` |
| **샌드박스** | 비샌드박스 (`Full Disk Access` 전체 `$HOME` 감시) | **100% App Sandbox** (`NSOpenPanel` + Security-Scoped Bookmarks) |
| **백그라운드 실행** | `LaunchAgents` 상주 데몬 | 인앱 `FSEvents` + 메뉴 막대(`NSStatusItem`) + `SMAppService` |
| **서명 인증서** | `Developer ID Application` + `notarytool` | `Apple Distribution` + `3rd Party Mac Developer Installer` |
| **프라이버시 매니페스트** | 선택 사항 | `Contents/Resources/PrivacyInfo.xcprivacy` 필수 내장 (`ITMS-91053` 대응) |

---

## 2. Apple 심사 거절(ITMS / Guideline 2.4.5) 사전 차단 체크리스트

* **Guideline 2.4.5(i) App Sandbox 준수:** `com.apple.security.app-sandbox`, `com.apple.security.files.user-selected.read-write`, `com.apple.security.files.bookmarks.app-scope` 3개 최소 권한만 사용하며, 네트워크 권한을 요청하지 않습니다.
* **비샌드박스 심볼 0건 보장:** `scripts/build_mas.sh` 빌드 단계에서 Mach-O 바이너리 문자열 테이블(`strings`)을 전수 검사하여 `launchctl`, `LaunchAgents`, `Privacy_AllFiles`, `/bin/bash`, `install.sh` 문자열이 단 1건도 포함되지 않음을 자동 검증합니다.
* **ITMS-91053 (Privacy Manifest):** `SystemBootTime`, `FileTimestamp`, `DiskSpace`, `UserDefaults`(`CA92.1` 앱 자체 설정 및 북마크 복원 용도) 선언이 담긴 `PrivacyInfo.xcprivacy`를 리소스에 내장했습니다.
* **ITMS-90242 (App Category):** `Info.plist`에 `LSApplicationCategoryType = public.app-category.developer-tools` 및 `ITSAppUsesNonExemptEncryption = false`를 명시했습니다.
* **ITMS-91109 (Extended Attributes):** 코드 서명 직전 `xattr -cr`로 Finder 격리 속성·리소스 포크를 제거합니다.
* **Universal Binary (`arm64` + `x86_64`):** Apple Silicon과 Intel Mac 모두에서 네이티브 구동되도록 `lipo`로 병합했습니다.
* **스크린샷 규격 (`2880 x 1800`, 16:10, 알파 채널 없는 24-bit RGB PNG):** `appstore/screenshots/ko/`(한국어 3종) 및 `appstore/screenshots/en/`(영어 3종)에 준비되어 있습니다.

---

## 3. App Store Connect 최종 업로드 절차 (2가지 경로)

외부 스토어 실제출은 계정 소유자의 최종 승인 경계(Gate 3)이므로, 로컬 빌드·서명·검증까지 모두 완료해 두었습니다. 아래 두 경로 중 편한 방법으로 즉시 업로드할 수 있습니다.

### 경로 A — Xcode 2클릭 Archive & 자동 프로비저닝 업로드 (가장 간편 · 권장)

Apple 서버에 `com.grive.hangulguard` App ID 및 Mac App Store Provisioning Profile을 자동 생성·내장(`embedded.provisionprofile`)해 주므로 첫 출시 시 가장 확실합니다.

1. 터미널 또는 Finder에서 Xcode 프로젝트를 엽니다.
   ```bash
   open appstore/GriveHangulGuard.xcodeproj
   ```
2. Xcode 상단 메뉴에서 **Product -> Destination -> Any Mac (Apple Silicon, Intel)** 을 확인한 뒤 **Product -> Archive** 를 클릭합니다.
3. Organizer 창이 열리면 **Distribute App -> App Store Connect -> Upload** 를 클릭합니다.
4. 업로드 완료 후 [App Store Connect](https://appstoreconnect.apple.com) 에서 `appstore/APP_STORE_CONNECT_METADATA.md`의 텍스트와 `appstore/screenshots/{ko,en}/*.png` 스크린샷 3장을 드래그해 등록합니다.

### 경로 B — CLI `.pkg` 빌드 + Transporter 앱 업로드

Apple Developer 포털에서 내려받은 `.provisionprofile` 파일을 `appstore/profiles/` 폴더에 넣은 뒤 `make mas`를 실행하면 `Contents/embedded.provisionprofile`이 자동 내장된 서명 패키지가 생성됩니다.

```bash
mkdir -p appstore/profiles
# 다운로드한 Mac_App_Store.provisionprofile 파일을 appstore/profiles/ 에 복사한 뒤:
make mas
open -a Transporter dist/GriveHangulGuard-MAS.pkg
```
