import SwiftUI
import AppKit
import SQLite3
import Darwin

// MARK: - Models

struct AuditEntry: Identifiable, Hashable {
    let id: Int
    let sessionId: String?
    let sourceType: String
    let originalPath: String
    let originalName: String
    let targetPath: String
    let targetName: String
    let status: String // "SUCCESS", "FAILED", "DRY_RUN"
    let errorReason: String?
    let timestamp: String
}

struct AIAuditSummary {
    let targetLabel: String
    let targetPath: String?
    let totalEntries: Int
    let skippedDataless: Int
    let nfdFilenames: Int
    let regexBypassFilenames: Int
    let byteInflationPct: Double
    let textFilesScanned: Int
    let nfdContentFiles: Int
    let nfdContentJamoScalars: Int
    let nfkcSensitiveFiles: Int
    let nfkcDamagedFiles: Int
    let gitPrecompose: String
    let isClean: Bool
}

// MARK: - POSIX Ground-Truth APFS Helper (Immune to APFS exists() Optical Illusion)

private func readRawDiskEntryBytes(dirPath: String, targetInode: UInt64) -> [UInt8]? {
    guard let dir = dirPath.withCString({ opendir($0) }) else { return nil }
    defer { closedir(dir) }
    let cleanDir = dirPath.hasSuffix("/") && dirPath != "/" ? String(dirPath.dropLast()) : dirPath

    while let dp = readdir(dir) {
        let nameLen = Int(dp.pointee.d_namlen)
        var rawBytes = [UInt8](repeating: 0, count: nameLen)
        withUnsafePointer(to: dp.pointee.d_name) { namePtr in
            namePtr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { u8Ptr in
                for i in 0..<nameLen { rawBytes[i] = u8Ptr[i] }
            }
        }
        guard let name = String(bytes: rawBytes, encoding: .utf8), name != ".", name != ".." else { continue }
        let fullPath = "\(cleanDir)/\(name)"
        var st = stat()
        if fullPath.withCString({ lstat($0, &st) }) == 0 && st.st_ino == targetInode {
            return rawBytes
        }
    }
    return nil
}

// MARK: - Process & System Manager

class AppStateManager: ObservableObject {
    @Published var isDaemonRunning: Bool = false
    @Published var daemonPID: String = "-"
    @Published var logLines: [String] = []
    @Published var statusMessage: String = "상태를 확인하고 있습니다..."
    @Published var testResult: String? = nil
    @Published var scanResult: String? = nil
    @Published var isWorking: Bool = false
    @Published var isScanning: Bool = false
    
    // Audit Ledger state
    @Published var auditRecords: [AuditEntry] = []
    @Published var totalSuccessCount: Int = 0
    @Published var totalFailedCount: Int = 0
    @Published var auditFilter: String = "ALL" // "ALL", "FAILED", "SUCCESS"
    
    // Live Scan Streaming Progress State
    @Published var scanPhaseText: String = "대기 중"
    @Published var scanCurrent: Int = 0
    @Published var scanTotal: Int = 0
    @Published var scanFixedCount: Int = 0
    @Published var scanFailCount: Int = 0
    @Published var scanCurrentPath: String = ""
    @Published var liveConvertedItems: [String] = []
    
    // Auto-Clean ZIP Option
    @Published var autoCleanZip: Bool = true
    
    // AI Readiness Guard State (v2.2)
    @Published var isAuditingAI: Bool = false
    @Published var aiAuditSummary: AIAuditSummary? = nil
    @Published var aiActionMessage: String? = nil
    @Published var gitPrecomposeStatus: String = "확인 중..."

    // First-Run Onboarding, TCC Permissions & Bootstrap Wizard State (v2.2)
    @Published var showBootstrapWizard: Bool = false
    @Published var isBootstrapped: Bool = false
    @Published var fdaGranted: Bool = false
    @Published var daemonFdaGranted: Bool = false
    @Published var allFoldersAccessible: Bool = false
    @Published var zshCombiningChars: Bool = false
    @Published var isBootstrapping: Bool = false
    @Published var bootstrapStepNumber: Int = 0
    @Published var bootstrapStepMessage: String = "대기 중"
    @Published var bootstrapFinishedMessage: String? = nil
    private var didEvaluateInitialOnboarding: Bool = false
    
    private var currentScanProcess: Process?
    
    private let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/state/finder-tools/nfc_watcher.log")
    private let dbPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/state/finder-tools/hangul_guard.db").path
    private let configFileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/finder-tools/watcher_config.json")
    private let plistLabel = "com.grive.hangulguard"
    private var timer: Timer?
    
