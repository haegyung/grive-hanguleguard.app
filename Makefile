.PHONY: all icon build app mas install uninstall test sim audit verify-report clean

all: build app

mas:
	@bash scripts/build_mas.sh

icon:
	@echo "🎨 AppIcon.svg -> Chrome Headless -> AppIcon.icns 생성 중..."
	@python3 -B -W error::ResourceWarning scripts/generate_icns.py

build:
	@echo "🔨 Swift Universal 네이티브 바이너리(v2.2.0, arm64 + x86_64, macOS 13.0+) 빌드 중..."
	@mkdir -p bin .build_tmp
	swiftc -O -target arm64-apple-macos13.0 src/nfc_watcher.swift -o .build_tmp/nfc_watcher_arm64
	swiftc -O -target x86_64-apple-macos13.0 src/nfc_watcher.swift -o .build_tmp/nfc_watcher_x86_64
	lipo -create .build_tmp/nfc_watcher_arm64 .build_tmp/nfc_watcher_x86_64 -output bin/nfc_watcher
	@rm -rf .build_tmp
	@SIGN_ID="$${GRIVE_CODESIGN_IDENTITY:-}"; \
	if [ -z "$$SIGN_ID" ]; then \
		if security find-identity -v -p codesigning 2>/dev/null | grep -q "ACD36185D15F5900A601FFDF7D9D65AD081B5F88"; then \
			SIGN_ID="ACD36185D15F5900A601FFDF7D9D65AD081B5F88"; \
		else \
			SIGN_ID=$$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/{print $$2; exit}'); \
		fi; \
	fi; \
	if [ -n "$$SIGN_ID" ]; then \
		codesign --force --options runtime --timestamp --identifier "com.grive.hangulguard.daemon" --sign "$$SIGN_ID" bin/nfc_watcher; \
		echo "✅ 빌드 및 Developer ID 서명 완료: bin/nfc_watcher"; \
	else \
		codesign -s - --force --identifier "com.grive.hangulguard.daemon" bin/nfc_watcher >/dev/null 2>&1 || true; \
		echo "✅ 빌드 및 Ad-hoc 서명 완료: bin/nfc_watcher"; \
	fi

app: build
	@bash app/build_app.sh

install:
	@bash install.sh

uninstall:
	@bash uninstall.sh

sim: build
	@python3 -B -W error::ResourceWarning tests/hermetic_subcutaneous_simulation.py

audit: build
	@./bin/nfc_watcher ai-audit --content .

verify-report:
	@python3 -B -W error::ResourceWarning tests/reproduce_ai_engineering_report.py --with-models

test: sim
	@echo "🧪 라이브 데몬 + POSIX readdir() 기능 테스트 실행 중..."
	@python3 -B -W error::ResourceWarning tests/live_daemon_smoke.py

clean:
	@rm -f bin/nfc_watcher
	@echo "🧹 빌드 산출물 정리 완료"
