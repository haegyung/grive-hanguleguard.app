.PHONY: all build app install uninstall test sim audit clean

all: build app

build:
	@echo "🔨 Swift 네이티브 바이너리(v2.0.0) 빌드 중..."
	swiftc -O src/nfc_watcher.swift -o bin/nfc_watcher
	@echo "✅ 빌드 완료: bin/nfc_watcher"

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

test: sim
	@echo "🧪 라이브 데몬 + POSIX readdir() 기능 테스트 실행 중..."
	@python3 -B -W error::ResourceWarning tests/live_daemon_smoke.py

clean:
	@rm -f bin/nfc_watcher
	@echo "🧹 빌드 산출물 정리 완료"