    init() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshState()
            self?.refreshAuditDB()
            self?.refreshConfig()
            self?.refreshGitPrecomposeStatus()
            self?.refreshPermissionsAndBootstrap(autoOpenIfNeeded: true)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.refreshState()
            if self.showBootstrapWizard && !self.isBootstrapping {
                self.refreshPermissionsAndBootstrap(autoOpenIfNeeded: false)
            }
        }
    }
    
    func resolveBundledFirstWatcherPath() -> String {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/nfc_watcher").path
        if FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        let devBin = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("bin/nfc_watcher").path
        if FileManager.default.isExecutableFile(atPath: devBin) {
            return devBin
        }
        return resolveWatcherBinaryPath()
    }

    func resolveWatcherBinaryPath() -> String {
        let installed = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/finder-tools/nfc_watcher").path
        if FileManager.default.isExecutableFile(atPath: installed) {
            return installed
        }
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/nfc_watcher").path
        if FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        let devBin = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("bin/nfc_watcher").path
        if FileManager.default.isExecutableFile(atPath: devBin) {
            return devBin
        }
        return installed
    }
    
    func refreshGitPrecomposeStatus() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let bin = self.resolveBundledFirstWatcherPath()
            let task = Process()
            let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: bin)
            task.arguments = ["check-permissions", "--json"]
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            var status = "unset"
            do {
                try task.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let val = json["git_core_precompose_unicode"] as? String, !val.isEmpty {
                    status = val
                }
            } catch {}
            DispatchQueue.main.async {
                self.gitPrecomposeStatus = status
            }
        }
    }
    
    func enableGitPrecomposeUnicode() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let bin = self.resolveBundledFirstWatcherPath()
            let task = Process()
            task.executableURL = URL(fileURLWithPath: bin)
            task.arguments = ["config", "fix-git"]
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try? task.run()
            task.waitUntilExit()
            self.refreshGitPrecomposeStatus()
            DispatchQueue.main.async {
                self.aiActionMessage = "Git 전역 설정 완료: core.precomposeUnicode = true (macOS Git NFD 경로 오염 차단)"
            }
        }
    }
    
    func refreshConfig() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            var enabled = true
            if FileManager.default.fileExists(atPath: self.configFileURL.path),
               let data = try? Data(contentsOf: self.configFileURL),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let val = json["auto_clean_zip"] as? Bool {
                enabled = val
            }
            DispatchQueue.main.async {
                self.autoCleanZip = enabled
            }
        }
    }
    
    func toggleAutoCleanZip() {
        let newSetting = !autoCleanZip
        autoCleanZip = newSetting
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let homeDir = FileManager.default.homeDirectoryForCurrentUser
            let defaultRoots = [
                homeDir.path,
                homeDir.appendingPathComponent("Library/CloudStorage").path,
                homeDir.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs").path
            ].filter { FileManager.default.fileExists(atPath: $0) }
            var dict: [String: Any] = [
                "watch_paths": defaultRoots,
                "auto_clean_zip": newSetting
            ]
            if FileManager.default.fileExists(atPath: self.configFileURL.path),
               let data = try? Data(contentsOf: self.configFileURL),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                dict = json
                dict["auto_clean_zip"] = newSetting
            }
            if let outData = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]) {
                try? FileManager.default.createDirectory(at: self.configFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? outData.write(to: self.configFileURL)
            }
        }
    }
    
    deinit {
        timer?.invalidate()
    }
    
    func refreshState() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            
            // 1. Check daemon via /bin/launchctl directly (zero shell spawning, deadlock-safe pipe read)
            let task = Process()
            let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            task.arguments = ["list"]
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            
            var running = false
            var pid = "-"
            var message = "실시간 감시 데몬이 설치되지 않았습니다."
            
            do {
                try task.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                if let output = String(data: data, encoding: .utf8) {
                    if let matchedLine = output.split(separator: "\n").first(where: { $0.contains(self.plistLabel) }) {
                        let parts = matchedLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
                        if let first = parts.first, first != "-" {
                            running = true
                            pid = String(first)
                            message = "실시간 감시 데몬이 정상 작동 중입니다."
                        } else {
                            running = false
                            pid = "-"
                            message = "데몬이 등록되어 있으나 현재 대기 중입니다."
                        }
                    }
                }
            } catch {
                running = false
                pid = "-"
                message = "데몬 상태 확인 실패"
            }
            
            // 2. Read latest logs in background
            var latestLogs: [String] = []
            if FileManager.default.fileExists(atPath: self.logURL.path) {
                if let content = try? String(contentsOf: self.logURL, encoding: .utf8) {
                    let lines = content.components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    latestLogs = Array(lines.suffix(15))
                }
            }
            
            DispatchQueue.main.async {
                self.isDaemonRunning = running
                self.daemonPID = pid
                self.statusMessage = message
                if !latestLogs.isEmpty {
                    self.logLines = latestLogs
                }
            }
        }
    }
    
    func refreshAuditDB() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            guard FileManager.default.fileExists(atPath: self.dbPath) else { return }
            
            var db: OpaquePointer?
            if sqlite3_open_v2(self.dbPath, &db, SQLITE_OPEN_READONLY, nil) != SQLITE_OK {
                return
            }
            defer { sqlite3_close(db) }
            
            // 1. Get counts
            var successCount = 0
            var failCount = 0
            var countStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT status, COUNT(*) FROM audit_records GROUP BY status;", -1, &countStmt, nil) == SQLITE_OK {
                while sqlite3_step(countStmt) == SQLITE_ROW {
                    let st = String(cString: sqlite3_column_text(countStmt, 0))
                    let cnt = sqlite3_column_int(countStmt, 1)
                    if st == "SUCCESS" { successCount = Int(cnt) }
                    if st == "FAILED" { failCount = Int(cnt) }
                }
            }
            sqlite3_finalize(countStmt)
            
            // 2. Fetch latest records
            var records = [AuditEntry]()
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, session_id, source_type, original_path, original_name, target_path, target_name, status, error_reason, timestamp
            FROM audit_records 
            ORDER BY id DESC 
            LIMIT 150;
            """
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let id = sqlite3_column_int(stmt, 0)
                    let sid = sqlite3_column_text(stmt, 1) != nil ? String(cString: sqlite3_column_text(stmt, 1)) : nil
                    let source = String(cString: sqlite3_column_text(stmt, 2))
                    let origPath = String(cString: sqlite3_column_text(stmt, 3))
                    let origName = String(cString: sqlite3_column_text(stmt, 4))
                    let targetPath = String(cString: sqlite3_column_text(stmt, 5))
                    let targetName = String(cString: sqlite3_column_text(stmt, 6))
                    let status = String(cString: sqlite3_column_text(stmt, 7))
                    let err = sqlite3_column_text(stmt, 8) != nil ? String(cString: sqlite3_column_text(stmt, 8)) : nil
                    let time = sqlite3_column_text(stmt, 9) != nil ? String(cString: sqlite3_column_text(stmt, 9)) : ""
                    
                    records.append(AuditEntry(
                        id: Int(id),
                        sessionId: sid,
                        sourceType: source,
                        originalPath: origPath,
                        originalName: origName,
                        targetPath: targetPath,
                        targetName: targetName,
                        status: status,
                        errorReason: err,
                        timestamp: time
                    ))
                }
            }
            sqlite3_finalize(stmt)
            
            DispatchQueue.main.async {
                self.totalSuccessCount = successCount
                self.totalFailedCount = failCount
                self.auditRecords = records
            }
        }
    }
    
    func runInstall(projectDir: String) {
        // Self-contained installation via bundled helper (works anywhere, even /Applications without Git repo)
        runOneClickBootstrap()
    }
    
    func runUninstall(projectDir: String) {
        isWorking = true
        statusMessage = "모듈을 완전히 제거하고 있습니다..."
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let srcHelper = self.resolveBundledFirstWatcherPath()
            let tmpHelper = (NSTemporaryDirectory() as NSString).appendingPathComponent("grive_uninstall_\(UUID().uuidString.prefix(8))")
            let execPath: String
            if (try? FileManager.default.copyItem(atPath: srcHelper, toPath: tmpHelper)) != nil {
                _ = tmpHelper.withCString { chmod($0, mode_t(0o755)) }
                execPath = tmpHelper
            } else {
                execPath = srcHelper
            }
            defer {
                if execPath == tmpHelper {
                    try? FileManager.default.removeItem(atPath: tmpHelper)
                }
            }

            let task = Process()
            task.executableURL = URL(fileURLWithPath: execPath)
            task.arguments = ["uninstall", "--purge-data"]
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try? task.run()
            task.waitUntilExit()
            
            DispatchQueue.main.async {
                self.isWorking = false
                self.isBootstrapped = false
                self.refreshState()
                self.refreshAuditDB()
                self.refreshPermissionsAndBootstrap(autoOpenIfNeeded: false)
            }
        }
    }
    
    private func runLaunchctl(_ args: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = args
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus
        } catch {
            return -1
        }
    }

    func toggleDaemon() {
        let uid = getuid()
        let plistTarget = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(plistLabel).plist").path
        
        if isDaemonRunning {
            if runLaunchctl(["bootout", "gui/\(uid)/\(plistLabel)"]) != 0 {
                _ = runLaunchctl(["unload", plistTarget])
            }
        } else {
            if runLaunchctl(["bootstrap", "gui/\(uid)", plistTarget]) != 0 {
                _ = runLaunchctl(["load", "-w", plistTarget])
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.refreshState()
            self.refreshAuditDB()
        }
    }
    
    func runSelfTest() {
        testResult = "POSIX readdir() 기반 APFS 실측 자가 진단을 수행 중입니다..."
        DispatchQueue.global(qos: .userInitiated).async {
            let desktopPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop").path
            let nfcName = ("한글가드_UI_자가진단.txt" as NSString).precomposedStringWithCanonicalMapping
            let nfdName = (nfcName as NSString).decomposedStringWithCanonicalMapping
            let nfdPath = "\(desktopPath)/\(nfdName)"
            let nfcPath = "\(desktopPath)/\(nfcName)"
            let nfdBytes = Array(nfdName.utf8)
            let nfcBytes = Array(nfcName.utf8)

            // 1. Create genuine NFD file via POSIX open() bypassing Cocoa URL
            var createdAsNfd = false
            var convertedToNfc = false
            let fd = nfdPath.withCString { open($0, O_CREAT | O_WRONLY | O_TRUNC, 0o644) }
            if fd >= 0 {
                let payload = "Self-test UI payload (POSIX)"
                _ = payload.withCString { write(fd, $0, strlen($0)) }
                close(fd)

                var st = stat()
                if nfdPath.withCString({ lstat($0, &st) }) == 0 {
                    let targetIno = st.st_ino
                    if let beforeBytes = readRawDiskEntryBytes(dirPath: desktopPath, targetInode: targetIno) {
                        createdAsNfd = (beforeBytes == nfdBytes)
                    }
                    // Allow FSEvents daemon up to 0.7s to normalize
                    Thread.sleep(forTimeInterval: 0.7)
                    // 2. Verify TRUE on-disk bytes via POSIX readdir() (immune to APFS exists() illusion!)
                    if let afterBytes = readRawDiskEntryBytes(dirPath: desktopPath, targetInode: targetIno) {
                        convertedToNfc = (afterBytes == nfcBytes)
                    }
                }
                _ = nfcPath.withCString { unlink($0) }
                _ = nfdPath.withCString { unlink($0) }
            }

            // 3. Strict NFC-only check (NFKC trap immunity)
            let compatSafe = ("ㅋㅋㅋ" as NSString).precomposedStringWithCanonicalMapping
                .unicodeScalars.map { $0.value } == [0x314B, 0x314B, 0x314B]
            let mathSafe = ("E = mc²" as NSString).precomposedStringWithCanonicalMapping == "E = mc²"

            DispatchQueue.main.async {
                if createdAsNfd && convertedToNfc && compatSafe && mathSafe {
                    self.testResult = "자가 진단 성공 (POSIX 실측): 디스크 NFD(\(nfdBytes.count)B) ➔ 순수 NFC(\(nfcBytes.count)B) 자동 결합 확인 · NFKC 함정 보존(ㅋㅋㅋ/E=mc²) 통과"
                } else if !createdAsNfd {
                    self.testResult = "진단 실패: 바탕화면 쓰기 권한을 확인해 주세요 (POSIX NFD 파일 생성 불가)."
                } else {
                    self.testResult = "진단 실패 (APFS 착시 차단): 디스크 카탈로그가 여전히 NFD(\(nfdBytes.count)B)입니다. 데몬 가동 및 전체 디스크 접근 권한을 확인해 주세요."
                }
                self.refreshAuditDB()
            }
        }
    }

    func runAIAudit(targetPath: String?) {
        isAuditingAI = true
        aiActionMessage = nil
        let targetLabel = targetPath ?? "사용자 전체 영역 ($HOME + CloudStorage)"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let binaryPath = self.resolveWatcherBinaryPath()
            let task = Process()
            let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: binaryPath)
            var args = ["ai-audit", "--content", "--json"]
            if let p = targetPath { args.append(p) }
            task.arguments = args
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice

            var parsedSummary: AIAuditSummary? = nil
            var errMsg: String? = nil

            do {
                try task.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let m = json["metrics"] as? [String: Any] {
                    parsedSummary = AIAuditSummary(
                        targetLabel: targetLabel,
                        targetPath: targetPath,
                        totalEntries: m["total_entries_scanned"] as? Int ?? 0,
                        skippedDataless: m["skipped_dataless"] as? Int ?? 0,
                        nfdFilenames: m["nfd_filenames"] as? Int ?? 0,
                        regexBypassFilenames: m["regex_bypass_filenames"] as? Int ?? 0,
                        byteInflationPct: m["filename_byte_inflation_pct"] as? Double ?? 0.0,
                        textFilesScanned: m["text_files_scanned"] as? Int ?? 0,
                        nfdContentFiles: m["nfd_content_files"] as? Int ?? 0,
                        nfdContentJamoScalars: m["nfd_content_jamo_scalars"] as? Int ?? 0,
                        nfkcSensitiveFiles: m["nfkc_sensitive_files"] as? Int ?? 0,
                        nfkcDamagedFiles: m["nfkc_damaged_lone_choseong_files"] as? Int ?? 0,
                        gitPrecompose: m["git_core_precompose_unicode"] as? String ?? "unset",
                        isClean: json["clean"] as? Bool ?? false
                    )
                } else {
                    errMsg = "AI 감사 결과를 파싱하지 못했습니다. nfc_watcher v2.0 설치 상태를 확인해 주세요."
                }
            } catch {
                errMsg = "AI 감사 실행 실패: \(error.localizedDescription)"
            }

            DispatchQueue.main.async {
                self.isAuditingAI = false
                if let s = parsedSummary {
                    self.aiAuditSummary = s
                    self.gitPrecomposeStatus = s.gitPrecompose
                }
                if let e = errMsg {
                    self.aiActionMessage = e
                }
            }
        }
    }

    func selectFolderAndAIAudit() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "AI 위생 감사 실행"
        panel.message = "RAG 문서, 프롬프트, 코드 저장소 등 NFD 오염 및 NFKC 함정을 진단할 폴더를 선택하세요."
        if panel.runModal() == .OK, let url = panel.url {
            runAIAudit(targetPath: url.path)
        }
    }

    func runPurifyTextContent(targetPath: String) {
        isAuditingAI = true
        aiActionMessage = "본문 NFC 정화 중 (NFKC 미사용 · 수식/호환자모 보존)..."
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let binaryPath = self.resolveWatcherBinaryPath()
            let task = Process()
            let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: binaryPath)
            task.arguments = ["normalize-text", "--in-place", "--json", targetPath]
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice

            var msg = "본문 정화 완료"
            do {
                try task.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let mod = json["files_needing_nfc"] as? Int ?? 0
                    let jamo = json["jamo_scalars_composed"] as? Int ?? 0
                    msg = "본문 NFC 정화 완료: \(mod)개 파일에서 조합용 자모 \(jamo)개 결합 (ㅋㅋㅋ·E=mc² 보존)"
                }
            } catch {
                msg = "본문 정화 오류: \(error.localizedDescription)"
            }

            DispatchQueue.main.async {
                self.aiActionMessage = msg
                self.refreshAuditDB()
                self.runAIAudit(targetPath: targetPath)
            }
        }
    }
    
    func cancelScan() {
        if let proc = currentScanProcess, proc.isRunning {
            proc.terminate()
            currentScanProcess = nil
            scanPhaseText = "스캔이 사용자에 의해 안전하게 중단되었습니다."
            isScanning = false
            refreshState()
            refreshAuditDB()
        }
    }
    
    func runDeepScan(targetPath: String?) {
        isScanning = true
        scanResult = nil
        scanPhaseText = "1단계: 디렉터리 내 파일 탐색 및 인덱싱 중..."
        scanCurrent = 0
        scanTotal = 0
        scanFixedCount = 0
        scanFailCount = 0
        scanCurrentPath = ""
        liveConvertedItems = []
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let binaryPath = self.resolveWatcherBinaryPath()
            
            let task = Process()
            let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: binaryPath)
            
            var args = ["scan", "--gui-progress"]
            if let path = targetPath {
                args.append(path)
            }
            task.arguments = args
            task.standardOutput = pipe
            task.standardError = pipe
            self.currentScanProcess = task
            
            var lineBuffer = ""
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let self = self else { return }
                if let chunk = String(data: data, encoding: .utf8) {
                    lineBuffer += chunk
                    while let newlineRange = lineBuffer.range(of: "\n") {
                        let rawLine = String(lineBuffer[..<newlineRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                        lineBuffer.removeSubrange(..<newlineRange.upperBound)
                        self.parseStreamLine(rawLine)
                    }
                }
            }
            
            do {
                try task.run()
                task.waitUntilExit()
            } catch {
                DispatchQueue.main.async {
                    self.scanResult = "스캔 실행 실패: \(error.localizedDescription)"
                }
            }
            
            pipe.fileHandleForReading.readabilityHandler = nil
            
            DispatchQueue.main.async {
                self.isScanning = false
                self.currentScanProcess = nil
                self.refreshState()
                self.refreshAuditDB()
            }
        }
    }
    
    private func parseStreamLine(_ line: String) {
        guard line.hasPrefix("[STREAM:") && line.hasSuffix("]") else { return }
        let payload = String(line.dropFirst("[STREAM:".count).dropLast(1))
        let parts = payload.components(separatedBy: ":")
        guard let command = parts.first else { return }
        
        DispatchQueue.main.async {
            switch command {
            case "COLLECT":
                if parts.count >= 3 {
                    let count = Int(parts[1]) ?? 0
                    let path = parts.dropFirst(2).joined(separator: ":")
                    self.scanPhaseText = "1단계: 파일 수집 중 (\(count)개 발견)..."
                    self.scanCurrentPath = path
                }
            case "COLLECT_DONE":
                if parts.count >= 2 {
                    let total = Int(parts[1]) ?? 0
                    self.scanTotal = total
                    self.scanPhaseText = "2단계: 자모 분석 및 수복 중 (총 \(total)개)..."
                }
            case "PROGRESS":
                if parts.count >= 6 {
                    let curr = Int(parts[1]) ?? 0
                    let tot = Int(parts[2]) ?? 0
                    let fixed = Int(parts[3]) ?? 0
                    let failed = Int(parts[4]) ?? 0
                    let path = parts.dropFirst(5).joined(separator: ":")
                    
                    self.scanCurrent = curr
                    self.scanTotal = tot
                    self.scanFixedCount = fixed
                    self.scanFailCount = failed
                    self.scanCurrentPath = path
                    
                    let pct = tot > 0 ? Int((Double(curr) / Double(tot)) * 100.0) : 0
                    self.scanPhaseText = "2단계: 정밀 수복 중 \(pct)% (\(curr)/\(tot))"
                }
            case "CONVERTED":
                if parts.count >= 3 {
                    let orig = parts[1]
                    let nfc = parts[2]
                    self.liveConvertedItems.insert("[OK] '\(orig)' -> '\(nfc)'", at: 0)
                    if self.liveConvertedItems.count > 6 {
                        self.liveConvertedItems.removeLast()
                    }
                }
            case "FAILED":
                if parts.count >= 3 {
                    let orig = parts[1]
                    let reason = parts[2]
                    self.liveConvertedItems.insert("[ERR] '\(orig)': \(reason)", at: 0)
                    if self.liveConvertedItems.count > 6 {
                        self.liveConvertedItems.removeLast()
                    }
                }
            case "BOOTSTRAP_STEP":
                if parts.count >= 3 {
                    let stepNo = Int(parts[1]) ?? 0
                    let msg = parts.dropFirst(2).joined(separator: ":")
                    self.bootstrapStepNumber = stepNo
                    self.bootstrapStepMessage = msg
                    self.scanPhaseText = "[\(stepNo)/5] \(msg)"
                }
            case "BOOTSTRAP_COMPLETE":
                if parts.count >= 4 {
                    let tot = parts[1]
                    let fixed = parts[2]
                    let failed = parts[3]
                    self.bootstrapFinishedMessage = "전체 사용자 영역 부트스트랩 및 초기 NFC 정규화 완료 (검사: \(tot)개 · 수복: \(fixed)건 · 실패: \(failed)건)"
                }
            case "DONE":
                if parts.count >= 5 {
                    let dur = parts[1]
                    let tot = parts[2]
                    let fixed = parts[3]
                    let failed = parts[4]
                    self.scanResult = "스캔 완료 (\(dur)초) | 검사: \(tot)개 | 수복 완료: \(fixed)개 | 실패: \(failed)개"
                    self.scanPhaseText = "수복 작업 완료"
                }
            default:
                break
            }
        }
    }

    func refreshPermissionsAndBootstrap(autoOpenIfNeeded: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let bin = self.resolveBundledFirstWatcherPath()
            let task = Process()
            let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: bin)
            task.arguments = ["check-permissions", "--json"]
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            do {
                try task.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let fda = json["caller_fda_granted"] as? Bool ?? false
                    let dFda = json["daemon_fda_granted"] as? Bool ?? fda
                    let foldersOk = json["all_user_folders_accessible"] as? Bool ?? false
                    let boot = json["bootstrapped"] as? Bool ?? false
                    let dRun = json["daemon_running"] as? Bool ?? false
                    let gitP = json["git_core_precompose_unicode"] as? String ?? "unset"
                    let zshC = json["zshrc_combining_chars"] as? Bool ?? false
                    DispatchQueue.main.async {
                        self.fdaGranted = fda
                        self.daemonFdaGranted = dFda
                        self.allFoldersAccessible = foldersOk
                        self.isBootstrapped = boot
                        self.gitPrecomposeStatus = gitP
                        self.zshCombiningChars = zshC
                        if autoOpenIfNeeded && !self.didEvaluateInitialOnboarding {
                            self.didEvaluateInitialOnboarding = true
                            if !boot || !dRun || !foldersOk {
                                self.showBootstrapWizard = true
                            }
                        }
                    }
                }
            } catch {}
        }
    }

    func requestProtectedFoldersConsent() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            for rel in ["Desktop", "Documents", "Downloads", "Library/CloudStorage", "Library/Mobile Documents/com~apple~CloudDocs"] {
                let p = "\(home)/\(rel)"
                if let d = p.withCString({ opendir($0) }) {
                    closedir(d)
                }
            }
            self.refreshPermissionsAndBootstrap(autoOpenIfNeeded: false)
        }
    }

    func revealDaemonBinaryInFinder() {
        let installed = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/finder-tools/nfc_watcher").path
        let target = FileManager.default.fileExists(atPath: installed) ? installed : resolveBundledFirstWatcherPath()
        NSWorkspace.shared.selectFile(target, inFileViewerRootedAtPath: "")
    }

    func runOneClickBootstrap() {
        isBootstrapping = true
        isScanning = true
        bootstrapFinishedMessage = nil
        testResult = nil
        bootstrapStepNumber = 1
        bootstrapStepMessage = "전체 사용자 영역 부트스트래핑을 시작합니다..."
        scanPhaseText = "[1/5] 시스템 구성 요소 준비 중..."
        scanCurrent = 0
        scanTotal = 0
        scanFixedCount = 0
        scanFailCount = 0
        scanCurrentPath = ""
        liveConvertedItems = []

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let binaryPath = self.resolveBundledFirstWatcherPath()
            let bundleRoot = Bundle.main.bundleURL.path

            let task = Process()
            let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: binaryPath)
            task.arguments = ["bootstrap", "--bundle-root", bundleRoot, "--gui-progress"]
            task.standardOutput = pipe
            task.standardError = pipe
            self.currentScanProcess = task

            var lineBuffer = ""
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let self = self else { return }
                if let chunk = String(data: data, encoding: .utf8) {
                    lineBuffer += chunk
                    while let newlineRange = lineBuffer.range(of: "\n") {
                        let rawLine = String(lineBuffer[..<newlineRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                        lineBuffer.removeSubrange(..<newlineRange.upperBound)
                        self.parseStreamLine(rawLine)
                    }
                }
            }

            do {
                try task.run()
                task.waitUntilExit()
            } catch {
                DispatchQueue.main.async {
                    self.bootstrapFinishedMessage = "부트스트랩 오류: \(error.localizedDescription)"
                }
            }

            pipe.fileHandleForReading.readabilityHandler = nil

            DispatchQueue.main.async {
                self.isBootstrapping = false
                self.isScanning = false
                self.currentScanProcess = nil
                self.refreshState()
                self.refreshConfig()
                self.refreshAuditDB()
                self.refreshPermissionsAndBootstrap(autoOpenIfNeeded: false)
                self.runSelfTest()
            }
        }
    }
    
    func selectFolderAndScan() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "이 폴더 전수 수복"
        panel.message = "기존 한글 자모 분리를 일괄 결합할 폴더나 외장 드라이브를 선택하세요."
        
        if panel.runModal() == .OK, let selectedURL = panel.url {
            runDeepScan(targetPath: selectedURL.path)
        }
    }
    
    private func shell(_ command: String) -> String {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        task.arguments = ["-c", command]
        task.standardOutput = pipe
        try? task.run()
        task.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

// MARK: - Permission Helpers

struct PermissionHelper {
    static func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
    
    static func openLoginItems() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
    
    static func openQuickActionsExtensions() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Extensions") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - gRive x xsDesignSystems Canonical Brand Theme (Light / Dark Adaptive)

enum GriveBrandTheme {
    // Restrained curvature grammar (xsDesignSystems: 2pt badges, 4pt cards/buttons, 6pt shells)
    static let radiusSmall: CGFloat = 2
    static let radiusMedium: CGFloat = 4
    static let radiusLarge: CGFloat = 6

    private static func dynamicColor(light: UInt32, dark: UInt32) -> Color {
        Color(NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        })
    }

    static let canvas       = dynamicColor(light: 0xF8FAFC, dark: 0x0B0F17)
    static let surface      = dynamicColor(light: 0xFFFFFF, dark: 0x121A24)
    static let subtle       = dynamicColor(light: 0xEFF4F9, dark: 0x192432)
    static let inkTitle     = dynamicColor(light: 0x0B1220, dark: 0xF8FAFC)
    static let inkBody      = dynamicColor(light: 0x172030, dark: 0xE2E8F0)
    static let inkMuted     = dynamicColor(light: 0x334155, dark: 0xCBD5E1)
    static let border       = dynamicColor(light: 0xCBD5E1, dark: 0x334155)
    static let borderStrong = dynamicColor(light: 0x94A3B8, dark: 0x475569)

    // gRive Ecosystem Spot Colors (Petrol Teal primary + Celadon Emerald APFS verified)
    static let brandTeal     = dynamicColor(light: 0x134E5E, dark: 0x5EEAD4)
    static let brandTealSoft = dynamicColor(light: 0xE6F2F5, dark: 0x112A33)
    static let onBrandTeal   = dynamicColor(light: 0xFFFFFF, dark: 0x0B0F17)

    static let emerald       = dynamicColor(light: 0x115E59, dark: 0x34D399)
    static let emeraldSoft   = dynamicColor(light: 0xE6F4EF, dark: 0x122B24)

    static let warning       = dynamicColor(light: 0x92400E, dark: 0xFBBF24)
    static let warningSoft   = dynamicColor(light: 0xFEF3C7, dark: 0x2E2310)

    static let danger        = dynamicColor(light: 0x991B1B, dark: 0xFCA5A5)
    static let dangerSoft    = dynamicColor(light: 0xFEECEC, dark: 0x31171A)

    static let codeBg        = dynamicColor(light: 0x0F1924, dark: 0x070C12)
    static let codeText      = Color(red: 0.945, green: 0.961, blue: 0.976)
}

// Reusable xsDesignSystems Surface Card Modifier (4pt radius, hairline border, crisp hierarchy)
struct XSCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                    .fill(GriveBrandTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                    .stroke(GriveBrandTheme.border, lineWidth: 1)
            )
    }
}

extension View {
    func xsCard() -> some View {
        modifier(XSCardModifier())
    }
}

struct XSBadge: View {
    let text: String
    let fg: Color
    let bg: Color
    var border: Color? = nil

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
            .foregroundColor(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusSmall, style: .continuous)
                    .fill(bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusSmall, style: .continuous)
                    .stroke(border ?? fg.opacity(0.28), lineWidth: 0.75)
            )
    }
}

// MARK: - Visual Header Icon Component

struct AppHeaderIcon: View {
    var body: some View {
        let image: NSImage = {
            if let path = Bundle.main.path(forResource: "AppIcon", ofType: "png"),
               let img = NSImage(contentsOfFile: path) {
                return img
            }
            if let path = Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
               let img = NSImage(contentsOfFile: path) {
                return img
            }
            return NSApp.applicationIconImage ?? NSImage()
        }()
        
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: 54, height: 54)
    }
}

// MARK: - UI Views

struct ContentView: View {
    @StateObject private var state = AppStateManager()
    
    var projectDir: String {
        let bundleParent = Bundle.main.bundleURL.deletingLastPathComponent().path
        if FileManager.default.fileExists(atPath: "\(bundleParent)/install.sh") {
            return bundleParent
        }
        return FileManager.default.currentDirectoryPath
    }
    
    var filteredRecords: [AuditEntry] {
        switch state.auditFilter {
        case "FAILED":
            return state.auditRecords.filter { $0.status == "FAILED" }
        case "SUCCESS":
            return state.auditRecords.filter { $0.status == "SUCCESS" }
        default:
            return state.auditRecords
        }
    }
    
    var body: some View {
        VStack(spacing: 0) {
            // Top Sovereign Brand Hairline Strip (gRive Petrol Teal -> Celadon Emerald)
            Rectangle()
                .fill(GriveBrandTheme.brandTeal)
                .frame(height: 2.5)

            // Header
            HStack(spacing: 14) {
                AppHeaderIcon()
                
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Grive 한글가드")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundColor(GriveBrandTheme.inkTitle)
                        XSBadge(
                            text: "v2.2",
                            fg: GriveBrandTheme.brandTeal,
                            bg: GriveBrandTheme.brandTealSoft
                        )
                        XSBadge(
                            text: "STRICT NFC",
                            fg: GriveBrandTheme.emerald,
                            bg: GriveBrandTheme.emeraldSoft
                        )
                    }
                    Text("macOS APFS · AI 파이프라인(RAG · 캐시 · 보안) 한글 위생 가드")
                        .font(.system(size: 12.5))
                        .foregroundColor(GriveBrandTheme.inkMuted)
                }
                Spacer()

                Button(action: {
                    state.refreshPermissionsAndBootstrap(autoOpenIfNeeded: false)
                    state.showBootstrapWizard = true
                }) {
                    Label("권한 · 초기 부트스트랩", systemImage: "sparkles.rectangle.stack")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                
                // Restrained Status Indicator (4pt radius, zero Capsule)
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: GriveBrandTheme.radiusSmall, style: .continuous)
                        .fill(state.isDaemonRunning ? GriveBrandTheme.emerald : GriveBrandTheme.danger)
                        .frame(width: 8, height: 8)
                    Text(state.isDaemonRunning ? "실시간 감시 중" : "중지됨")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(state.isDaemonRunning ? GriveBrandTheme.emerald : GriveBrandTheme.danger)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                        .fill(state.isDaemonRunning ? GriveBrandTheme.emeraldSoft : GriveBrandTheme.dangerSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                        .stroke(state.isDaemonRunning ? GriveBrandTheme.emerald.opacity(0.45) : GriveBrandTheme.danger.opacity(0.45), lineWidth: 1)
                )
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(GriveBrandTheme.surface)
            
            Rectangle()
                .fill(GriveBrandTheme.border)
                .frame(height: 1)
            
            // Content Scroll
            ScrollView {
                VStack(spacing: 14) {
                    // 1. System Status Card
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("실시간 보호 상태", systemImage: "shield.lefthalf.filled")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(GriveBrandTheme.inkTitle)
                            Spacer()
                            Text("POSIX readdir()")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(GriveBrandTheme.inkMuted)
                        }
                        
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("서비스 등록 ID")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(GriveBrandTheme.inkMuted)
                                Text("com.grive.hangulguard")
                                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                    .foregroundColor(GriveBrandTheme.inkBody)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Text("프로세스 PID")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(GriveBrandTheme.inkMuted)
                                Text(state.daemonPID)
                                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(state.isDaemonRunning ? GriveBrandTheme.emerald : GriveBrandTheme.inkMuted)
                            }
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                .fill(GriveBrandTheme.subtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                .stroke(GriveBrandTheme.border, lineWidth: 0.75)
                        )
                        
                        Text(state.statusMessage)
                            .font(.system(size: 12.5))
                            .foregroundColor(GriveBrandTheme.inkMuted)
                        
                        HStack(spacing: 10) {
                            Button(action: {
                                state.toggleDaemon()
                            }) {
                                Label(state.isDaemonRunning ? "일시 정지" : "감시 재개",
                                      systemImage: state.isDaemonRunning ? "pause.fill" : "play.fill")
                            }
                            .controlSize(.regular)
                            
                            Button(action: {
                                state.runSelfTest()
                            }) {
                                Label("실시간 자가 진단 테스트", systemImage: "checkmark.shield")
                            }
                            .controlSize(.regular)
                        }
                        
                        if let res = state.testResult {
                            let isSuccess = res.contains("성공")
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundColor(isSuccess ? GriveBrandTheme.emerald : GriveBrandTheme.warning)
                                    .font(.system(size: 13.5))
                                    .padding(.top, 1)
                                Text(res)
                                    .font(.system(size: 12))
                                    .foregroundColor(GriveBrandTheme.inkBody)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                    .fill(isSuccess ? GriveBrandTheme.emeraldSoft : GriveBrandTheme.warningSoft)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                    .stroke((isSuccess ? GriveBrandTheme.emerald : GriveBrandTheme.warning).opacity(0.35), lineWidth: 0.75)
                            )
                        }
                    }
                    .xsCard()
                    
                    // 2. Auto-Clean ZIP Option Card
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: "archivebox.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(GriveBrandTheme.brandTeal)
                                .frame(width: 28, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                        .fill(GriveBrandTheme.brandTealSoft)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("압축 시 무조건 적용 (Auto-Clean ZIP)")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundColor(GriveBrandTheme.inkTitle)
                                    XSBadge(
                                        text: "권장",
                                        fg: GriveBrandTheme.onBrandTeal,
                                        bg: GriveBrandTheme.brandTeal,
                                        border: GriveBrandTheme.brandTeal
                                    )
                                }
                                Text("Finder 기본 압축 및 신규 ZIP 생성 시 내부 NFD 파일명을 NFC로 변환하고 UTF-8 헤더(0x0800)를 각인합니다.")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(GriveBrandTheme.inkMuted)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { state.autoCleanZip },
                                set: { _ in state.toggleAutoCleanZip() }
                            ))
                            .toggleStyle(.switch)
                        }
                        
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusSmall, style: .continuous)
                                .fill(state.autoCleanZip ? GriveBrandTheme.brandTeal : GriveBrandTheme.inkMuted.opacity(0.5))
                                .frame(width: 7, height: 7)
                            Text(state.autoCleanZip ? "활성화: 새로 생성되는 모든 .zip 파일에 구조적 NFC 및 윈도우 호환 규격이 상시 적용됩니다." : "비활성화: 압축 파일 자동 패치를 건너뜁니다.")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(state.autoCleanZip ? GriveBrandTheme.inkBody : GriveBrandTheme.inkMuted)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                .fill(state.autoCleanZip ? GriveBrandTheme.brandTealSoft : GriveBrandTheme.subtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                .stroke(state.autoCleanZip ? GriveBrandTheme.brandTeal.opacity(0.35) : GriveBrandTheme.border, lineWidth: 0.75)
                        )
                    }
                    .xsCard()
                    
                    // 3. AI Readiness & Pipeline Hygiene Card (v2.0)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: "cpu.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(GriveBrandTheme.brandTeal)
                                .frame(width: 28, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                        .fill(GriveBrandTheme.brandTealSoft)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("AI 파이프라인 위생 감사 (RAG · 토큰 · 보안)")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundColor(GriveBrandTheme.inkTitle)
                                    XSBadge(
                                        text: "AI GUARD",
                                        fg: GriveBrandTheme.brandTeal,
                                        bg: GriveBrandTheme.brandTealSoft
                                    )
                                }
                                Text("파일명·문서 본문(MD/JSON/코드)의 NFD 오염과 NFKC 역변환 함정, Git precompose 설정을 정밀 진단합니다.")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(GriveBrandTheme.inkMuted)
                            }
                            Spacer()
                        }
                        
                        // Git precomposeUnicode status bar
                        HStack(spacing: 8) {
                            Image(systemName: state.gitPrecomposeStatus == "true" ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor(state.gitPrecomposeStatus == "true" ? GriveBrandTheme.emerald : GriveBrandTheme.warning)
                                .font(.system(size: 12))
                            Text("Git core.precomposeUnicode: \(state.gitPrecomposeStatus)")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(GriveBrandTheme.inkBody)
                            Spacer()
                            if state.gitPrecomposeStatus != "true" {
                                Button("Git NFC 자동 설정") {
                                    state.enableGitPrecomposeUnicode()
                                }
                                .controlSize(.mini)
                                .buttonStyle(.borderedProminent)
                                .tint(GriveBrandTheme.brandTeal)
                            }
                        }
                        .padding(9)
                        .background(
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                .fill(state.gitPrecomposeStatus == "true" ? GriveBrandTheme.emeraldSoft : GriveBrandTheme.warningSoft)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                .stroke((state.gitPrecomposeStatus == "true" ? GriveBrandTheme.emerald : GriveBrandTheme.warning).opacity(0.35), lineWidth: 0.75)
                        )
                        
                        HStack(spacing: 10) {
                            Button(action: {
                                state.runAIAudit(targetPath: nil)
                            }) {
                                Label("전체 기본 영역 AI 감사", systemImage: "waveform.path.ecg")
                            }
                            .controlSize(.regular)
                            .disabled(state.isAuditingAI || state.isScanning)
                            
                            Button(action: {
                                state.selectFolderAndAIAudit()
                            }) {
                                Label("AI 프로젝트 / RAG 폴더 감사...", systemImage: "folder.badge.questionmark")
                            }
                            .controlSize(.regular)
                            .disabled(state.isAuditingAI || state.isScanning)
                            
                            if state.isAuditingAI {
                                ProgressView()
                                    .scaleEffect(0.65)
                            }
                        }
                        
                        if let s = state.aiAuditSummary {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: s.isClean ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                                        .foregroundColor(s.isClean ? GriveBrandTheme.emerald : GriveBrandTheme.danger)
                                    Text(s.isClean ? "AI 투입 안전: NFD 오염 0건 (\(s.totalEntries)항목 · 본문 \(s.textFilesScanned)건 검사)" : "위험 감지: 파일명 NFD \(s.nfdFilenames)건 · 본문 NFD \(s.nfdContentFiles)건")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(GriveBrandTheme.inkTitle)
                                    Spacer()
                                    if s.skippedDataless > 0 {
                                        Label("Dataless \(s.skippedDataless)건 건너뜀", systemImage: "icloud")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(GriveBrandTheme.inkMuted)
                                    }
                                }
                                
                                HStack(spacing: 8) {
                                    XSBadge(
                                        text: "정규식 우회: \(s.regexBypassFilenames)건",
                                        fg: s.regexBypassFilenames > 0 ? GriveBrandTheme.danger : GriveBrandTheme.inkMuted,
                                        bg: s.regexBypassFilenames > 0 ? GriveBrandTheme.dangerSoft : GriveBrandTheme.subtle
                                    )
                                    XSBadge(
                                        text: "본문 자모: \(s.nfdContentJamoScalars)자",
                                        fg: s.nfdContentJamoScalars > 0 ? GriveBrandTheme.danger : GriveBrandTheme.inkMuted,
                                        bg: s.nfdContentJamoScalars > 0 ? GriveBrandTheme.dangerSoft : GriveBrandTheme.subtle
                                    )
                                    XSBadge(
                                        text: "NFKC 보존: \(s.nfkcSensitiveFiles)건",
                                        fg: GriveBrandTheme.brandTeal,
                                        bg: GriveBrandTheme.brandTealSoft
                                    )
                                    if s.nfkcDamagedFiles > 0 {
                                        XSBadge(
                                            text: "NFKC 역오염: \(s.nfkcDamagedFiles)건",
                                            fg: GriveBrandTheme.danger,
                                            bg: GriveBrandTheme.dangerSoft
                                        )
                                    }
                                }
                                
                                if s.nfdContentFiles > 0, let tp = s.targetPath {
                                    Button(action: {
                                        state.runPurifyTextContent(targetPath: tp)
                                    }) {
                                        Label("본문 NFD 안전 정화 실행 (Strict NFC · NFKC 미사용)", systemImage: "wand.and.stars")
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.borderedProminent)
                                    .tint(GriveBrandTheme.brandTeal)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                    .fill(GriveBrandTheme.subtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                    .stroke(GriveBrandTheme.border, lineWidth: 0.75)
                            )
                        }
                        
                        if let msg = state.aiActionMessage {
                            Text(msg)
                                .font(.system(size: 11.5))
                                .foregroundColor(GriveBrandTheme.inkMuted)
                        }
                    }
                    .xsCard()
                    
                    // 4. Deep Scan Card
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: "rectangle.stack.badge.checkmark")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(GriveBrandTheme.brandTeal)
                                .frame(width: 28, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                        .fill(GriveBrandTheme.brandTealSoft)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                Text("기존 생성 파일 전수 수복 (Deep Scan)")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(GriveBrandTheme.inkTitle)
                                Text("실시간 감시 전 이미 분리된 파일이나 외장 드라이브의 한글을 바텀업 일괄 결합하고 장부에 기록합니다.")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(GriveBrandTheme.inkMuted)
                            }
                        }
                        
                        HStack(spacing: 10) {
                            Button(action: {
                                state.runDeepScan(targetPath: nil)
                            }) {
                                Label("전체 기본 영역 전수 수복", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .controlSize(.regular)
                            .disabled(state.isScanning || state.isWorking)
                            
                            Button(action: {
                                state.selectFolderAndScan()
                            }) {
                                Label("특정 폴더 / 외장하드 선택...", systemImage: "folder.badge.gearshape")
                            }
                            .controlSize(.regular)
                            .disabled(state.isScanning || state.isWorking)
                        }
                        
                        if state.isScanning {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(state.scanPhaseText)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(GriveBrandTheme.inkTitle)
                                    Spacer()
                                    if state.scanTotal > 0 {
                                        Text("\(state.scanCurrent) / \(state.scanTotal)개 (\(Int((Double(state.scanCurrent) / Double(max(state.scanTotal, 1))) * 100))%)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(GriveBrandTheme.inkMuted)
                                    }
                                }
                                
                                if state.scanTotal > 0 {
                                    ProgressView(value: Double(state.scanCurrent), total: Double(max(state.scanTotal, 1)))
                                        .progressViewStyle(.linear)
                                        .tint(GriveBrandTheme.brandTeal)
                                } else {
                                    ProgressView()
                                        .progressViewStyle(.linear)
                                        .tint(GriveBrandTheme.brandTeal)
                                }
                                
                                HStack(spacing: 8) {
                                    XSBadge(
                                        text: "수복 \(state.scanFixedCount)건",
                                        fg: GriveBrandTheme.emerald,
                                        bg: GriveBrandTheme.emeraldSoft
                                    )
                                    XSBadge(
                                        text: "실패 \(state.scanFailCount)건",
                                        fg: state.scanFailCount > 0 ? GriveBrandTheme.danger : GriveBrandTheme.inkMuted,
                                        bg: state.scanFailCount > 0 ? GriveBrandTheme.dangerSoft : GriveBrandTheme.subtle
                                    )
                                    Spacer()
                                    Button(action: {
                                        state.cancelScan()
                                    }) {
                                        Label("스캔 중단", systemImage: "stop.circle")
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.bordered)
                                }
                                
                                if !state.scanCurrentPath.isEmpty {
                                    HStack(spacing: 6) {
                                        Image(systemName: "folder")
                                            .font(.caption)
                                            .foregroundColor(GriveBrandTheme.inkMuted)
                                        Text(state.scanCurrentPath)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(GriveBrandTheme.inkMuted)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                
                                if !state.liveConvertedItems.isEmpty {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("실시간 수복 라이브 피드 (최근 항목)")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(GriveBrandTheme.inkMuted)
                                        ForEach(state.liveConvertedItems, id: \.self) { item in
                                            Text(item)
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundColor(GriveBrandTheme.codeText)
                                                .lineLimit(1)
                                        }
                                    }
                                    .padding(9)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                            .fill(GriveBrandTheme.codeBg)
                                    )
                                }
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                    .fill(GriveBrandTheme.subtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                    .stroke(GriveBrandTheme.border, lineWidth: 0.75)
                            )
                        }
                        
                        if let res = state.scanResult {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(GriveBrandTheme.emerald)
                                    .font(.system(size: 13.5))
                                    .padding(.top, 1)
                                Text(res)
                                    .font(.system(size: 12))
                                    .foregroundColor(GriveBrandTheme.inkBody)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                    .fill(GriveBrandTheme.emeraldSoft)
                            )
                        }
                    }
                    .xsCard()
                    
                    // 5. Audit Ledger & Failure Tracker Card (Local DB)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center) {
                            Label("수복 이력 및 실패 감사 장부 (Local DB)", systemImage: "tray.full.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(GriveBrandTheme.inkTitle)
                            Spacer()
                            Button(action: {
                                state.refreshAuditDB()
                            }) {
                                Label("장부 새로고침", systemImage: "arrow.clockwise")
                            }
                            .controlSize(.small)
                        }
                        
                        Text("어느 파일이 수복되었고, 어디서 권한 부족이나 잠금으로 실패했는지 확인하고 Finder에서 바로 엽니다.")
                            .font(.system(size: 11.5))
                            .foregroundColor(GriveBrandTheme.inkMuted)
                        
                        // Summary Metrics & Filter Bar
                        HStack(spacing: 8) {
                            XSBadge(
                                text: "수복 성공 \(state.totalSuccessCount)건",
                                fg: GriveBrandTheme.emerald,
                                bg: GriveBrandTheme.emeraldSoft
                            )
                            XSBadge(
                                text: "실패/미수복 \(state.totalFailedCount)건",
                                fg: state.totalFailedCount > 0 ? GriveBrandTheme.danger : GriveBrandTheme.inkMuted,
                                bg: state.totalFailedCount > 0 ? GriveBrandTheme.dangerSoft : GriveBrandTheme.subtle
                            )
                            
                            Spacer()
                            
                            Picker("", selection: $state.auditFilter) {
                                Text("전체").tag("ALL")
                                Text("실패만 (\(state.totalFailedCount))").tag("FAILED")
                                Text("성공만 (\(state.totalSuccessCount))").tag("SUCCESS")
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 224)
                        }
                        
                        // Audit Records Scroll List
                        ScrollView {
                            VStack(spacing: 6) {
                                if filteredRecords.isEmpty {
                                    VStack(spacing: 6) {
                                        Image(systemName: state.auditFilter == "FAILED" ? "checkmark.shield" : "tray")
                                            .font(.title3)
                                            .foregroundColor(GriveBrandTheme.inkMuted)
                                        Text(state.auditFilter == "FAILED" ? "권한 부족 또는 실패로 미수복된 파일이 없습니다. (전체 무결성 확보)" : "아직 기록된 수복 내역이 없습니다.")
                                            .font(.system(size: 12))
                                            .foregroundColor(GriveBrandTheme.inkMuted)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 24)
                                } else {
                                    ForEach(filteredRecords) { entry in
                                        AuditRowView(entry: entry)
                                    }
                                }
                            }
                            .padding(8)
                        }
                        .frame(height: 190)
                        .background(
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                .fill(GriveBrandTheme.subtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                .stroke(GriveBrandTheme.border, lineWidth: 0.75)
                        )
                    }
                    .xsCard()
                    
                    // 6. Permissions Card
                    VStack(alignment: .leading, spacing: 12) {
                        Label("시스템 필수 권한 및 설정 점검", systemImage: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(GriveBrandTheme.inkTitle)
                        
                        VStack(spacing: 10) {
                            PermissionRow(
                                icon: "clock.arrow.circlepath",
                                title: "1. 백그라운드 로그인 항목",
                                description: "맥 로그인 시 감시 데몬이 자동으로 시작되도록 허용합니다.",
                                buttonTitle: "로그인 항목 열기",
                                action: { PermissionHelper.openLoginItems() }
                            )
                            Rectangle().fill(GriveBrandTheme.border.opacity(0.6)).frame(height: 1)
                            PermissionRow(
                                icon: "internaldrive",
                                title: "2. 전체 디스크 접근 권한 (Full Disk Access)",
                                description: "바탕화면, 다운로드 및 외장 드라이브의 한글 파일명을 실시간 수복합니다.",
                                buttonTitle: "디스크 권한 열기",
                                action: { PermissionHelper.openFullDiskAccess() }
                            )
                            Rectangle().fill(GriveBrandTheme.border.opacity(0.6)).frame(height: 1)
                            PermissionRow(
                                icon: "contextualmenu.and.cursor",
                                title: "3. Finder 빠른 동작 (우클릭 메뉴)",
                                description: "Finder 우클릭 메뉴의 '한글 자모 결합' 및 '윈도우 호환 압축'을 활성화합니다.",
                                buttonTitle: "확장 프로그램 열기",
                                action: { PermissionHelper.openQuickActionsExtensions() }
                            )
                        }
                    }
                    .xsCard()
                    
                    // 7. Live Log Viewer (Obsidian Code Surface)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("실시간 처리 로그 (최근 내역)", systemImage: "terminal")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(GriveBrandTheme.inkTitle)
                            Spacer()
                            Button("새로고침") {
                                state.refreshState()
                            }
                            .controlSize(.small)
                        }
                        
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                if state.logLines.isEmpty {
                                    Text("아직 처리된 로그가 없습니다.")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(GriveBrandTheme.codeText.opacity(0.7))
                                } else {
                                    ForEach(state.logLines, id: \.self) { line in
                                        Text(line)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(GriveBrandTheme.codeText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            .padding(10)
                        }
                        .frame(height: 112)
                        .background(
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                .fill(GriveBrandTheme.codeBg)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                                .stroke(GriveBrandTheme.borderStrong.opacity(0.4), lineWidth: 0.75)
                        )
                    }
                    .xsCard()
                    
                    // 8. Main Action Buttons
                    HStack(spacing: 12) {
                        Button(action: {
                            state.runInstall(projectDir: projectDir)
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.down.circle.fill")
                                Text("원클릭 시스템 전체 설치 및 가동")
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(GriveBrandTheme.brandTeal)
                        .controlSize(.large)
                        .disabled(state.isWorking)
                        
                        Button(action: {
                            state.runUninstall(projectDir: projectDir)
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: "trash")
                                Text("완전 제거")
                            }
                            .padding(.vertical, 7)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(state.isWorking)
                    }
                }
                .padding(18)
            }
            .background(GriveBrandTheme.canvas)
        }
        .background(GriveBrandTheme.canvas)
        .frame(minWidth: 700, idealWidth: 740, minHeight: 740, idealHeight: 780)
        .sheet(isPresented: $state.showBootstrapWizard) {
            OnboardingBootstrapWizardView(state: state)
        }
    }
}

// MARK: - First-Run Permission Grant & Full-Domain Bootstrap Wizard (v2.2)

struct OnboardingBootstrapWizardView: View {
    @ObservedObject var state: AppStateManager

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(GriveBrandTheme.brandTeal)
                .frame(height: 3)

            HStack(spacing: 12) {
                AppHeaderIcon()
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("설치 직후 권한 승인 및 전체 영역 NFC 부트스트래핑")
                            .font(.system(size: 16.5, weight: .bold))
                            .foregroundColor(GriveBrandTheme.inkTitle)
                        XSBadge(
                            text: "AUTO SETUP",
                            fg: GriveBrandTheme.onBrandTeal,
                            bg: GriveBrandTheme.brandTeal,
                            border: GriveBrandTheme.brandTeal
                        )
                    }
                    Text("1) 시스템 권한 승인 ➔ 2) 전체 영역($HOME + CloudStorage) 기존 파일 전수 NFC 정규화 ➔ 3) 향후 상시 실시간 NFC 보호")
                        .font(.system(size: 11.5))
                        .foregroundColor(GriveBrandTheme.inkMuted)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(GriveBrandTheme.surface)

            Rectangle().fill(GriveBrandTheme.border).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Stage 1: TCC Permission Grant
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("1단계. macOS 시스템 권한 승인 (2초 주기 실시간 자동 감지)", systemImage: "lock.shield")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(GriveBrandTheme.inkTitle)
                            Spacer()
                            Button("권한 상태 다시 확인") {
                                state.refreshPermissionsAndBootstrap(autoOpenIfNeeded: false)
                            }
                            .controlSize(.mini)
                        }

                        // FDA Row
                        HStack(spacing: 10) {
                            Image(systemName: (state.fdaGranted && state.daemonFdaGranted) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor((state.fdaGranted && state.daemonFdaGranted) ? GriveBrandTheme.emerald : GriveBrandTheme.warning)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("전체 디스크 접근 권한 (Full Disk Access)")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(GriveBrandTheme.inkTitle)
                                    XSBadge(
                                        text: (state.fdaGranted && state.daemonFdaGranted) ? "승인됨" : "권장 승인",
                                        fg: (state.fdaGranted && state.daemonFdaGranted) ? GriveBrandTheme.emerald : GriveBrandTheme.warning,
                                        bg: (state.fdaGranted && state.daemonFdaGranted) ? GriveBrandTheme.emeraldSoft : GriveBrandTheme.warningSoft
                                    )
                                }
                                Text("Grive한글가드 앱과 상주 데몬(nfc_watcher)이 사용자 전체 영역 및 외장 드라이브를 팝업 없이 실시간 보호합니다.")
                                    .font(.system(size: 11))
                                    .foregroundColor(GriveBrandTheme.inkMuted)
                            }
                            Spacer()
                            Button("데몬 파일 표시") {
                                state.revealDaemonBinaryInFinder()
                            }
                            .controlSize(.small)
                            Button("디스크 권한 열기") {
                                PermissionHelper.openFullDiskAccess()
                            }
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium).fill(GriveBrandTheme.subtle))

                        // Protected Folders Row
                        HStack(spacing: 10) {
                            Image(systemName: state.allFoldersAccessible ? "checkmark.circle.fill" : "folder.badge.questionmark")
                                .foregroundColor(state.allFoldersAccessible ? GriveBrandTheme.emerald : GriveBrandTheme.warning)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("사용자 보호 폴더 접근 (바탕화면 · 문서 · 다운로드 · CloudStorage)")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(GriveBrandTheme.inkTitle)
                                    XSBadge(
                                        text: state.allFoldersAccessible ? "접근 확인됨" : "승인 필요",
                                        fg: state.allFoldersAccessible ? GriveBrandTheme.emerald : GriveBrandTheme.warning,
                                        bg: state.allFoldersAccessible ? GriveBrandTheme.emeraldSoft : GriveBrandTheme.warningSoft
                                    )
                                }
                                Text("macOS 폴더 권한 팝업을 즉시 호출하여 주요 작업 영역의 읽기·정규화 권한을 확보합니다.")
                                    .font(.system(size: 11))
                                    .foregroundColor(GriveBrandTheme.inkMuted)
                            }
                            Spacer()
                            Button("폴더 권한 승인 요청") {
                                state.requestProtectedFoldersConsent()
                            }
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium).fill(GriveBrandTheme.subtle))
                    }
                    .xsCard()

                    // Stage 2: One-Click Bootstrap + Full-Domain Initial NFC Scan
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("2단계. 부트스트래핑 & 전체 영역 초기 전수 NFC 정규화 + 상시 데몬 가동", systemImage: "bolt.shield")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(GriveBrandTheme.inkTitle)
                            Spacer()
                            XSBadge(
                                text: state.isBootstrapped ? "부트스트랩 완료" : "실행 대기",
                                fg: state.isBootstrapped ? GriveBrandTheme.emerald : GriveBrandTheme.brandTeal,
                                bg: state.isBootstrapped ? GriveBrandTheme.emeraldSoft : GriveBrandTheme.brandTealSoft
                            )
                        }

                        Text("실행 즉시 ① CLI 7종·Finder 빠른 동작 등록 ➔ ② 기본 감시 영역 [$HOME, ~/Library/CloudStorage]·Git NFC·Zsh 설정 ➔ ③ LaunchAgent 실시간 데몬 상주 등록 ➔ ④ 기존 전체 영역 NFD 파일 전수 NFC 수복 ➔ ⑤ 향후 실시간 수복 자가 진단(POSIX readdir)을 연속 수행합니다.")
                            .font(.system(size: 11.5))
                            .foregroundColor(GriveBrandTheme.inkMuted)

                        HStack(spacing: 10) {
                            Button(action: {
                                state.runOneClickBootstrap()
                            }) {
                                Label(
                                    state.isBootstrapping ? "부트스트랩 및 전체 영역 NFC 정규화 진행 중..." : "원클릭 부트스트랩 & 전체 영역 NFC 정규화 시작",
                                    systemImage: "play.circle.fill"
                                )
                                .font(.system(size: 12.5, weight: .bold))
                            }
                            .controlSize(.large)
                            .buttonStyle(.borderedProminent)
                            .tint(GriveBrandTheme.brandTeal)
                            .disabled(state.isBootstrapping)

                            if state.isBootstrapping {
                                Button("중단") {
                                    state.cancelScan()
                                    state.isBootstrapping = false
                                }
                                .controlSize(.regular)
                            }
                        }

                        if state.isBootstrapping || state.bootstrapStepNumber > 0 {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(state.scanPhaseText)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(GriveBrandTheme.inkTitle)

                                if state.scanTotal > 0 {
                                    ProgressView(value: Double(state.scanCurrent), total: Double(max(state.scanTotal, 1)))
                                        .progressViewStyle(.linear)
                                        .tint(GriveBrandTheme.brandTeal)
                                } else if state.isBootstrapping {
                                    ProgressView()
                                        .progressViewStyle(.linear)
                                        .tint(GriveBrandTheme.brandTeal)
                                }

                                HStack(spacing: 8) {
                                    XSBadge(text: "초기 수복 \(state.scanFixedCount)건", fg: GriveBrandTheme.emerald, bg: GriveBrandTheme.emeraldSoft)
                                    XSBadge(text: "실패 \(state.scanFailCount)건", fg: state.scanFailCount > 0 ? GriveBrandTheme.danger : GriveBrandTheme.inkMuted, bg: state.scanFailCount > 0 ? GriveBrandTheme.dangerSoft : GriveBrandTheme.subtle)
                                    XSBadge(text: "Git NFC: \(state.gitPrecomposeStatus)", fg: GriveBrandTheme.brandTeal, bg: GriveBrandTheme.brandTealSoft)
                                    XSBadge(text: "상주 데몬: \(state.isDaemonRunning ? "가동 중 (PID \(state.daemonPID))" : "대기")", fg: state.isDaemonRunning ? GriveBrandTheme.emerald : GriveBrandTheme.inkMuted, bg: state.isDaemonRunning ? GriveBrandTheme.emeraldSoft : GriveBrandTheme.subtle)
                                }

                                if !state.liveConvertedItems.isEmpty {
                                    VStack(alignment: .leading, spacing: 3) {
                                        ForEach(state.liveConvertedItems.prefix(4), id: \.self) { item in
                                            Text(item)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundColor(GriveBrandTheme.codeText)
                                                .lineLimit(1)
                                        }
                                    }
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium).fill(GriveBrandTheme.codeBg))
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium).fill(GriveBrandTheme.subtle))
                        }

                        if let doneMsg = state.bootstrapFinishedMessage {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundColor(GriveBrandTheme.emerald)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(doneMsg)
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(GriveBrandTheme.inkTitle)
                                    if let tr = state.testResult {
                                        Text(tr)
                                            .font(.system(size: 11.5))
                                            .foregroundColor(GriveBrandTheme.inkBody)
                                    }
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium).fill(GriveBrandTheme.emeraldSoft))
                        }
                    }
                    .xsCard()
                }
                .padding(16)
            }
            .background(GriveBrandTheme.canvas)

            Rectangle().fill(GriveBrandTheme.border).frame(height: 1)

            HStack {
                Text("보호 예외 경계: ~/Library 시스템 컨테이너 · $HOME/.* 숨김 캐시 · CloudStorage 마운트 루트 자동 보존")
                    .font(.system(size: 11))
                    .foregroundColor(GriveBrandTheme.inkMuted)
                Spacer()
                Button(state.isBootstrapped ? "완료 및 대시보드로 이동" : "나중에 하기") {
                    state.showBootstrapWizard = false
                }
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
                .disabled(state.isBootstrapping)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(GriveBrandTheme.surface)
        }
        .frame(width: 660, height: 590)
    }
}

// MARK: - Audit Row View

struct AuditRowView: View {
    let entry: AuditEntry
    
    var isSuccess: Bool {
        entry.status == "SUCCESS"
    }
    
    var isZip: Bool {
        entry.sourceType.contains("ZIP") || entry.originalPath.hasSuffix(".zip")
    }
    
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isZip ? "archivebox.circle.fill" : (isSuccess ? "checkmark.circle.fill" : "xmark.octagon.fill"))
                .foregroundColor(isZip ? GriveBrandTheme.brandTeal : (isSuccess ? GriveBrandTheme.emerald : GriveBrandTheme.danger))
                .font(.system(size: 14))
                .padding(.top, 2)
            
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 6) {
                    if isZip {
                        Text(entry.originalName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(GriveBrandTheme.inkTitle)
                        Text("-> \(entry.targetName)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(GriveBrandTheme.brandTeal)
                    } else if isSuccess {
                        Text(entry.originalName)
                            .font(.system(size: 12.5))
                            .foregroundColor(GriveBrandTheme.inkMuted)
                        Image(systemName: "arrow.right")
                            .font(.caption2)
                            .foregroundColor(GriveBrandTheme.inkMuted)
                        Text(entry.targetName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(GriveBrandTheme.inkTitle)
                    } else {
                        Text(entry.originalName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(GriveBrandTheme.danger)
                    }
                    
                    Spacer()
                    
                    Text("[\(entry.sourceType)] \(formatTimestamp(entry.timestamp))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(GriveBrandTheme.inkMuted)
                }
                
                if let err = entry.errorReason, !err.isEmpty {
                    Text("사유: \(err)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(GriveBrandTheme.danger)
                }
                
                Text(entry.originalPath)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(GriveBrandTheme.inkMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            
            Button("Finder에서 보기") {
                let targetToOpen = isSuccess ? entry.targetPath : entry.originalPath
                NSWorkspace.shared.selectFile(targetToOpen, inFileViewerRootedAtPath: "")
            }
            .controlSize(.mini)
            .padding(.top, 2)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                .fill(isSuccess ? GriveBrandTheme.surface : GriveBrandTheme.dangerSoft)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                .stroke(isSuccess ? GriveBrandTheme.border.opacity(0.7) : GriveBrandTheme.danger.opacity(0.35), lineWidth: 0.75)
        )
    }
    
    private func formatTimestamp(_ iso: String) -> String {
        if iso.count >= 19 {
            let sub = String(iso.prefix(19)).replacingOccurrences(of: "T", with: " ")
            return sub
        }
        return iso
    }
}

struct PermissionRow: View {
    let icon: String
    let title: String
    let description: String
    let buttonTitle: String
    let action: () -> Void
    
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(GriveBrandTheme.brandTeal)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: GriveBrandTheme.radiusMedium, style: .continuous)
                        .fill(GriveBrandTheme.brandTealSoft)
                )
            
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(GriveBrandTheme.inkTitle)
                Text(description)
                    .font(.system(size: 11.5))
                    .foregroundColor(GriveBrandTheme.inkMuted)
            }
            Spacer()
            Button(buttonTitle, action: action)
                .controlSize(.small)
        }
    }
}

// MARK: - App Delegate & Main

class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        let contentView = ContentView()
        
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.center()
        window.title = "Grive 한글가드 (GriveHangulGuard)"
        window.contentView = NSHostingView(rootView: contentView)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
