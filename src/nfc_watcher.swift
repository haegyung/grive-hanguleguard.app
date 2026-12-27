import Foundation
import CoreServices
import Darwin
import SQLite3
import CryptoKit

// ==============================================================================
// GriveHangulGuard v2.2.0 — macOS Native AI-Era Unicode Hygiene & Ingress Engine
// - Zero-dependency pure Swift 6.4 binary (POSIX opendir/readdir/lstat/rename)
// - Immune to APFS exists() optical illusion (verifies raw catalog UTF-8 bytes)
// - CloudStorage SF_DATALESS (0x40000000) pre-filter + Symlink & Collision guards
// - True Structural ZIP Rewriter (EOCD -> CD -> LFH): NFD->NFC inside ZIP + 0x0800 + junk strip
// - Strict NFC-only invariant (NEVER NFKC — preserves 'ㅋㅋㅋ' U+314B & 'E=mc²' U+00B2)
// - AI Engineering Subcommands: ai-audit, normalize-text, manifest, self-test, check-permissions, bootstrap
// - Multi-call CLI: daemon, bootstrap, check-permissions, scan, fix, zip, patch-zip, ai-audit, normalize-text, manifest, self-test, history, failures, config
// ==============================================================================

let ENGINE_VERSION = "2.2.0"
let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

let fm = FileManager.default
let isCustomHomeOverride: Bool = {
    if let custom = ProcessInfo.processInfo.environment["GRIVE_HANGUL_GUARD_HOME_DIR"], !custom.isEmpty {
        return true
    }
    return false
}()
let homeURL: URL = {
    if let custom = ProcessInfo.processInfo.environment["GRIVE_HANGUL_GUARD_HOME_DIR"], !custom.isEmpty {
        return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
    }
    return fm.homeDirectoryForCurrentUser
}()

func stripTrailingSlash(_ p: String) -> String {
    return (p.count > 1 && p.hasSuffix("/")) ? String(p.dropLast()) : p
}

let cleanHomePath = stripTrailingSlash(homeURL.path)
let homeLibraryPath = "\(cleanHomePath)/Library"
let homeCloudStoragePath = "\(homeLibraryPath)/CloudStorage"
let homeMobileDocsPath = "\(homeLibraryPath)/Mobile Documents"
let homeICloudDocsPath = "\(homeMobileDocsPath)/com~apple~CloudDocs"
let homeTopProtectedDirs = Set(["Applications", "VM"])
let systemRootPrefixes = [
    "/System", "/Library", "/Applications", "/bin", "/sbin", "/usr",
    "/dev", "/cores", "/private/var/db", "/private/var/vm"
]

let stateDirURL: URL = {
    if let custom = ProcessInfo.processInfo.environment["GRIVE_HANGUL_GUARD_STATE_DIR"], !custom.isEmpty {
        return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
    }
    return homeURL.appendingPathComponent(".local/state/finder-tools")
}()

let configDirURL: URL = {
    if let custom = ProcessInfo.processInfo.environment["GRIVE_HANGUL_GUARD_CONFIG_DIR"], !custom.isEmpty {
        return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
    }
    return homeURL.appendingPathComponent(".config/finder-tools")
}()

let logDir = stateDirURL
let logFileURL = logDir.appendingPathComponent("nfc_watcher.log")
let dbFileURL = logDir.appendingPathComponent("hangul_guard.db")
let daemonHealthFileURL = logDir.appendingPathComponent("daemon_health.json")
let configDir = configDirURL
let configFileURL = configDir.appendingPathComponent("watcher_config.json")
let bootstrapStateFileURL = configDir.appendingPathComponent("bootstrap_state.json")
let launchAgentLabel = "com.grive.hangulguard"

let suppressNotifications: Bool = {
    let v = ProcessInfo.processInfo.environment["GRIVE_HANGUL_GUARD_NO_NOTIFY"]?.lowercased() ?? ""
    return v == "1" || v == "true" || v == "yes"
}()

let excludePrefixes = [".__nfc_tmp_", "._", ".DS_Store"]
let excludeExtensions = Set(["crdownload", "download", "part", "tmp", "swp", "aria2"])
let excludeDirNames = Set([".git", "node_modules", ".venv", "venv", "__pycache__", ".Trash", ".Spotlight-V100", ".fseventsd"])
let packageExtensions = Set(["app", "framework", "bundle", "xcodeproj", "xcworkspace", "photoslibrary", "workflow", "pkg", "kext", "plugin", "rtfd", "pages", "numbers", "key"])
let textAuditExtensions = Set([
    "md", "markdown", "txt", "json", "jsonl", "yaml", "yml", "csv", "tsv",
    "py", "ts", "tsx", "js", "jsx", "swift", "rs", "go", "java", "kt",
    "html", "htm", "css", "xml", "sql", "toml", "ini", "cfg", "sh", "zsh", "prompt", "rst"
])
let maxTextAuditBytes: Int64 = 10 * 1024 * 1024 // 10 MB per text file

// MARK: - Logging & Notifications

func isoNow() -> String {
    return ISO8601DateFormatter().string(from: Date())
}

func log(_ message: String) {
    let line = "\(isoNow()) [GRIVE-HANGUL-GUARD] \(message)\n"
    fputs(line, stderr)

    if let data = line.data(using: .utf8) {
        if fm.fileExists(atPath: logFileURL.path) {
            if let handle = try? FileHandle(forWritingTo: logFileURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            }
        } else {
            try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
            try? data.write(to: logFileURL)
        }
    }
}

func showNotification(title: String, subtitle: String, message: String = "") {
    if suppressNotifications { return }
    let esc: (String) -> String = { s in
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }
    let script = "display notification \"\(esc(message))\" with title \"\(esc(title))\" subtitle \"\(esc(subtitle))\""
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    task.arguments = ["-e", script]
    try? task.run()
}

func sha256Hex(_ string: String) -> String {
    let digest = SHA256.hash(data: Data(string.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
}

func bytesToHex(_ bytes: [UInt8]) -> String {
    return bytes.map { String(format: "%02x", $0) }.joined()
}

// MARK: - Strict NFC Unicode Helpers (UAX #15 — NEVER NFKC)

func toStrictNFC(_ string: String) -> String {
    return (string as NSString).precomposedStringWithCanonicalMapping
}

func isDecomposed(_ string: String) -> Bool {
    let nfc = toStrictNFC(string)
    return !string.utf8.elementsEqual(nfc.utf8)
}

func containsHangulConjoiningJamo(_ string: String) -> Int {
    // Counts Hangul Conjoining Jamo code points (U+1100..U+11FF, U+A960..U+A97F, U+D7B0..U+D7FF)
    var count = 0
    for scalar in string.unicodeScalars {
        let v = scalar.value
        if (0x1100...0x11FF).contains(v) || (0xA960...0xA97F).contains(v) || (0xD7B0...0xD7FF).contains(v) {
            count += 1
        }
    }
    return count
}

func countHangulSyllables(_ string: String) -> Int {
    // Equivalent to regex /[가-힣]/
    var count = 0
    for scalar in string.unicodeScalars {
        if (0xAC00...0xD7A3).contains(scalar.value) {
            count += 1
        }
    }
    return count
}

func hasRegexHangulBypassRisk(_ string: String) -> Bool {
    // True when NFD string misses [가-힣] matches that NFC would detect
    if !isDecomposed(string) { return false }
    return countHangulSyllables(toStrictNFC(string)) > countHangulSyllables(string)
}

func hasNFKCSensitiveChars(_ string: String) -> Bool {
    // Detects Compatibility Jamo (U+3131..U+3163, e.g., 'ㅋㅋㅋ'), superscripts (²³¹), circled digits (①..⑳)
    for scalar in string.unicodeScalars {
        let v = scalar.value
        if (0x3131...0x3163).contains(v) || v == 0x00B2 || v == 0x00B3 || v == 0x00B9 || (0x2460...0x2473).contains(v) {
            return true
        }
    }
    return false
}

func countLoneNFKCDamagedChoseong(_ string: String) -> Int {
    // Detects lone Hangul Conjoining Choseong (U+1100..U+1112) NOT followed by Jungseong (U+1161..U+1175)
    // This is the signature corruption produced when NFKC is mistakenly applied to 'ㅋㅋㅋ' (U+314B -> U+110F)
    let scalars = Array(string.unicodeScalars)
    var count = 0
    for i in 0..<scalars.count {
        let v = scalars[i].value
        if (0x1100...0x1112).contains(v) {
            let nextIsJungseong = (i + 1 < scalars.count) && (0x1161...0x1175).contains(scalars[i + 1].value)
            if !nextIsJungseong {
                count += 1
            }
        }
    }
    return count
}

// MARK: - Pure POSIX Filesystem Primitives (Zero Cocoa NFD Illusion + SF_DATALESS Guard)

struct PosixDirEntry {
    let name: String
    let fullPath: String
    let utf8Bytes: [UInt8]
    let isDirectory: Bool
    let isSymlink: Bool
    let isRegularFile: Bool
    let isDataless: Bool
    let inode: UInt64
    let size: Int64
}

func posixLstat(_ path: String) -> stat? {
    var st = stat()
    let rc = path.withCString { cPath in
        lstat(cPath, &st)
    }
    return rc == 0 ? st : nil
}

func isDatalessPath(_ path: String) -> Bool {
    guard let st = posixLstat(path) else { return false }
    return (st.st_flags & UInt32(SF_DATALESS)) != 0
}

func isSymlinkPath(_ path: String) -> Bool {
    guard let st = posixLstat(path) else { return false }
    return (st.st_mode & S_IFMT) == S_IFLNK
}

func isDirectoryWritable(_ dirPath: String) -> Bool {
    return dirPath.withCString { access($0, W_OK) == 0 }
}

func xmlEscape(_ s: String) -> String {
    return s
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "'", with: "&apos;")
}

func isMountPointRoot(_ path: String) -> Bool {
    let cp = stripTrailingSlash(path)
    if cp == "/" || cp == "/Volumes" || cp == cleanHomePath || cp == homeCloudStoragePath || cp == homeMobileDocsPath {
        return true
    }
    let parent = (cp as NSString).deletingLastPathComponent
    // Protect FileProvider mount roots (~/Library/CloudStorage/*), iCloud container roots (~/Library/Mobile Documents/*), and /Volumes/<Drive> roots
    if parent == homeCloudStoragePath || parent == homeMobileDocsPath || parent == "/Volumes" {
        return true
    }
    return false
}

func isProtectedOSBoundary(_ path: String) -> Bool {
    let cp = stripTrailingSlash(path)
    for sys in systemRootPrefixes {
        if cp == sys || cp.hasPrefix(sys + "/") {
            return true
        }
    }
    // 1. Protect ~/Library/* (Mail, Messages, Safari, Containers, Caches, TCC DBs)
    //    EXCEPT ~/Library/CloudStorage and ~/Library/Mobile Documents (Apple iCloud Drive)
    if cp == homeLibraryPath {
        return true
    }
    if cp.hasPrefix(homeLibraryPath + "/") {
        let inCloudStorage = (cp == homeCloudStoragePath || cp.hasPrefix(homeCloudStoragePath + "/"))
        let inMobileDocs = (cp == homeMobileDocsPath || cp.hasPrefix(homeMobileDocsPath + "/"))
        if !inCloudStorage && !inMobileDocs {
            return true
        }
    }
    // 2. Protect top-level $HOME/.* hidden runtime caches/configs and ~/Applications, ~/VM
    //    (Project-level .claude/worktrees inside workspaces, CloudStorage, or iCloud Drive remain permitted)
    if cp.hasPrefix(cleanHomePath + "/") {
        let rel = String(cp.dropFirst(cleanHomePath.count + 1))
        let firstComp: String
        if let firstSlash = rel.firstIndex(of: "/") {
            firstComp = String(rel[..<firstSlash])
        } else {
            firstComp = rel
        }
        if firstComp.hasPrefix(".") || homeTopProtectedDirs.contains(firstComp) {
            return true
        }
    }
    return false
}

func shouldIgnoreEntryName(_ name: String, isDirectory: Bool) -> Bool {
    for prefix in excludePrefixes {
        if name.hasPrefix(prefix) { return true }
    }
    if isDirectory {
        if excludeDirNames.contains(name) { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty && packageExtensions.contains(ext) { return true }
    } else {
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty && excludeExtensions.contains(ext) { return true }
    }
    return false
}

func shouldIgnore(path: String) -> Bool {
    if isProtectedOSBoundary(path) || isMountPointRoot(path) {
        return true
    }
    let nsPath = path as NSString
    let name = nsPath.lastPathComponent
    for prefix in excludePrefixes {
        if name.hasPrefix(prefix) { return true }
    }
    let ext = nsPath.pathExtension.lowercased()
    if !ext.isEmpty && excludeExtensions.contains(ext) {
        return true
    }
    for component in nsPath.pathComponents {
        if excludeDirNames.contains(component) { return true }
    }
    return false
}

/// Reads raw catalog entries directly from APFS via POSIX opendir()/readdir()/lstat().
/// Never passes through Cocoa URL decomposition!
func readRawDirectoryEntries(dirPath: String) -> [PosixDirEntry] {
    var entries = [PosixDirEntry]()
    guard let dir = dirPath.withCString({ opendir($0) }) else {
        return entries
    }
    defer { closedir(dir) }

    let cleanDir = dirPath.hasSuffix("/") && dirPath != "/" ? String(dirPath.dropLast()) : dirPath

    while let dp = readdir(dir) {
        let nameLen = Int(dp.pointee.d_namlen)
        var rawBytes = [UInt8](repeating: 0, count: nameLen)
        withUnsafePointer(to: dp.pointee.d_name) { namePtr in
            namePtr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { u8Ptr in
                for i in 0..<nameLen {
                    rawBytes[i] = u8Ptr[i]
                }
            }
        }
        guard let name = String(bytes: rawBytes, encoding: .utf8) else { continue }
        if name == "." || name == ".." { continue }

        let fullPath = cleanDir == "/" ? "/\(name)" : "\(cleanDir)/\(name)"
        guard let st = posixLstat(fullPath) else { continue }
        let modeType = st.st_mode & S_IFMT
        let isDir = modeType == S_IFDIR
        let isLnk = modeType == S_IFLNK
        let isReg = modeType == S_IFREG
        let dataless = (st.st_flags & UInt32(SF_DATALESS)) != 0

        entries.append(PosixDirEntry(
            name: name,
            fullPath: fullPath,
            utf8Bytes: rawBytes,
            isDirectory: isDir,
            isSymlink: isLnk,
            isRegularFile: isReg,
            isDataless: dataless,
            inode: st.st_ino,
            size: Int64(st.st_size)
        ))
    }
    return entries
}

/// Resolves the TRUE on-disk catalog filename (exact UTF-8 bytes) for a given path using O(1)-lstat dirent.d_ino matching,
/// with an unambiguous canonical-NFC fallback for SMB/NAS/FUSE mounts whose synthetic readdir d_ino differs from lstat st_ino.
func resolveExactDiskEntry(forPath path: String) -> PosixDirEntry? {
    let cleanPath = path.hasSuffix("/") && path != "/" ? String(path.dropLast()) : path
    guard let st = posixLstat(cleanPath) else { return nil }
    let targetIno = UInt64(st.st_ino)
    let parent = (cleanPath as NSString).deletingLastPathComponent
    if parent.isEmpty { return nil }

    guard let dir = parent.withCString({ opendir($0) }) else { return nil }
    defer { closedir(dir) }
    let cleanDir = parent.hasSuffix("/") && parent != "/" ? String(parent.dropLast()) : parent

    while let dp = readdir(dir) {
        if UInt64(dp.pointee.d_ino) != targetIno { continue }
        let nameLen = Int(dp.pointee.d_namlen)
        var rawBytes = [UInt8](repeating: 0, count: nameLen)
        withUnsafePointer(to: dp.pointee.d_name) { namePtr in
            namePtr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { u8Ptr in
                for i in 0..<nameLen {
                    rawBytes[i] = u8Ptr[i]
                }
            }
        }
        guard let name = String(bytes: rawBytes, encoding: .utf8) else { return nil }
        if name == "." || name == ".." { continue }
        let fullPath = cleanDir == "/" ? "/\(name)" : "\(cleanDir)/\(name)"
        let modeType = st.st_mode & S_IFMT
        return PosixDirEntry(
            name: name,
            fullPath: fullPath,
            utf8Bytes: rawBytes,
            isDirectory: modeType == S_IFDIR,
            isSymlink: modeType == S_IFLNK,
            isRegularFile: modeType == S_IFREG,
            isDataless: (st.st_flags & UInt32(SF_DATALESS)) != 0,
            inode: targetIno,
            size: Int64(st.st_size)
        )
    }

    // Fallback for SMB/NAS/FUSE virtual mounts where readdir().d_ino != lstat().st_ino
    let expectedNFC = toStrictNFC((cleanPath as NSString).lastPathComponent)
    let matches = readRawDirectoryEntries(dirPath: cleanDir).filter { toStrictNFC($0.name) == expectedNFC }
    if matches.count == 1 {
        return matches[0]
    }
    return nil
}

/// Zero-lstat sibling collision check via dirent.d_ino + raw d_name UTF-8 bytes.
func findCollidingSiblingInode(inParent parent: String, targetNFCBytes: [UInt8], excludingInode: UInt64) -> UInt64? {
    guard let dir = parent.withCString({ opendir($0) }) else { return nil }
    defer { closedir(dir) }
    let targetLen = targetNFCBytes.count
    while let dp = readdir(dir) {
        let ino = UInt64(dp.pointee.d_ino)
        if ino == excludingInode || Int(dp.pointee.d_namlen) != targetLen { continue }
        var matches = true
        withUnsafePointer(to: dp.pointee.d_name) { namePtr in
            namePtr.withMemoryRebound(to: UInt8.self, capacity: targetLen) { u8Ptr in
                for i in 0..<targetLen {
                    if u8Ptr[i] != targetNFCBytes[i] {
                        matches = false
                        break
                    }
                }
            }
        }
        if matches { return ino }
    }
    return nil
}

/// Recursive POSIX directory collector (bottom-up ready, SF_DATALESS safe, package & symlink safe).
func collectPosixTree(
    rootPath: String,
    skipPackages: Bool = true,
    onProgress: ((Int, String) -> Void)? = nil
) -> (entries: [PosixDirEntry], skippedDataless: Int) {
    var collected = [PosixDirEntry]()
    var skippedDataless = 0
    let cleanRoot = stripTrailingSlash(rootPath)
    if isProtectedOSBoundary(cleanRoot) {
        return (collected, skippedDataless)
    }
    var stack = [cleanRoot]

    while let currentDir = stack.popLast() {
        let children = readRawDirectoryEntries(dirPath: currentDir)
        for entry in children {
            if entry.isDataless {
                skippedDataless += 1
                continue
            }
            if isProtectedOSBoundary(entry.fullPath) {
                continue
            }
            if shouldIgnoreEntryName(entry.name, isDirectory: entry.isDirectory) {
                continue
            }
            // Protect FileProvider mount-point root names under ~/Library/CloudStorage, ~/Library/Mobile Documents, and /Volumes,
            // while traversing into non-symlink, non-hidden mount directories.
            if currentDir == homeCloudStoragePath || currentDir == homeMobileDocsPath || currentDir == "/Volumes" {
                if entry.name.hasPrefix(".") || entry.isSymlink || !entry.isDirectory {
                    continue
                }
                stack.append(entry.fullPath)
                continue
            }
            collected.append(entry)
            if let cb = onProgress {
                cb(collected.count, entry.fullPath)
            }
            if entry.isDirectory && !entry.isSymlink {
                if skipPackages {
                    let ext = (entry.name as NSString).pathExtension.lowercased()
                    if !ext.isEmpty && packageExtensions.contains(ext) {
                        continue
                    }
                }
                stack.append(entry.fullPath)
            }
        }
    }

    // Bottom-up depth sort: deepest leaf entries first, parent directories last
    collected.sort {
        let d1 = $0.fullPath.utf8.filter { $0 == 0x2F }.count
        let d2 = $1.fullPath.utf8.filter { $0 == 0x2F }.count
        if d1 != d2 { return d1 > d2 }
        return $0.fullPath > $1.fullPath
    }
    return (collected, skippedDataless)
}

// MARK: - Native SQLite3 Audit Database (Thread-Safe + SQLITE_TRANSIENT + Busy Timeout)

final class AuditDatabase {
    static let shared = AuditDatabase()
    private var db: OpaquePointer?
    private let lock = NSLock()

    private init() {
        open()
        createTables()
    }

    deinit {
        close()
    }

    private func open() {
        let path = dbFileURL.path
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        if sqlite3_open(path, &db) != SQLITE_OK {
            log("Failed to open SQLite database at \(path)")
            db = nil
            return
        }
        sqlite3_busy_timeout(db, 3000)
        sqlite3_exec(db, "PRAGMA journal_mode = WAL;", nil, nil, nil)
        sqlite3_exec(db, "PRAGMA synchronous = NORMAL;", nil, nil, nil)
    }

    private func close() {
        if let db = db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let v = value {
            _ = v.withCString { cStr in
                sqlite3_bind_text(stmt, index, cStr, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func createTables() {
        guard let db = db else { return }
        let sql = """
        CREATE TABLE IF NOT EXISTS scan_sessions (
            session_id TEXT PRIMARY KEY,
            target_path TEXT,
            total_scanned INTEGER DEFAULT 0,
            total_converted INTEGER DEFAULT 0,
            total_failed INTEGER DEFAULT 0,
            is_dry_run INTEGER DEFAULT 0,
            start_time TEXT,
            end_time TEXT,
            duration_sec REAL DEFAULT 0.0
        );
        CREATE TABLE IF NOT EXISTS audit_records (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id TEXT,
            source_type TEXT,
            original_path TEXT,
            original_name TEXT,
            target_path TEXT,
            target_name TEXT,
            status TEXT,
            error_reason TEXT,
            timestamp TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_audit_status ON audit_records(status);
        CREATE INDEX IF NOT EXISTS idx_audit_session ON audit_records(session_id);
        CREATE INDEX IF NOT EXISTS idx_audit_timestamp ON audit_records(timestamp);
        """
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    func startSession(targetPath: String, isDryRun: Bool) -> String {
        lock.lock()
        defer { lock.unlock() }
        let sessionId = UUID().uuidString
        guard let db = db else { return sessionId }
        let now = isoNow()
        let sql = "INSERT INTO scan_sessions (session_id, target_path, is_dry_run, start_time) VALUES (?, ?, ?, ?);"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, sessionId)
            bindText(stmt, 2, targetPath)
            sqlite3_bind_int(stmt, 3, isDryRun ? 1 : 0)
            bindText(stmt, 4, now)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        return sessionId
    }

    func recordAudit(
        sessionId: String?,
        sourceType: String,
        originalPath: String,
        originalName: String,
        targetPath: String,
        targetName: String,
        status: String,
        errorReason: String? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = db else { return }
        let now = isoNow()
        let sql = """
        INSERT INTO audit_records
        (session_id, source_type, original_path, original_name, target_path, target_name, status, error_reason, timestamp)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, sessionId)
            bindText(stmt, 2, sourceType)
            bindText(stmt, 3, originalPath)
            bindText(stmt, 4, originalName)
            bindText(stmt, 5, targetPath)
            bindText(stmt, 6, targetName)
            bindText(stmt, 7, status)
            bindText(stmt, 8, errorReason)
            bindText(stmt, 9, now)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    func endSession(sessionId: String, scanned: Int, converted: Int, failed: Int, duration: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = db else { return }
        let now = isoNow()
        let sql = """
        UPDATE scan_sessions
        SET total_scanned = ?, total_converted = ?, total_failed = ?, end_time = ?, duration_sec = ?
        WHERE session_id = ?;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int(stmt, 1, Int32(scanned))
            sqlite3_bind_int(stmt, 2, Int32(converted))
            sqlite3_bind_int(stmt, 3, Int32(failed))
            bindText(stmt, 4, now)
            sqlite3_bind_double(stmt, 5, duration)
            bindText(stmt, 6, sessionId)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    func getRecentSessions(limit: Int = 10) -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        var results = [[String: Any]]()
        guard let db = db else { return results }
        let sql = "SELECT session_id, target_path, total_scanned, total_converted, total_failed, is_dry_run, start_time, duration_sec FROM scan_sessions ORDER BY start_time DESC LIMIT ?;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int(stmt, 1, Int32(limit))
            while sqlite3_step(stmt) == SQLITE_ROW {
                let sid = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let target = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let scanned = sqlite3_column_int(stmt, 2)
                let converted = sqlite3_column_int(stmt, 3)
                let failed = sqlite3_column_int(stmt, 4)
                let isDry = sqlite3_column_int(stmt, 5)
                let start = sqlite3_column_text(stmt, 6).map { String(cString: $0) } ?? ""
                let dur = sqlite3_column_double(stmt, 7)
                results.append([
                    "session_id": sid,
                    "target_path": target,
                    "total_scanned": Int(scanned),
                    "total_converted": Int(converted),
                    "total_failed": Int(failed),
                    "is_dry_run": isDry != 0,
                    "start_time": start,
                    "duration_sec": dur
                ])
            }
        }
        sqlite3_finalize(stmt)
        return results
    }

    func getFailures(limit: Int = 50) -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        var results = [[String: Any]]()
        guard let db = db else { return results }
        let sql = "SELECT id, original_path, original_name, error_reason, timestamp FROM audit_records WHERE status = 'FAILED' ORDER BY id DESC LIMIT ?;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int(stmt, 1, Int32(limit))
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int(stmt, 0)
                let path = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let name = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                let reason = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? "알 수 없는 에러"
                let time = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
                results.append([
                    "id": Int(id),
                    "original_path": path,
                    "original_name": name,
                    "error_reason": reason,
                    "timestamp": time
                ])
            }
        }
        sqlite3_finalize(stmt)
        return results
    }

    func getOverallStats() -> (totalConverted: Int, totalFailed: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = db else { return (0, 0) }
        var successCount = 0
        var failCount = 0
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT status, COUNT(*) FROM audit_records GROUP BY status;", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let st = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let cnt = sqlite3_column_int(stmt, 1)
                if st == "SUCCESS" { successCount = Int(cnt) }
                if st == "FAILED" { failCount = Int(cnt) }
            }
        }
        sqlite3_finalize(stmt)
        return (successCount, failCount)
    }
}

// MARK: - Hardened POSIX Crash-Safe 2-Step Rename (with Collision, Symlink & Dataless Guards)

func isFileReady(path: String) -> Bool {
    guard let st = posixLstat(path) else { return false }
    if (st.st_flags & UInt32(SF_DATALESS)) != 0 { return false }
    let modeType = st.st_mode & S_IFMT
    if modeType == S_IFDIR || modeType == S_IFLNK { return true }

    let fd = path.withCString { open($0, O_RDONLY | O_NONBLOCK) }
    if fd < 0 { return false }
    close(fd)
    return true
}

var processingSet = Set<String>()
let processingLock = NSLock()

var skippedPathCooldown = [String: Date]()
let skippedPathLock = NSLock()
let skippedPathCooldownSeconds: TimeInterval = 60

private func isPathInSkipCooldown(_ key: String, now: Date = Date()) -> Bool {
    skippedPathLock.lock()
    defer { skippedPathLock.unlock() }
    if let until = skippedPathCooldown[key] {
        if until > now {
            return true
        }
        skippedPathCooldown.removeValue(forKey: key)
    }
    return false
}

private func markPathSkipCooldown(_ key: String, now: Date = Date()) {
    skippedPathLock.lock()
    if skippedPathCooldown.count > 4096 {
        skippedPathCooldown = skippedPathCooldown.filter { $0.value > now }
        if skippedPathCooldown.count > 4096 {
            skippedPathCooldown.removeAll(keepingCapacity: true)
        }
    }
    skippedPathCooldown[key] = now.addingTimeInterval(skippedPathCooldownSeconds)
    skippedPathLock.unlock()
}

enum RenameResult {
    case success(targetName: String, targetPath: String)
    case failed(reason: String)
    case skippedNotDecomposed
    case skippedBusy
    case skippedNotExists
    case skippedDataless
    case skippedSymlink
    case skippedProtectedBoundary
    case skippedReadOnly
}

func safeRenameToNFCWithResult(
    path: String,
    sessionId: String? = nil,
    sourceType: String = "WATCHER"
) -> RenameResult {
    if isProtectedOSBoundary(path) || isMountPointRoot(path) {
        return .skippedProtectedBoundary
    }
    let lockKey = toStrictNFC(path)
    if isPathInSkipCooldown(lockKey) {
        return .skippedBusy
    }
    processingLock.lock()
    if processingSet.contains(lockKey) {
        processingLock.unlock()
        return .skippedBusy
    }
    processingSet.insert(lockKey)
    processingLock.unlock()

    defer {
        processingLock.lock()
        processingSet.remove(lockKey)
        processingLock.unlock()
    }

    // Resolve TRUE on-disk entry via POSIX lstat + readdir inode match
    guard let diskEntry = resolveExactDiskEntry(forPath: path) else {
        return .skippedNotExists
    }
    if diskEntry.isDataless {
        markPathSkipCooldown(lockKey)
        log("Skipped cloud-evicted SF_DATALESS placeholder: \(diskEntry.name)")
        return .skippedDataless
    }
    if diskEntry.isSymlink {
        markPathSkipCooldown(lockKey)
        log("Skipped symlink for safety: \(diskEntry.name)")
        return .skippedSymlink
    }

    let actualPath = diskEntry.fullPath
    if isProtectedOSBoundary(actualPath) || isMountPointRoot(actualPath) {
        return .skippedProtectedBoundary
    }
    let originalName = diskEntry.name
    guard isDecomposed(originalName) else { return .skippedNotDecomposed }

    guard isFileReady(path: actualPath) else {
        log("File not ready yet, deferring: \(originalName)")
        return .skippedBusy
    }

    let parent = (actualPath as NSString).deletingLastPathComponent
    guard isDirectoryWritable(parent) else {
        log("Skipped read-only or non-writable parent directory: \(parent)")
        return .skippedReadOnly
    }
    let nfcName = toStrictNFC(originalName)

    // Distinct-inode collision guard (zero-lstat dirent.d_ino scan; protects case/norm-sensitive volumes)
    if let existingIno = findCollidingSiblingInode(
        inParent: parent,
        targetNFCBytes: Array(nfcName.utf8),
        excludingInode: diskEntry.inode
    ) {
        let reason = "동일 NFC 이름의 별도 파일 충돌 감지 (source ino=\(diskEntry.inode), existing ino=\(existingIno))"
        log("Collision guard blocked rename for '\(originalName)': \(reason)")
        AuditDatabase.shared.recordAudit(
            sessionId: sessionId,
            sourceType: sourceType,
            originalPath: actualPath,
            originalName: originalName,
            targetPath: "\(parent)/\(nfcName)",
            targetName: nfcName,
            status: "FAILED",
            errorReason: reason
        )
        return .failed(reason: reason)
    }

    let finalPath = "\(parent)/\(nfcName)"
    let fullJournalTmpName = ".__nfc_tmp_\(UUID().uuidString)_\(nfcName)"

    // Near-NAME_MAX fast path (> 255 UTF-8 bytes with 48-byte journal prefix):
    // Try atomic 1-step Darwin renamex_np(RENAME_EXCL) first so 208..255B filenames never hit ENAMETOOLONG (errno 63).
    if fullJournalTmpName.utf8.count > Int(NAME_MAX) {
        let directRc = actualPath.withCString { src in
            finalPath.withCString { dst in renamex_np(src, dst, UInt32(RENAME_EXCL)) }
        }
        if directRc == 0,
           let verified = resolveExactDiskEntry(forPath: finalPath),
           verified.name.utf8.elementsEqual(nfcName.utf8) {
            log("Normalized (near-NAME_MAX renamex_np): '\(originalName)' -> '\(nfcName)' at \(parent)")
            AuditDatabase.shared.recordAudit(
                sessionId: sessionId,
                sourceType: sourceType,
                originalPath: actualPath,
                originalName: originalName,
                targetPath: finalPath,
                targetName: nfcName,
                status: "SUCCESS",
                errorReason: nil
            )
            return .success(targetName: nfcName, targetPath: finalPath)
        }
    }

    let tmpName = fullJournalTmpName.utf8.count <= Int(NAME_MAX)
        ? fullJournalTmpName
        : ".__nfc_tmp_\(UUID().uuidString)"
    let tmpPath = "\(parent)/\(tmpName)"

    // Step 1: Atomic move to intent-preserving (or compact near-NAME_MAX) temp journal name
    let step1Rc = actualPath.withCString { src in
        tmpPath.withCString { dst in rename(src, dst) }
    }
    if step1Rc != 0 {
        let errCode = errno
        if errCode == ENOENT {
            return .skippedNotExists
        }
        let errStr = String(cString: strerror(errCode))
        let reason = "임시 경로 변경 실패: \(errStr) (errno \(errCode))"
        log("Rename step 1 failed for '\(originalName)': \(reason)")
        AuditDatabase.shared.recordAudit(
            sessionId: sessionId,
            sourceType: sourceType,
            originalPath: actualPath,
            originalName: originalName,
            targetPath: finalPath,
            targetName: nfcName,
            status: "FAILED",
            errorReason: reason
        )
        return .failed(reason: reason)
    }

    // Step 2: Atomic move to clean NFC final name (pure C string bypassing Cocoa URL)
    let step2Rc = tmpPath.withCString { src in
        finalPath.withCString { dst in rename(src, dst) }
    }
    if step2Rc != 0 {
        let errCode = errno
        let errStr = String(cString: strerror(errCode))
        let reason = "완성형 최종 변경 실패: \(errStr) (errno \(errCode))"
        log("Rename step 2 failed for '\(originalName)': \(reason)")
        // Rollback
        _ = tmpPath.withCString { src in
            actualPath.withCString { dst in rename(src, dst) }
        }
        AuditDatabase.shared.recordAudit(
            sessionId: sessionId,
            sourceType: sourceType,
            originalPath: actualPath,
            originalName: originalName,
            targetPath: finalPath,
            targetName: nfcName,
            status: "FAILED",
            errorReason: reason
        )
        return .failed(reason: reason)
    }

    log("Normalized: '\(originalName)' -> '\(nfcName)' at \(parent)")
    AuditDatabase.shared.recordAudit(
        sessionId: sessionId,
        sourceType: sourceType,
        originalPath: actualPath,
        originalName: originalName,
        targetPath: finalPath,
        targetName: nfcName,
        status: "SUCCESS",
        errorReason: nil
    )
    return .success(targetName: nfcName, targetPath: finalPath)
}

@discardableResult
func safeRenameToNFC(path: String) -> Bool {
    switch safeRenameToNFCWithResult(path: path, sessionId: nil, sourceType: "WATCHER") {
    case .success: return true
    default: return false
    }
}

// MARK: - Crash Recovery & Sweep (Pure POSIX)

func recoverOrphanTempFiles(at rootPath: String) {
    let prefix = ".__nfc_tmp_"
    let cleanRoot = stripTrailingSlash(rootPath)
    if isProtectedOSBoundary(cleanRoot) { return }
    var stack = [cleanRoot]

    while let currentDir = stack.popLast() {
        let entries = readRawDirectoryEntries(dirPath: currentDir)
        for entry in entries {
            if entry.isDataless || isProtectedOSBoundary(entry.fullPath) { continue }
            if currentDir == homeCloudStoragePath || currentDir == homeMobileDocsPath || currentDir == "/Volumes" {
                if !entry.name.hasPrefix(".") && entry.isDirectory && !entry.isSymlink {
                    stack.append(entry.fullPath)
                }
                continue
            }
            if entry.name.hasPrefix(prefix) {
                let remainder = String(entry.name.dropFirst(prefix.count))
                if let firstUnderscore = remainder.firstIndex(of: "_") {
                    let rawTarget = String(remainder[remainder.index(after: firstUnderscore)...])
                    let targetName = toStrictNFC(rawTarget)
                    let finalPath = "\(currentDir)/\(targetName)"
                    if posixLstat(finalPath) == nil {
                        let rc = entry.fullPath.withCString { src in
                            finalPath.withCString { dst in rename(src, dst) }
                        }
                        if rc == 0 {
                            log("Crash recovery restored: '\(entry.name)' -> '\(targetName)'")
                            AuditDatabase.shared.recordAudit(
                                sessionId: nil,
                                sourceType: "RECOVERY",
                                originalPath: entry.fullPath,
                                originalName: entry.name,
                                targetPath: finalPath,
                                targetName: targetName,
                                status: "SUCCESS",
                                errorReason: "Crash recovery"
                            )
                        }
                    } else {
                        _ = entry.fullPath.withCString { unlink($0) }
                        log("Cleaned stale redundant temp file: '\(entry.name)'")
                    }
                }
            } else if entry.isDirectory && !entry.isSymlink && !shouldIgnoreEntryName(entry.name, isDirectory: true) {
                stack.append(entry.fullPath)
            }
        }
    }
}

@discardableResult
func sweepDirectory(rootPath: String) -> Int {
    recoverOrphanTempFiles(at: rootPath)
    let (entries, _) = collectPosixTree(rootPath: rootPath)
    var count = 0
    for entry in entries {
        if isDecomposed(entry.name) {
            if safeRenameToNFC(path: entry.fullPath) {
                count += 1
            }
        }
    }
    return count
}

// MARK: - Structural ZIP Parser & Clean NFC + 0x0800 Rewriter (Zero Payload Corruption!)

func readUInt16LE(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
}

func readUInt32LE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    return UInt32(bytes[offset])
        | (UInt32(bytes[offset + 1]) << 8)
        | (UInt32(bytes[offset + 2]) << 16)
        | (UInt32(bytes[offset + 3]) << 24)
}

func writeUInt16LE(_ v: UInt16, into out: inout [UInt8]) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
}

func writeUInt32LE(_ v: UInt32, into out: inout [UInt8]) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 24) & 0xFF))
}

func isZipJunkEntry(_ entryName: String) -> Bool {
    if entryName.hasPrefix("__MACOSX/") || entryName == "__MACOSX" { return true }
    let comps = entryName.split(separator: "/")
    for c in comps {
        if c == "__MACOSX" || c == ".DS_Store" || c.hasPrefix("._") {
            return true
        }
    }
    return false
}

enum ZipDisposition: String {
    case patched = "PATCHED"
    case alreadyClean = "ALREADY_CLEAN"
    case skippedZip64 = "SKIPPED_ZIP64"
    case skippedLegacyEncoding = "SKIPPED_LEGACY_NON_UTF8"
    case skippedTooLarge = "SKIPPED_TOO_LARGE"
    case skippedUnreadable = "SKIPPED_UNREADABLE"
}

struct ZipRewriteSummary {
    let modified: Bool
    let flagsPatched: Int
    let filenamesNormalized: Int
    let junkRemoved: Int
    let disposition: ZipDisposition
}

let maxAutoZipRewriteBytes: Int64 = 512 * 1024 * 1024     // 512 MB cap for background FSEvents watcher
let maxManualZipRewriteBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GB cap for manual CLI/GUI repair

func readDataU16LE(_ data: Data, _ offset: Int) -> UInt16 {
    return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
}

func readDataU32LE(_ data: Data, _ offset: Int) -> UInt32 {
    return UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
}

func appendU16LE(_ v: UInt16, into out: inout Data) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
}

func appendU32LE(_ v: UInt32, into out: inout Data) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 24) & 0xFF))
}

/// Structurally parses ZIP from EOCD -> Central Directory -> exact Local File Header offsets via zero-copy mmap.
/// - Zero heap allocation when archive is already clean, ZIP64, or non-UTF-8 (prevents multi-GB OOM spikes!)
/// - Normalizes NFD entry filenames inside ZIP to pure NFC UTF-8
/// - Strips macOS junk (__MACOSX/, .DS_Store, ._*)
/// - Sets 0x0800 UTF-8 Language Encoding Flag on both LFH and CDH
/// - Never scans or mutates compressed file payload bytes (immune to PK\x03\x04 inside payloads!)
func rewriteZipToCleanNFC(zipPath: String, maxBytes: Int64 = maxManualZipRewriteBytes) -> ZipRewriteSummary {
    guard let st = posixLstat(zipPath), (st.st_flags & UInt32(SF_DATALESS)) == 0 else {
        return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }
    if Int64(st.st_size) > maxBytes {
        return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedTooLarge)
    }
    let parent = (zipPath as NSString).deletingLastPathComponent
    guard isDirectoryWritable(parent) else {
        return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: zipPath), options: [.mappedIfSafe]) else {
        return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }
    let totalLen = data.count
    guard totalLen >= 22 else {
        return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }

    // 1. Locate End of Central Directory (PK\x05\x06) searching backwards over mmap'd Data
    let minEocdPos = max(0, totalLen - 65557)
    var eocdPos = -1
    var pos = totalLen - 22
    while pos >= minEocdPos {
        if data[pos] == 0x50 && data[pos + 1] == 0x4B && data[pos + 2] == 0x05 && data[pos + 3] == 0x06 {
            let commentLen = Int(readDataU16LE(data, pos + 20))
            if pos + 22 + commentLen == totalLen {
                eocdPos = pos
                break
            }
        }
        pos -= 1
    }
    guard eocdPos >= 0 else {
        return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }

    let diskNum = readDataU16LE(data, eocdPos + 4)
    let cdDisk = readDataU16LE(data, eocdPos + 6)
    let cdEntriesOnDisk = readDataU16LE(data, eocdPos + 8)
    let cdEntryCount = readDataU16LE(data, eocdPos + 10)
    let cdSize = readDataU32LE(data, eocdPos + 12)
    let cdOffset = readDataU32LE(data, eocdPos + 16)
    let eocdCommentLen = Int(readDataU16LE(data, eocdPos + 20))

    // Guard against multi-disk or ZIP64 archives (safe no-op instead of corruption)
    if diskNum != 0 || cdDisk != 0 || cdEntriesOnDisk != cdEntryCount
        || cdEntryCount == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF {
        return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedZip64)
    }

    let cdStart = Int(cdOffset)
    let cdEnd = cdStart + Int(cdSize)
    guard cdStart >= 0 && cdEnd <= eocdPos else {
        return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }

    struct ParsedEntryRange {
        let cdOffset: Int
        let cdNameLen: Int
        let cdExtraEnd: Int
        let cdEntryEnd: Int
        let lfhOffset: Int
        let lfhNameLen: Int
        let dataStart: Int
        let dataEnd: Int
        let finalNameBytes: [UInt8]
        let setUtf8Flag: Bool
        let nameChanged: Bool
        let flagNeeded: Bool
        let isJunk: Bool
    }

    var parsed = [ParsedEntryRange]()
    parsed.reserveCapacity(Int(cdEntryCount))
    var cur = cdStart
    var sawNonUtf8Entry = false

    for _ in 0..<Int(cdEntryCount) {
        guard cur + 46 <= cdEnd,
              data[cur] == 0x50 && data[cur + 1] == 0x4B && data[cur + 2] == 0x01 && data[cur + 3] == 0x02 else {
            return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
        }

        let cdFlag = readDataU16LE(data, cur + 8)
        let cdCompSize = Int(readDataU32LE(data, cur + 20))
        let cdNameLen = Int(readDataU16LE(data, cur + 28))
        let cdExtraLen = Int(readDataU16LE(data, cur + 30))
        let cdCommentLen = Int(readDataU16LE(data, cur + 32))
        let lfhOffset = Int(readDataU32LE(data, cur + 42))

        let cdExtraStart = cur + 46 + cdNameLen
        let cdExtraEnd = cdExtraStart + cdExtraLen
        let cdEntryEnd = cdExtraEnd + cdCommentLen
        guard cdEntryEnd <= cdEnd else {
            return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
        }

        let rawNameBytes = [UInt8](data[(cur + 46)..<cdExtraStart])
        let entryCdStart = cur
        cur = cdEntryEnd

        guard lfhOffset >= 0 && lfhOffset + 30 <= cdStart,
              data[lfhOffset] == 0x50 && data[lfhOffset + 1] == 0x4B && data[lfhOffset + 2] == 0x03 && data[lfhOffset + 3] == 0x04 else {
            return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
        }

        let lfhFlag = readDataU16LE(data, lfhOffset + 6)
        let lfhNameLen = Int(readDataU16LE(data, lfhOffset + 26))
        let lfhExtraLen = Int(readDataU16LE(data, lfhOffset + 28))
        let dataStart = lfhOffset + 30 + lfhNameLen + lfhExtraLen
        var dataEnd = dataStart + cdCompSize
        guard dataEnd <= cdStart else {
            return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
        }

        if (lfhFlag & 0x0008) != 0 {
            if dataEnd + 16 <= cdStart && data[dataEnd] == 0x50 && data[dataEnd + 1] == 0x4B && data[dataEnd + 2] == 0x07 && data[dataEnd + 3] == 0x08 {
                dataEnd += 16
            } else if dataEnd + 12 <= cdStart {
                dataEnd += 12
            } else {
                return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
            }
        }

        var finalNameBytes = rawNameBytes
        var isValidUtf8 = false
        var nameChanged = false
        var isJunk = false

        if let decoded = String(bytes: rawNameBytes, encoding: .utf8) {
            isValidUtf8 = true
            isJunk = isZipJunkEntry(decoded)
            let nfc = toStrictNFC(decoded)
            let nfcBytes = Array(nfc.utf8)
            if nfcBytes != rawNameBytes {
                finalNameBytes = nfcBytes
                nameChanged = true
            }
        } else {
            sawNonUtf8Entry = true
        }

        let needsFlag = isValidUtf8 && (((lfhFlag & 0x0800) == 0) || ((cdFlag & 0x0800) == 0))
        parsed.append(ParsedEntryRange(
            cdOffset: entryCdStart,
            cdNameLen: cdNameLen,
            cdExtraEnd: cdExtraEnd,
            cdEntryEnd: cdEntryEnd,
            lfhOffset: lfhOffset,
            lfhNameLen: lfhNameLen,
            dataStart: dataStart,
            dataEnd: dataEnd,
            finalNameBytes: finalNameBytes,
            setUtf8Flag: isValidUtf8,
            nameChanged: nameChanged,
            flagNeeded: needsFlag,
            isJunk: isJunk
        ))
    }

    let kept = parsed.filter { !$0.isJunk }
    let junkRemoved = parsed.count - kept.count
    let filenamesNormalized = kept.filter { $0.nameChanged }.count
    let flagsPatched = kept.filter { $0.flagNeeded }.count

    if junkRemoved == 0 && filenamesNormalized == 0 && flagsPatched == 0 {
        let disp: ZipDisposition = sawNonUtf8Entry ? .skippedLegacyEncoding : .alreadyClean
        return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: disp)
    }

    // Allocate output Data ONLY when actual header/junk modifications are required
    var out = Data()
    out.reserveCapacity(totalLen)
    var newOffsets = [UInt32]()
    newOffsets.reserveCapacity(kept.count)

    for entry in kept {
        newOffsets.append(UInt32(out.count))
        var lfh = [UInt8](data[entry.lfhOffset..<(entry.lfhOffset + 30)])
        if entry.setUtf8Flag {
            lfh[7] |= 0x08
        }
        let nLen = UInt16(entry.finalNameBytes.count)
        lfh[26] = UInt8(nLen & 0xFF)
        lfh[27] = UInt8((nLen >> 8) & 0xFF)

        out.append(contentsOf: lfh)
        out.append(contentsOf: entry.finalNameBytes)
        let lfhExtraStart = entry.lfhOffset + 30 + entry.lfhNameLen
        if lfhExtraStart < entry.dataStart {
            out.append(data[lfhExtraStart..<entry.dataStart])
        }
        if entry.dataStart < entry.dataEnd {
            out.append(data[entry.dataStart..<entry.dataEnd])
        }
    }

    let newCdOffset = UInt32(out.count)
    for (idx, entry) in kept.enumerated() {
        var cd = [UInt8](data[entry.cdOffset..<(entry.cdOffset + 46)])
        if entry.setUtf8Flag {
            cd[9] |= 0x08
        }
        let nLen = UInt16(entry.finalNameBytes.count)
        cd[28] = UInt8(nLen & 0xFF)
        cd[29] = UInt8((nLen >> 8) & 0xFF)

        let off = newOffsets[idx]
        cd[42] = UInt8(off & 0xFF)
        cd[43] = UInt8((off >> 8) & 0xFF)
        cd[44] = UInt8((off >> 16) & 0xFF)
        cd[45] = UInt8((off >> 24) & 0xFF)

        out.append(contentsOf: cd)
        out.append(contentsOf: entry.finalNameBytes)
        let cdExtraStart = entry.cdOffset + 46 + entry.cdNameLen
        if cdExtraStart < entry.cdEntryEnd {
            out.append(data[cdExtraStart..<entry.cdEntryEnd])
        }
    }
    let newCdSize = UInt32(out.count) - newCdOffset

    out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
    appendU16LE(0, into: &out)
    appendU16LE(0, into: &out)
    appendU16LE(UInt16(kept.count), into: &out)
    appendU16LE(UInt16(kept.count), into: &out)
    appendU32LE(newCdSize, into: &out)
    appendU32LE(newCdOffset, into: &out)
    appendU16LE(UInt16(eocdCommentLen), into: &out)
    if eocdCommentLen > 0 {
        out.append(data[(eocdPos + 22)..<totalLen])
    }

    let nsZip = zipPath as NSString
    let baseName = toStrictNFC(nsZip.lastPathComponent)
    let candZipTmp = ".__nfc_tmp_\(UUID().uuidString)_\(baseName)"
    let safeZipTmp = candZipTmp.utf8.count <= Int(NAME_MAX) ? candZipTmp : ".__nfc_tmp_\(UUID().uuidString).zip"
    let tmpPath = "\(parent)/\(safeZipTmp)"
    do {
        try out.write(to: URL(fileURLWithPath: tmpPath), options: [])
        let rc = tmpPath.withCString { src in
            zipPath.withCString { dst in rename(src, dst) }
        }
        if rc != 0 {
            _ = tmpPath.withCString { unlink($0) }
            return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
        }
        return ZipRewriteSummary(
            modified: true,
            flagsPatched: flagsPatched,
            filenamesNormalized: filenamesNormalized,
            junkRemoved: junkRemoved,
            disposition: .patched
        )
    } catch {
        _ = tmpPath.withCString { unlink($0) }
        return ZipRewriteSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }
}

// MARK: - Subcommand: Fix (Manual Batch Normalizer)

func runFixCommand(args: [String]) {
    guard !args.isEmpty else {
        showNotification(title: "자모 결합 실패", subtitle: "선택된 파일이나 폴더가 없습니다.")
        exit(1)
    }

    var totalFixed = 0
    for rawPath in args {
        let path = (rawPath as NSString).expandingTildeInPath
        guard let st = posixLstat(path) else { continue }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR

        if isDir {
            totalFixed += sweepDirectory(rootPath: path)
            if safeRenameToNFC(path: path) {
                totalFixed += 1
            }
        } else {
            if safeRenameToNFC(path: path) {
                totalFixed += 1
            }
        }
    }

    if totalFixed > 0 {
        showNotification(
            title: "한글 자모 결합 완료",
            subtitle: "총 \(totalFixed)개 항목 결합됨",
            message: "NFD 자모 분리가 NFC 완성형으로 정상 변환되었습니다."
        )
    } else {
        showNotification(
            title: "한글 자모 확인",
            subtitle: "변환할 항목 없음",
            message: "선택한 모든 파일과 폴더명이 이미 완성형(NFC)입니다."
        )
    }
}

// MARK: - Subcommand: Scan (Deep Recursive Full Normalizer with Audit DB)

@discardableResult
func runScanCommand(args: [String]) -> (scanned: Int, fixed: Int, failed: Int, datalessSkipped: Int) {
    var isDryRun = false
    var isGuiProgress = false
    var isQuiet = false
    var targetPaths = [String]()

    for arg in args {
        if arg == "--dry-run" || arg == "-n" {
            isDryRun = true
        } else if arg == "--gui-progress" {
            isGuiProgress = true
        } else if arg == "--quiet" || arg == "-q" {
            isQuiet = true
        } else {
            targetPaths.append(arg)
        }
    }

    if targetPaths.isEmpty {
        targetPaths = loadMonitoredPaths()
    }

    if !isGuiProgress && !isQuiet {
        print("============================================================")
        print("  🔍 Grive한글가드 v\(ENGINE_VERSION): POSIX 전수 스캔 & 감사 장부 기록")
        if isDryRun {
            print("  ⚠️  [미리보기 모드] 실제 파일명은 변경되지 않습니다.")
        }
        print("  💾 로컬 감사 DB: \(dbFileURL.path)")
        print("============================================================")
    }

    var totalScanned = 0
    var totalFixed = 0
    var totalFailed = 0
    var totalDatalessSkipped = 0
    let startTime = Date()

    for rawPath in targetPaths {
        let path = (rawPath as NSString).expandingTildeInPath
        guard posixLstat(path) != nil else {
            if isGuiProgress {
                print("[STREAM:ERROR:경로가 존재하지 않습니다: \(path)]")
                fflush(stdout)
            } else if !isQuiet {
                print("❌ 경로가 존재하지 않습니다: \(path)")
            }
            continue
        }

        let sessionId = AuditDatabase.shared.startSession(targetPath: path, isDryRun: isDryRun)
        if !isGuiProgress && !isQuiet {
            print("\n📂 대상 디렉터리: \(path) (세션: \(sessionId.prefix(8)))")
        }

        if !isDryRun {
            recoverOrphanTempFiles(at: path)
        }

        let (collected, skippedDataless) = collectPosixTree(rootPath: path) { count, currPath in
            if isGuiProgress {
                if count % 25 == 0 {
                    print("[STREAM:COLLECT:\(count):\(currPath)]")
                    fflush(stdout)
                }
            } else if !isQuiet && count % 500 == 0 {
                print("\r  📂 \(count)개 파일 탐색 중...", terminator: "")
                fflush(stdout)
            }
        }
        totalDatalessSkipped += skippedDataless

        if isGuiProgress {
            print("[STREAM:COLLECT_DONE:\(collected.count)]")
            fflush(stdout)
        }

        var sessionScanned = 0
        var sessionFixed = 0
        var sessionFailed = 0

        for (idx, entry) in collected.enumerated() {
            totalScanned += 1
            sessionScanned += 1
            let p = entry.fullPath
            let name = entry.name

            if isGuiProgress && (idx % 10 == 0 || isDecomposed(name)) {
                print("[STREAM:PROGRESS:\(idx + 1):\(collected.count):\(totalFixed):\(totalFailed):\(p)]")
                fflush(stdout)
            }

            if isDecomposed(name) {
                let nfc = toStrictNFC(name)
                if isDryRun {
                    totalFixed += 1
                    sessionFixed += 1
                    AuditDatabase.shared.recordAudit(
                        sessionId: sessionId,
                        sourceType: "SCAN",
                        originalPath: p,
                        originalName: name,
                        targetPath: "\((p as NSString).deletingLastPathComponent)/\(nfc)",
                        targetName: nfc,
                        status: "DRY_RUN",
                        errorReason: nil
                    )
                    if isGuiProgress {
                        print("[STREAM:CONVERTED:\(name):\(nfc):\(p)]")
                        fflush(stdout)
                    } else if !isQuiet {
                        print("\r  🔍 [발견] '\(name)' ➔ '\(nfc)'")
                    }
                } else {
                    let result = safeRenameToNFCWithResult(path: p, sessionId: sessionId, sourceType: "SCAN")
                    switch result {
                    case .success:
                        totalFixed += 1
                        sessionFixed += 1
                        if isGuiProgress {
                            print("[STREAM:CONVERTED:\(name):\(nfc):\(p)]")
                            fflush(stdout)
                        } else if !isQuiet {
                            print("\r  ✅ [수복] '\(name)' ➔ '\(nfc)'")
                        }
                    case .failed(let reason):
                        totalFailed += 1
                        sessionFailed += 1
                        if isGuiProgress {
                            print("[STREAM:FAILED:\(name):\(reason):\(p)]")
                            fflush(stdout)
                        } else if !isQuiet {
                            print("\r  ❌ [실패] '\(name)' (\(reason))")
                        }
                    default:
                        break
                    }
                }
            }
            if !isGuiProgress && !isQuiet && idx % 200 == 0 {
                print("\r  🔍 \(totalScanned)/\(collected.count)개 항목 검사 중 (수복: \(totalFixed)건, 실패: \(totalFailed)건)...", terminator: "")
                fflush(stdout)
            }
        }

        let sessionDuration = Date().timeIntervalSince(startTime)
        AuditDatabase.shared.endSession(
            sessionId: sessionId,
            scanned: sessionScanned,
            converted: sessionFixed,
            failed: sessionFailed,
            duration: sessionDuration
        )
    }

    let duration = String(format: "%.2f", Date().timeIntervalSince(startTime))
    if isGuiProgress {
        print("[STREAM:DONE:\(duration):\(totalScanned):\(totalFixed):\(totalFailed)]")
        fflush(stdout)
    } else if !isQuiet {
        print("\n============================================================")
        print("  🎉 스캔 완료 (\(duration)초) | 검사: \(totalScanned)개 | ✅ 수복: \(totalFixed)개 | ❌ 실패: \(totalFailed)개 | ☁️ Dataless 건너뜀: \(totalDatalessSkipped)개")
        if totalFailed > 0 {
            print("  ⚠️  실패 상세 사유: 'nfc_watcher failures'")
        }
        print("============================================================")
    }

    if !isDryRun && !isGuiProgress && !isQuiet {
        showNotification(
            title: "기존 파일 자모 전수 수복 완료",
            subtitle: "성공: \(totalFixed)건 / 실패: \(totalFailed)건",
            message: "검사 항목: \(totalScanned)개 (소요시간: \(duration)초)"
        )
    }
    return (totalScanned, totalFixed, totalFailed, totalDatalessSkipped)
}

// MARK: - NEW Subcommand: AI Pipeline Audit (ai-audit)

// MARK: - Zero-Popup CLT-Safe Git Resolution & Pure-Swift .gitconfig Fallback

func resolveSafeGitExecutable() -> String? {
    if let overrideGit = ProcessInfo.processInfo.environment["GRIVE_GIT_BIN"] {
        if overrideGit == "NONE" || overrideGit.isEmpty { return nil }
        return fm.isExecutableFile(atPath: overrideGit) ? overrideGit : nil
    }
    // Never invoke /usr/bin/git directly without verifying real developer tools on disk,
    // because Apple's /usr/bin/xcrun shim triggers a modal GUI install dialog on consumer Macs!
    let realGitCandidates = [
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git"
    ]
    for cand in realGitCandidates {
        if fm.isExecutableFile(atPath: cand) {
            return cand
        }
    }
    return nil
}

func readPureSwiftGitPrecompose(homePath: String) -> String? {
    let gitconfigCandidates = [
        "\(homePath)/.gitconfig",
        "\(homePath)/.config/git/config"
    ]
    for cfgPath in gitconfigCandidates {
        guard let txt = try? String(contentsOfFile: cfgPath, encoding: .utf8) else { continue }
        var inCore = false
        for rawLine in txt.components(separatedBy: .newlines) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
                .map(String.init)?
                .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
                .map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            if line.isEmpty { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let sec = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces).lowercased()
                inCore = (sec == "core")
                continue
            }
            if inCore, let eq = line.firstIndex(of: "=") {
                let k = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces).lowercased()
                if k == "precomposeunicode" {
                    return v
                }
            }
        }
    }
    return nil
}

@discardableResult
func writePureSwiftGitCoreDefaults(homePath: String) -> Bool {
    let cfgPath = "\(homePath)/.gitconfig"
    if isSymlinkPath(cfgPath) && !isDirectoryWritable(cfgPath) {
        return false
    }
    if fm.fileExists(atPath: cfgPath) && cfgPath.withCString({ access($0, W_OK) != 0 }) {
        return false
    }
    var txt = (try? String(contentsOfFile: cfgPath, encoding: .utf8)) ?? ""
    if readPureSwiftGitPrecompose(homePath: homePath) == "true" && txt.lowercased().contains("quotepath") {
        return true
    }
    if !txt.isEmpty && !txt.hasSuffix("\n") { txt += "\n" }
    txt += "[core]\n\tprecomposeUnicode = true\n\tquotepath = false\n"
    do {
        try txt.write(toFile: cfgPath, atomically: true, encoding: .utf8)
        return true
    } catch {
        return false
    }
}

func queryGitPrecomposeUnicode() -> String {
    return queryGitPrecomposeForCurrentHome()
}

func runAIAuditCommand(args: [String]) {
    var jsonOut = false
    var scanContent = false
    var strictMode = false
    var targetPaths = [String]()

    for arg in args {
        if arg == "--json" {
            jsonOut = true
        } else if arg == "--content" || arg == "-c" {
            scanContent = true
        } else if arg == "--strict" {
            strictMode = true
        } else {
            targetPaths.append(arg)
        }
    }

    if targetPaths.isEmpty {
        targetPaths = loadMonitoredPaths()
    }

    var totalFiles = 0
    var skippedDataless = 0
    var skippedSymlinks = 0
    var nfdFilenames = 0
    var regexBypassFilenames = 0
    var totalNfdNameBytes = 0
    var totalNfcNameBytes = 0

    var textFilesScanned = 0
    var nfdContentFiles = 0
    var totalContentJamoCount = 0
    var nfkcSensitiveFiles = 0
    var nfkcDamagedFiles = 0

    var findings = [[String: Any]]()

    for rawPath in targetPaths {
        let path = (rawPath as NSString).expandingTildeInPath
        guard posixLstat(path) != nil else { continue }
        let (entries, dl) = collectPosixTree(rootPath: path)
        skippedDataless += dl

        for entry in entries {
            totalFiles += 1
            if entry.isSymlink {
                skippedSymlinks += 1
                continue
            }
            if isDecomposed(entry.name) {
                nfdFilenames += 1
                let nfc = toStrictNFC(entry.name)
                let bNfd = entry.utf8Bytes.count
                let bNfc = nfc.utf8.count
                totalNfdNameBytes += bNfd
                totalNfcNameBytes += bNfc
                let rxBypass = hasRegexHangulBypassRisk(entry.name)
                if rxBypass { regexBypassFilenames += 1 }

                if findings.count < 50 {
                    findings.append([
                        "kind": "NFD_FILENAME",
                        "path": entry.fullPath,
                        "name_nfc": nfc,
                        "bytes_nfd": bNfd,
                        "bytes_nfc": bNfc,
                        "regex_bypass_risk": rxBypass,
                        "sqlite_pk_dup_risk": true
                    ])
                }
            }

            if scanContent && entry.isRegularFile && !entry.isSymlink && entry.size > 0 && entry.size <= maxTextAuditBytes {
                let ext = (entry.name as NSString).pathExtension.lowercased()
                if textAuditExtensions.contains(ext) {
                    if let rawData = try? Data(contentsOf: URL(fileURLWithPath: entry.fullPath)),
                       !rawData.contains(0), // skip binary files with NUL bytes
                       let content = String(data: rawData, encoding: .utf8) {
                        textFilesScanned += 1
                        let jamoCount = containsHangulConjoiningJamo(content)
                        let loneChoseong = countLoneNFKCDamagedChoseong(content)
                        if hasNFKCSensitiveChars(content) {
                            nfkcSensitiveFiles += 1
                        }
                        if loneChoseong > 0 {
                            nfkcDamagedFiles += 1
                        }
                        if jamoCount > 0 {
                            nfdContentFiles += 1
                            totalContentJamoCount += jamoCount
                            if findings.count < 50 {
                                findings.append([
                                    "kind": "NFD_CONTENT",
                                    "path": entry.fullPath,
                                    "conjoining_jamo_count": jamoCount,
                                    "lone_nfkc_choseong_count": loneChoseong,
                                    "ai_impact": "BBPE token inflation / KV cache split / RAG drop / ONNX false-positive risk"
                                ])
                            }
                        }
                    }
                }
            }
        }
    }

    let gitPrecompose = queryGitPrecomposeUnicode()
    let inflationPct: Double = totalNfcNameBytes > 0
        ? (Double(totalNfdNameBytes - totalNfcNameBytes) / Double(totalNfcNameBytes)) * 100.0
        : 0.0
    let isClean = (nfdFilenames == 0 && nfdContentFiles == 0)

    let report: [String: Any] = [
        "schema": "grive-hangul-guard.ai-audit.v2",
        "engine_version": ENGINE_VERSION,
        "timestamp": isoNow(),
        "scanned_roots": targetPaths,
        "content_audit_enabled": scanContent,
        "clean": isClean,
        "metrics": [
            "total_entries_scanned": totalFiles,
            "skipped_dataless": skippedDataless,
            "skipped_symlinks": skippedSymlinks,
            "nfd_filenames": nfdFilenames,
            "regex_bypass_filenames": regexBypassFilenames,
            "filename_bytes_nfd": totalNfdNameBytes,
            "filename_bytes_nfc": totalNfcNameBytes,
            "filename_byte_inflation_pct": Double(String(format: "%.1f", inflationPct)) ?? 0.0,
            "text_files_scanned": textFilesScanned,
            "nfd_content_files": nfdContentFiles,
            "nfd_content_jamo_scalars": totalContentJamoCount,
            "nfkc_sensitive_files": nfkcSensitiveFiles,
            "nfkc_damaged_lone_choseong_files": nfkcDamagedFiles,
            "git_core_precompose_unicode": gitPrecompose
        ],
        "findings": findings
    ]

    if jsonOut {
        if let jsonData = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
           let jsonStr = String(data: jsonData, encoding: .utf8) {
            print(jsonStr)
        }
    } else {
        print("════════════════════════════════════════════════════════════════════════════")
        print("  🛡️  Grive한글가드 v\(ENGINE_VERSION) — AI 파이프라인 유니코드 위생 감사 (AI Audit)")
        print("════════════════════════════════════════════════════════════════════════════")
        print("  • 검사 항목 수          : \(totalFiles)개 (☁️ Dataless 건너뜀: \(skippedDataless)개)")
        print("  • NFD 파일명 오염       : \(nfdFilenames)건 (정규식 [가-힣]+ 우회 위험: \(regexBypassFilenames)건)")
        if totalNfdNameBytes > 0 {
            print("  • 파일명 UTF-8 바이트   : \(totalNfdNameBytes)B (NFD) ➔ \(totalNfcNameBytes)B (NFC) [+\(String(format: "%.1f", inflationPct))% 팽창]")
        }
        if scanContent {
            print("  • 본문 텍스트 검사      : \(textFilesScanned)개 파일 중 NFD 오염 \(nfdContentFiles)건 (조합용 자모 \(totalContentJamoCount)개)")
            print("  • NFKC 민감 파일        : \(nfkcSensitiveFiles)개 (ㅋㅋㅋ·수식 ² 포함 — 절대 NFKC 금지!)")
            if nfkcDamagedFiles > 0 {
                print("  • ⚠️ NFKC 역오염 의심   : \(nfkcDamagedFiles)개 (단독 조합용 초성 U+1100..U+1112 발견)")
            }
        }
        print("  • Git precomposeUnicode : \(gitPrecompose) \(gitPrecompose == "true" ? "(안전)" : "(⚠️ 'nfc_watcher config fix-git' 권장)")")
        print("────────────────────────────────────────────────────────────────────────────")
        if isClean {
            print("  ✅ AI 파이프라인 투입 준비 완료: NFD 오염 0건")
        } else {
            print("  ⚠️  위험 감지: NFD 파일명 \(nfdFilenames)건 / 본문 NFD \(nfdContentFiles)건")
            for f in findings.prefix(10) {
                let kind = f["kind"] as? String ?? ""
                let p = f["path"] as? String ?? ""
                print("     - [\(kind)] \(p)")
            }
            print("  💡 해결: 파일명은 'nfc_watcher scan <경로>', 본문은 'nfc_watcher normalize-text --in-place <경로>'")
        }
        print("════════════════════════════════════════════════════════════════════════════")
    }

    if strictMode && !isClean {
        exit(2)
    }
}

// MARK: - NEW Subcommand: Safe NFC-Only Text/RAG Purifier (normalize-text)

func runNormalizeTextCommand(args: [String]) {
    var inPlace = false
    var isDryRun = false
    var jsonOut = false
    var inputs = [String]()

    for arg in args {
        if arg == "--in-place" || arg == "-i" {
            inPlace = true
        } else if arg == "--dry-run" || arg == "-n" {
            isDryRun = true
        } else if arg == "--json" {
            jsonOut = true
        } else {
            inputs.append(arg)
        }
    }

    // Stdin -> Stdout streaming pipe mode ('-')
    if inputs.isEmpty || (inputs.count == 1 && inputs[0] == "-") {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        if let str = String(data: data, encoding: .utf8) {
            let nfc = toStrictNFC(str)
            FileHandle.standardOutput.write(Data(nfc.utf8))
        } else {
            FileHandle.standardOutput.write(data)
        }
        return
    }

    var filesToProcess = [String]()
    for raw in inputs {
        let p = (raw as NSString).expandingTildeInPath
        guard let st = posixLstat(p) else { continue }
        if (st.st_flags & UInt32(SF_DATALESS)) != 0 { continue }
        let modeType = st.st_mode & S_IFMT
        if modeType == S_IFDIR {
            let (entries, _) = collectPosixTree(rootPath: p)
            for e in entries where e.isRegularFile && !e.isSymlink && e.size > 0 && e.size <= maxTextAuditBytes {
                let ext = (e.name as NSString).pathExtension.lowercased()
                if textAuditExtensions.contains(ext) {
                    filesToProcess.append(e.fullPath)
                }
            }
        } else if modeType == S_IFREG {
            filesToProcess.append(p)
        }
    }

    var scanned = 0
    var modified = 0
    var jamoEliminated = 0
    var changedPaths = [String]()

    for filePath in filesToProcess {
        guard let rawData = try? Data(contentsOf: URL(fileURLWithPath: filePath)),
              !rawData.contains(0),
              let content = String(data: rawData, encoding: .utf8) else { continue }
        scanned += 1
        let nfc = toStrictNFC(content)
        if !content.utf8.elementsEqual(nfc.utf8) {
            let beforeJamo = containsHangulConjoiningJamo(content)
            let afterJamo = containsHangulConjoiningJamo(nfc)
            let delta = max(0, beforeJamo - afterJamo)
            jamoEliminated += delta
            modified += 1
            changedPaths.append(filePath)

            if inPlace && !isDryRun {
                let ns = filePath as NSString
                let parent = ns.deletingLastPathComponent
                let base = ns.lastPathComponent
                let candTxtTmp = ".__nfc_tmp_\(UUID().uuidString)_\(toStrictNFC(base))"
                let safeTxtTmp = candTxtTmp.utf8.count <= Int(NAME_MAX) ? candTxtTmp : ".__nfc_tmp_\(UUID().uuidString)"
                let tmpPath = "\(parent)/\(safeTxtTmp)"
                do {
                    try Data(nfc.utf8).write(to: URL(fileURLWithPath: tmpPath), options: [])
                    let rc = tmpPath.withCString { src in
                        filePath.withCString { dst in rename(src, dst) }
                    }
                    if rc == 0 {
                        AuditDatabase.shared.recordAudit(
                            sessionId: nil,
                            sourceType: "TEXT_NFC",
                            originalPath: filePath,
                            originalName: base,
                            targetPath: filePath,
                            targetName: "본문 NFC 정화 (자모 \(delta)개 결합)",
                            status: "SUCCESS",
                            errorReason: nil
                        )
                    } else {
                        _ = tmpPath.withCString { unlink($0) }
                    }
                } catch {
                    _ = tmpPath.withCString { unlink($0) }
                }
            } else if !inPlace && !isDryRun && !jsonOut && filesToProcess.count == 1 {
                FileHandle.standardOutput.write(Data(nfc.utf8))
                return
            }
        } else if !inPlace && !isDryRun && !jsonOut && filesToProcess.count == 1 {
            FileHandle.standardOutput.write(rawData)
            return
        }
    }

    if jsonOut {
        let res: [String: Any] = [
            "schema": "grive-hangul-guard.normalize-text.v2",
            "in_place": inPlace,
            "dry_run": isDryRun,
            "files_scanned": scanned,
            "files_needing_nfc": modified,
            "jamo_scalars_composed": jamoEliminated,
            "changed_paths": changedPaths
        ]
        if let d = try? JSONSerialization.data(withJSONObject: res, options: [.prettyPrinted, .sortedKeys]),
           let s = String(data: d, encoding: .utf8) {
            print(s)
        }
    } else {
        let modeStr = isDryRun ? "[미리보기]" : (inPlace ? "[원자적 정화 완료]" : "[진단 완료 — 적용하려면 --in-place]")
        print("✅ \(modeStr) 검사: \(scanned)개 | NFD 본문: \(modified)개 | 조합용 자모 결합: \(jamoEliminated)개 (NFKC 미사용 · 수식/호환자모 보존)")
    }
}

// MARK: - NEW Subcommand: Dual-Handle Ingress Manifest (manifest)

func runManifestCommand(args: [String]) {
    var targetDir = fm.currentDirectoryPath
    for arg in args {
        if arg != "--json" {
            targetDir = (arg as NSString).expandingTildeInPath
        }
    }
    let cleanRoot = targetDir.hasSuffix("/") && targetDir != "/" ? String(targetDir.dropLast()) : targetDir
    let (entries, skippedDataless) = collectPosixTree(rootPath: cleanRoot)

    var items = [[String: Any]]()
    var nfdCount = 0

    for entry in entries.reversed() {
        let relRaw = entry.fullPath.hasPrefix(cleanRoot + "/")
            ? String(entry.fullPath.dropFirst(cleanRoot.count + 1))
            : entry.name
        let relNfc = toStrictNFC(relRaw)
        let rawBytes = Array(relRaw.utf8)
        let nfcBytes = Array(relNfc.utf8)
        let isNfd = rawBytes != nfcBytes
        if isNfd { nfdCount += 1 }

        items.append([
            "canonical_nfc": relNfc,
            "raw_os_handle": relRaw,
            "canonical_nfc_hex": bytesToHex(nfcBytes),
            "raw_os_handle_hex": bytesToHex(rawBytes),
            "is_nfd_on_disk": isNfd,
            "is_directory": entry.isDirectory,
            "is_dataless": entry.isDataless,
            "inode": entry.inode,
            "sha256_canonical_path": sha256Hex(relNfc)
        ])
    }

    let manifest: [String: Any] = [
        "schema": "grive-hangul-guard.dual-handle-manifest.v2",
        "engine_version": ENGINE_VERSION,
        "root_path_nfc": toStrictNFC(cleanRoot),
        "total_entries": items.count,
        "nfd_entries_on_disk": nfdCount,
        "skipped_dataless": skippedDataless,
        "entries": items
    ]
    if let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]),
       let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

// MARK: - NEW Subcommand: Ground-Truth POSIX Self-Test (self-test)

func runSelfTestCommand(args: [String]) {
    var jsonOut = false
    var customDir: String? = nil
    var idx = 0
    while idx < args.count {
        if args[idx] == "--json" {
            jsonOut = true
        } else if args[idx] == "--dir" && idx + 1 < args.count {
            customDir = (args[idx + 1] as NSString).expandingTildeInPath
            idx += 1
        }
        idx += 1
    }

    let baseDir = customDir ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("grive_selftest_\(UUID().uuidString.prefix(8))")
    let ownsDir = (customDir == nil)
    if ownsDir {
        try? fm.createDirectory(atPath: baseDir, withIntermediateDirectories: true)
    }
    defer {
        if ownsDir {
            try? fm.removeItem(atPath: baseDir)
        }
    }

    // Check 1: Create genuine NFD file via POSIX open() bypassing Cocoa URL
    let targetNfcName = "한글가드_POSIX_자가진단_\(UUID().uuidString.prefix(6)).txt"
    let targetNfdName = (targetNfcName as NSString).decomposedStringWithCanonicalMapping
    let nfdPath = "\(baseDir)/\(targetNfdName)"
    let nfcPath = "\(baseDir)/\(targetNfcName)"

    var diskCreatedAsNfd = false
    var apfsExistsIllusionDetected = false
    var diskNormalizedToNfc = false

    let fd = nfdPath.withCString { open($0, O_CREAT | O_WRONLY | O_TRUNC, 0o644) }
    if fd >= 0 {
        let payload = "GriveHangulGuard v2 POSIX self-test"
        _ = payload.withCString { write(fd, $0, strlen($0)) }
        close(fd)

        if let beforeEntry = resolveExactDiskEntry(forPath: nfdPath) {
            diskCreatedAsNfd = beforeEntry.utf8Bytes == Array(targetNfdName.utf8)
            // Demonstrate APFS illusion: exists(nfcPath) is TRUE even while raw readdir() is NFD!
            apfsExistsIllusionDetected = (posixLstat(nfcPath) != nil) && diskCreatedAsNfd
        }

        let res = safeRenameToNFCWithResult(path: nfdPath, sessionId: nil, sourceType: "SELF_TEST")
        if case .success = res, let afterEntry = resolveExactDiskEntry(forPath: nfcPath) {
            diskNormalizedToNfc = afterEntry.utf8Bytes == Array(targetNfcName.utf8)
        }
        _ = nfcPath.withCString { unlink($0) }
        _ = nfdPath.withCString { unlink($0) }
    }

    // Check 2: Strict NFC-Only Invariant (NFKC Trap Immunity)
    let compatInput = "ㅋㅋㅋ"
    let compatNfc = toStrictNFC(compatInput)
    let compatPreserved = compatNfc.unicodeScalars.map { $0.value } == [0x314B, 0x314B, 0x314B]

    let mathInput = "E = mc² ①"
    let mathPreserved = toStrictNFC(mathInput) == mathInput

    let passed = diskCreatedAsNfd && diskNormalizedToNfc && compatPreserved && mathPreserved

    let out: [String: Any] = [
        "schema": "grive-hangul-guard.self-test.v2",
        "engine_version": ENGINE_VERSION,
        "passed": passed,
        "checks": [
            "posix_created_raw_nfd": diskCreatedAsNfd,
            "apfs_lookup_illusion_observed": apfsExistsIllusionDetected,
            "posix_readdir_verified_nfc": diskNormalizedToNfc,
            "nfkc_trap_compat_jamo_preserved": compatPreserved,
            "nfkc_trap_math_symbol_preserved": mathPreserved
        ]
    ]

    if jsonOut {
        if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]),
           let s = String(data: d, encoding: .utf8) {
            print(s)
        }
    } else {
        print("════════════════════════════════════════════════════════════════════════════")
        print("  🧪 Grive한글가드 v\(ENGINE_VERSION) POSIX Ground-Truth 자가 진단")
        print("════════════════════════════════════════════════════════════════════════════")
        print("  • POSIX NFD 생성 확인 (readdir)       : \(diskCreatedAsNfd ? "✅ PASS" : "❌ FAIL")")
        print("  • APFS exists(NFC) 착시 검증          : \(apfsExistsIllusionDetected ? "✅ 탐지됨 (readdir 검증 필수)" : "ℹ️  정규화 민감 볼륨")")
        print("  • 2-Step Swap 후 POSIX NFC 바이트 실측: \(diskNormalizedToNfc ? "✅ PASS" : "❌ FAIL")")
        print("  • NFKC 함정 면역 ('ㅋㅋㅋ' U+314B 보존): \(compatPreserved ? "✅ PASS" : "❌ FAIL")")
        print("  • 수식·원문자 보존 ('E = mc² ①')       : \(mathPreserved ? "✅ PASS" : "❌ FAIL")")
        print("════════════════════════════════════════════════════════════════════════════")
    }

    if !passed {
        exit(1)
    }
}

// MARK: - Subcommand: History & Failures (Audit CLI)

func runHistoryCommand() {
    print("════════════════════════════════════════════════════════════════════════════")
    print("  📋 Grive한글가드 최근 스캔 세션 이력 (Local DB)")
    print("  경로: \(dbFileURL.path)")
    print("════════════════════════════════════════════════════════════════════════════")

    let sessions = AuditDatabase.shared.getRecentSessions(limit: 15)
    if sessions.isEmpty {
        print("  아직 저장된 스캔 세션이 없습니다.")
        return
    }

    print(String(format: "%-10@ %-20@ %-6@ %-6@ %-6@ %-8@ %-30@", "세션ID", "일시", "검사", "성공", "실패", "소요", "대상 경로"))
    print("────────────────────────────────────────────────────────────────────────────")
    for s in sessions {
        let sid = String((s["session_id"] as? String ?? "-").prefix(8))
        let time = String((s["start_time"] as? String ?? "-").prefix(19)).replacingOccurrences(of: "T", with: " ")
        let scanned = s["total_scanned"] as? Int ?? 0
        let converted = s["total_converted"] as? Int ?? 0
        let failed = s["total_failed"] as? Int ?? 0
        let dur = String(format: "%.1fs", s["duration_sec"] as? Double ?? 0.0)
        let target = s["target_path"] as? String ?? ""
        let dry = (s["is_dry_run"] as? Bool ?? false) ? " [미리보기]" : ""
        print(String(format: "%-10@ %-20@ %-6d %-6d %-6d %-8@ %-30@", sid, time, scanned, converted, failed, dur, "\(target)\(dry)"))
    }

    let stats = AuditDatabase.shared.getOverallStats()
    print("════════════════════════════════════════════════════════════════════════════")
    print("  📊 누적 수복 총계: ✅ 성공 \(stats.totalConverted)건 | ❌ 실패 \(stats.totalFailed)건")
    print("════════════════════════════════════════════════════════════════════════════\n")
}

func runFailuresCommand() {
    print("════════════════════════════════════════════════════════════════════════════")
    print("  ❌ Grive한글가드 수복 실패 및 미수복 상세 장부 (최근 50건)")
    print("  경로: \(dbFileURL.path)")
    print("════════════════════════════════════════════════════════════════════════════")

    let failures = AuditDatabase.shared.getFailures(limit: 50)
    if failures.isEmpty {
        print("  🎉 실패 또는 권한 부족으로 미수복된 파일이 없습니다! (전체 무결성 확보)")
        return
    }

    for f in failures {
        let id = f["id"] as? Int ?? 0
        let time = f["timestamp"] as? String ?? ""
        let path = f["original_path"] as? String ?? ""
        let reason = f["error_reason"] as? String ?? "알 수 없음"
        print("  [#\(id)] \(time)")
        print("    📂 파일: \(path)")
        print("    ⚠️  사유: \(reason)")
        print("  ────────────────────────────────────────────────────────────────────────")
    }
    print("  총 \(failures.count)건의 실패 항목이 조회되었습니다.\n")
}

// MARK: - Subcommand: Zip (Windows & AI-Clean Compressor)

func getUniqueZipPath(basePath: String) -> String {
    if posixLstat(basePath) == nil { return basePath }
    let ns = basePath as NSString
    let parent = ns.deletingLastPathComponent
    let stem = (ns.lastPathComponent as NSString).deletingPathExtension
    var counter = 1
    while true {
        let candidate = "\(parent)/\(stem) (\(counter)).zip"
        if posixLstat(candidate) == nil { return candidate }
        counter += 1
    }
}

func cleanJunkFiles(at rootPath: String) {
    var stack = [rootPath]
    while let dir = stack.popLast() {
        for entry in readRawDirectoryEntries(dirPath: dir) {
            if entry.isDataless { continue }
            if entry.name == ".DS_Store" || entry.name.hasPrefix("._") {
                _ = entry.fullPath.withCString { unlink($0) }
            } else if entry.isDirectory && !entry.isSymlink {
                stack.append(entry.fullPath)
            }
        }
    }
}

func runZipCommand(args: [String]) {
    guard !args.isEmpty else {
        showNotification(title: "압축 실패", subtitle: "선택된 파일이나 폴더가 없습니다.")
        exit(1)
    }

    let validPaths = args
        .map { ($0 as NSString).expandingTildeInPath }
        .filter { posixLstat($0) != nil }
        .filter { ($0 as NSString).lastPathComponent != ".DS_Store" }

    guard !validPaths.isEmpty else {
        showNotification(title: "압축 실패", subtitle: "유효한 파일이 없습니다.")
        exit(1)
    }

    // 1. Pre-normalize all targets to NFC & strip OS junk (.DS_Store, ._*)
    var normalizedPaths = [String]()
    for path in validPaths {
        guard let st = posixLstat(path) else { continue }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        if isDir {
            cleanJunkFiles(at: path)
            sweepDirectory(rootPath: path)
        }
        let res = safeRenameToNFCWithResult(path: path, sessionId: nil, sourceType: "WINZIP")
        if case .success(_, let targetPath) = res {
            normalizedPaths.append(targetPath)
        } else {
            normalizedPaths.append(path)
        }
    }

    let firstItem = normalizedPaths[0] as NSString
    let parentDir = firstItem.deletingLastPathComponent
    let zipName: String
    if normalizedPaths.count == 1 {
        zipName = "\(toStrictNFC(firstItem.lastPathComponent)).zip"
    } else {
        let pName = toStrictNFC((parentDir as NSString).lastPathComponent)
        zipName = "\(pName)_윈도우호환.zip"
    }

    let outputZipPath = getUniqueZipPath(basePath: "\(parentDir)/\(zipName)")

    // 2. Use native /usr/bin/ditto with --norsrc
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    var dittoArgs = ["-c", "-k", "--norsrc"]
    dittoArgs.append(contentsOf: normalizedPaths)
    dittoArgs.append(outputZipPath)
    task.arguments = dittoArgs

    do {
        try task.run()
        task.waitUntilExit()

        if task.terminationStatus == 0 {
            // 3. Structural ZIP rewrite: enforce NFC entry names + 0x0800 UTF-8 flag + strip junk
            let summary = rewriteZipToCleanNFC(zipPath: outputZipPath)
            let outName = (outputZipPath as NSString).lastPathComponent
            AuditDatabase.shared.recordAudit(
                sessionId: nil,
                sourceType: "WINZIP",
                originalPath: outputZipPath,
                originalName: outName,
                targetPath: outputZipPath,
                targetName: "클린 ZIP 생성 (UTF-8 \(summary.flagsPatched)건 · NFC \(summary.filenamesNormalized)건 · 찌꺼기 -\(summary.junkRemoved)건)",
                status: "SUCCESS",
                errorReason: nil
            )

            showNotification(
                title: "윈도우·AI 호환 압축 완료",
                subtitle: outName,
                message: "NFC 엔트리 + 0x0800 헤더 및 .DS_Store 제거 완료"
            )
            log("Clean NFC ZIP created: \(outputZipPath) (flags=\(summary.flagsPatched), nfc=\(summary.filenamesNormalized), junk=-\(summary.junkRemoved))")
        } else {
            showNotification(title: "압축 실패", subtitle: "오류 코드 \(task.terminationStatus)")
            exit(Int32(task.terminationStatus))
        }
    } catch {
        showNotification(title: "압축 오류", subtitle: error.localizedDescription)
        exit(1)
    }
}

// MARK: - Configuration & Auto-Clean ZIP Options

struct WatcherConfig {
    var watchPaths: [String]
    var autoCleanZip: Bool
}

func defaultWatchPaths() -> [String] {
    return [
        cleanHomePath,
        homeCloudStoragePath,
        homeMobileDocsPath
    ].filter { posixLstat($0) != nil }
}

func homeFSEventsExclusionPaths() -> [String] {
    // Kernel fseventsd supports up to 8 exclusion directories per stream (FSEvents.h:1424).
    // Excluding ~/Library and top high-churn dot-caches eliminates background wakeups;
    // ~/Library/CloudStorage is monitored via its own dedicated FSEventStream.
    let candidates = [
        homeLibraryPath,
        "\(cleanHomePath)/.cache",
        "\(cleanHomePath)/.local",
        "\(cleanHomePath)/.config",
        "\(cleanHomePath)/.codex",
        "\(cleanHomePath)/.claude",
        "\(cleanHomePath)/.cargo",
        "\(cleanHomePath)/VM"
    ]
    return Array(candidates.prefix(8))
}

func loadConfig() -> WatcherConfig {
    let defaults = defaultWatchPaths()
    guard fm.fileExists(atPath: configFileURL.path),
          let data = try? Data(contentsOf: configFileURL),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return WatcherConfig(watchPaths: defaults, autoCleanZip: true)
    }

    var validPaths = defaults
    if let customPaths = json["watch_paths"] as? [String] {
        let valid = customPaths
            .map { NSString(string: $0).expandingTildeInPath as String }
            .filter { posixLstat($0) != nil }
        if !valid.isEmpty { validPaths = valid }
    }

    let autoCleanZip = (json["auto_clean_zip"] as? Bool) ?? true
    return WatcherConfig(watchPaths: validPaths, autoCleanZip: autoCleanZip)
}

func saveConfig(_ config: WatcherConfig) {
    let dict: [String: Any] = [
        "watch_paths": config.watchPaths,
        "log_file": logFileURL.path,
        "auto_clean_zip": config.autoCleanZip
    ]
    if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]) {
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        try? data.write(to: configFileURL)
    }
}

func isAutoCleanZipEnabled() -> Bool {
    return loadConfig().autoCleanZip
}

func setAutoCleanZip(enabled: Bool) {
    var current = loadConfig()
    current.autoCleanZip = enabled
    saveConfig(current)
    log("Configuration updated: auto_clean_zip = \(enabled)")
}

func loadMonitoredPaths() -> [String] {
    return loadConfig().watchPaths
}

func autoProcessZip(path: String) {
    var currentPath = path
    if let diskEntry = resolveExactDiskEntry(forPath: path) {
        if diskEntry.isDataless { return }
        currentPath = diskEntry.fullPath
        if isDecomposed(diskEntry.name) {
            let res = safeRenameToNFCWithResult(path: currentPath, sessionId: nil, sourceType: "ZIP_WATCHER")
            if case .success(_, let targetPath) = res {
                currentPath = targetPath
            }
        }
    }

    guard isAutoCleanZipEnabled() else { return }
    guard posixLstat(currentPath) != nil else { return }

    if !isFileReady(path: currentPath) {
        let name = (currentPath as NSString).lastPathComponent
        log("ZIP file still being written, retry after delay: \(name)")
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) {
            autoProcessZip(path: currentPath)
        }
        return
    }

    let summary = rewriteZipToCleanNFC(zipPath: currentPath, maxBytes: maxAutoZipRewriteBytes)
    if summary.disposition == .skippedTooLarge {
        log("Skipped background Auto-Clean ZIP on large archive (>512MB): \((currentPath as NSString).lastPathComponent)")
        return
    }
    if summary.modified {
        let zipName = (currentPath as NSString).lastPathComponent
        log("Auto-Cleaned ZIP '\(zipName)': flags=\(summary.flagsPatched), nfcNames=\(summary.filenamesNormalized), junkRemoved=\(summary.junkRemoved)")
        AuditDatabase.shared.recordAudit(
            sessionId: nil,
            sourceType: "ZIP_WATCHER",
            originalPath: currentPath,
            originalName: zipName,
            targetPath: currentPath,
            targetName: "UTF-8(0x0800) \(summary.flagsPatched)건 · NFC \(summary.filenamesNormalized)건 · 찌꺼기 -\(summary.junkRemoved)건",
            status: "SUCCESS",
            errorReason: nil
        )
        showNotification(
            title: "압축 파일 자동 수복 완료",
            subtitle: zipName,
            message: "NFC 파일명 \(summary.filenamesNormalized)건 · UTF-8 헤더 \(summary.flagsPatched)건 · 찌꺼기 \(summary.junkRemoved)건 제거"
        )
    }
}

// MARK: - Subcommand: Daemon (FSEvents Watcher)

let mustScanSweepQueue = DispatchQueue(label: "com.grive.hangulguard.sweep", qos: .background)
let sweepStateLock = NSLock()
var activeSweepRoots = Set<String>()
var lastSweepByRoot = [String: Date]()
let mustScanSweepCooldownSeconds: TimeInterval = 60

private func scheduleMustScanSweepIfNeeded(for path: String) {
    let key = stripTrailingSlash(path)
    let now = Date()
    sweepStateLock.lock()
    if activeSweepRoots.contains(key) {
        sweepStateLock.unlock()
        return
    }
    if let last = lastSweepByRoot[key], now.timeIntervalSince(last) < mustScanSweepCooldownSeconds {
        sweepStateLock.unlock()
        return
    }
    if lastSweepByRoot.count > 1024 {
        lastSweepByRoot = lastSweepByRoot.filter { now.timeIntervalSince($0.value) < mustScanSweepCooldownSeconds }
    }
    activeSweepRoots.insert(key)
    sweepStateLock.unlock()

    log("FSEvents buffer overflow flag received, triggering POSIX sweep: \(path)")
    mustScanSweepQueue.async {
        _ = sweepDirectory(rootPath: path)
        sweepStateLock.lock()
        activeSweepRoots.remove(key)
        lastSweepByRoot[key] = Date()
        sweepStateLock.unlock()
    }
}

let eventCallback: FSEventStreamCallback = { (streamRef, clientCallBackInfo, numEvents, eventPaths, eventFlags, eventIds) in
    let paths = unsafeBitCast(eventPaths, to: NSArray.self) as! [String]
    let flags = UnsafeBufferPointer(start: eventFlags, count: numEvents)

    for i in 0..<numEvents {
        let path = paths[i]
        let flag = flags[i]

        let mustScan = (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)) != 0
        if mustScan {
            if isProtectedOSBoundary(path) { continue }
            scheduleMustScanSweepIfNeeded(for: path)
            continue
        }

        // UAX #15 Zero-Allocation ASCII Fast-Reject:
        // Pure ASCII filenames (< 0x80) are fixed points of NFC & NFD; skip immediately unless .zip!
        let lastSlash = path.utf8.lastIndex(of: 0x2F)
        let baseStart = lastSlash.map { path.utf8.index(after: $0) } ?? path.utf8.startIndex
        let baseUtf8 = path.utf8[baseStart...]
        let hasNonAscii = baseUtf8.contains { $0 >= 0x80 }
        let isZipSuffix: Bool = {
            guard baseUtf8.count >= 4 else { return false }
            let tail = Array(baseUtf8.suffix(4))
            return tail[0] == 0x2E
                && (tail[1] == 0x7A || tail[1] == 0x5A)
                && (tail[2] == 0x69 || tail[2] == 0x49)
                && (tail[3] == 0x70 || tail[3] == 0x50)
        }()
        if !hasNonAscii && !isZipSuffix {
            continue
        }

        if shouldIgnore(path: path) { continue }

        let isCreateOrRename = (flag & FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemCreated |
            kFSEventStreamEventFlagItemRenamed
        )) != 0

        let name = (path as NSString).lastPathComponent

        if isZipSuffix {
            if isCreateOrRename || isDecomposed(name) {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) {
                    autoProcessZip(path: path)
                }
            }
        } else if isCreateOrRename && isDecomposed(name) {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.08) {
                safeRenameToNFC(path: path)
            }
        }
    }
}

var activeFSEventStreams = [FSEventStreamRef]()
var homeRootDirFd: Int32 = -1
var homeRootDispatchSource: DispatchSourceFileSystemObject?
var trackedHomeSubdirs = Set<String>()

func collectWatchableHomeSubdirectories() -> [String] {
    var dirs = [String]()
    for entry in readRawDirectoryEntries(dirPath: cleanHomePath) {
        if entry.name.hasPrefix(".") || entry.isSymlink || entry.isDataless || !entry.isDirectory {
            continue
        }
        if isProtectedOSBoundary(entry.fullPath) || shouldIgnoreEntryName(entry.name, isDirectory: true) {
            continue
        }
        dirs.append(entry.fullPath)
    }
    dirs.sort()
    return dirs
}

func stopAllActiveStreams() {
    for stream in activeFSEventStreams {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
    activeFSEventStreams.removeAll()
}

func createAndStartStream(
    paths: [String],
    exclusions: [String],
    queue: DispatchQueue
) -> FSEventStreamRef? {
    guard !paths.isEmpty else { return nil }
    var context = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
    let streamFlags = UInt32(
        kFSEventStreamCreateFlagUseCFTypes |
        kFSEventStreamCreateFlagFileEvents
    )
    guard let stream = FSEventStreamCreate(
        kCFAllocatorDefault,
        eventCallback,
        &context,
        paths as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        0.25,
        streamFlags
    ) else {
        return nil
    }
    if !exclusions.isEmpty {
        _ = FSEventStreamSetExclusionPaths(stream, exclusions as CFArray)
    }
    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else {
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        return nil
    }
    return stream
}

func inspectTopLevelHomeAndRebindIfNeeded(otherRoots: [String], queue: DispatchQueue) {
    // 1. Normalize any top-level non-hidden NFD files/folders created directly in $HOME
    for entry in readRawDirectoryEntries(dirPath: cleanHomePath) {
        if entry.name.hasPrefix(".") || entry.isSymlink || entry.isDataless { continue }
        if isProtectedOSBoundary(entry.fullPath) || shouldIgnoreEntryName(entry.name, isDirectory: entry.isDirectory) {
            continue
        }
        let ext = (entry.name as NSString).pathExtension.lowercased()
        if ext == "zip" {
            if isDecomposed(entry.name) {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) {
                    autoProcessZip(path: entry.fullPath)
                }
            }
        } else if isDecomposed(entry.name) {
            _ = safeRenameToNFC(path: entry.fullPath)
        }
    }

    // 2. If a new top-level user directory appeared (or was renamed to NFC), rebind FSEventStream cleanly
    let currentSubdirs = collectWatchableHomeSubdirectories()
    let currentSet = Set(currentSubdirs)
    if currentSet != trackedHomeSubdirs {
        let addedDirs = currentSet.subtracting(trackedHomeSubdirs)
        trackedHomeSubdirs = currentSet
        stopAllActiveStreams()
        let combined = currentSubdirs + otherRoots
        if !combined.isEmpty {
            if let s = createAndStartStream(paths: combined, exclusions: [], queue: queue) {
                activeFSEventStreams.append(s)
                log("Rebound FSEventStream (\(currentSubdirs.count) $HOME user dirs + \(otherRoots.count) extra roots).")
            }
        }
        if !addedDirs.isEmpty {
            DispatchQueue.global(qos: .userInitiated).async {
                for d in addedDirs {
                    sweepDirectory(rootPath: d)
                }
            }
        }
    }
}

func runDaemonCommand() {
    // Use utility disk I/O policy so background FSEvents normalization never starves fileproviderd
    _ = setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_PROCESS, IOPOL_UTILITY)

    let pathsToWatch = loadMonitoredPaths()
    guard !pathsToWatch.isEmpty else {
        log("No valid paths to monitor. Exiting.")
        exit(1)
    }

    log("GriveHangulGuard Native Swift Engine v\(ENGINE_VERSION) starting (daemon mode).")
    log("Monitored paths: \(pathsToWatch)")
    log("Audit database active: \(dbFileURL.path)")

    let queue = DispatchQueue(label: "com.grive.hangulguard.fsevents", qos: .userInitiated)
    let watchesHome = pathsToWatch.contains { stripTrailingSlash($0) == cleanHomePath }
    let otherRoots = pathsToWatch.filter { stripTrailingSlash($0) != cleanHomePath }

    if watchesHome {
        // Kernel-isolated $HOME partitioning: watch only non-hidden, non-protected user directories in FSEvents
        // so ~/Library and 25+ $HOME/.* runtime caches (.gemini, .cache, .codex, .claude, etc.) emit ZERO kernel events!
        let homeSubdirs = collectWatchableHomeSubdirectories()
        trackedHomeSubdirs = Set(homeSubdirs)
        let combined = homeSubdirs + otherRoots
        if !combined.isEmpty {
            guard let s = createAndStartStream(paths: combined, exclusions: [], queue: queue) else {
                log("Failed to create/start partitioned FSEventStream.")
                exit(1)
            }
            activeFSEventStreams.append(s)
        }
        log("Kernel-isolated FSEventStream bound (\(homeSubdirs.count) $HOME user dirs + \(otherRoots.count) extra roots; 0 dot/Library noise).")

        // Watch $HOME root vnode via kqueue (O_EVTONLY) for direct top-level files ($HOME/파일.txt) and new folders ($HOME/새폴더)
        homeRootDirFd = cleanHomePath.withCString { open($0, O_EVTONLY) }
        if homeRootDirFd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: homeRootDirFd,
                eventMask: [.write, .rename, .extend],
                queue: queue
            )
            src.setEventHandler {
                inspectTopLevelHomeAndRebindIfNeeded(otherRoots: otherRoots, queue: queue)
            }
            let fdToClose = homeRootDirFd
            src.setCancelHandler {
                close(fdToClose)
            }
            src.resume()
            homeRootDispatchSource = src
            inspectTopLevelHomeAndRebindIfNeeded(otherRoots: otherRoots, queue: queue)
        }
    } else if !otherRoots.isEmpty {
        guard let s = createAndStartStream(paths: otherRoots, exclusions: [], queue: queue) else {
            log("Failed to create/start auxiliary FSEventStream.")
            exit(1)
        }
        activeFSEventStreams.append(s)
    }

    log("FSEventStream(s) successfully bound immediately.")
    writeDaemonHealthSnapshot(monitoredPaths: pathsToWatch)
    let customNarrowTargets = pathsToWatch
        .map { stripTrailingSlash($0) }
        .filter { $0 != cleanHomePath && $0 != homeCloudStoragePath && $0 != homeMobileDocsPath }
    if !customNarrowTargets.isEmpty {
        DispatchQueue.global(qos: .utility).async {
            for path in customNarrowTargets {
                sweepDirectory(rootPath: path)
            }
            log("Initial custom-path POSIX sweep completed (\(customNarrowTargets.count) roots).")
        }
    }
    dispatchMain()
}

// MARK: - Subcommand: Config

func runConfigCommand(args: [String]) {
    if args.isEmpty {
        let config = loadConfig()
        let gitStatus = queryGitPrecomposeUnicode()
        print("════════════════════════════════════════════════════════════════════════════")
        print("  ⚙️ Grive한글가드 v\(ENGINE_VERSION) 시스템 설정 (watcher_config.json)")
        print("  경로: \(configFileURL.path)")
        print("════════════════════════════════════════════════════════════════════════════")
        print("  • 실시간 감시 경로: \(config.watchPaths)")
        print("  • 압축 시 무조건 적용 (Auto-Clean ZIP): \(config.autoCleanZip ? "활성화 (ON)" : "비활성화 (OFF)")")
        print("  • Git core.precomposeUnicode: \(gitStatus)")
        print("  • 로그 파일: \(logFileURL.path)")
        print("  • 감사 DB: \(dbFileURL.path)")
        print("════════════════════════════════════════════════════════════════════════════\n")
        return
    }

    if args[0] == "fix-git" {
        if let gitBin = resolveSafeGitExecutable() {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: gitBin)
            task.arguments = ["config", "--global", "core.precomposeUnicode", "true"]
            do {
                try task.run()
                task.waitUntilExit()
                if task.terminationStatus == 0 {
                    print("✔ Git 전역 설정 완료: core.precomposeUnicode = true")
                    return
                }
            } catch {}
        } else if writePureSwiftGitCoreDefaults(homePath: cleanHomePath) {
            print("✔ Git(CLT 미설치 환경) ~/.gitconfig 사전 설정 완료: core.precomposeUnicode = true")
            return
        }
        print("❌ Git 설정 실패")
        exit(1)
    }

    if args[0] == "reset-default" || args[0] == "--reset-default" {
        var cfg = loadConfig()
        cfg.watchPaths = defaultWatchPaths()
        saveConfig(cfg)
        print("✔ 전체 사용자 영역 기본 감시 경로 적용 완료: \(cfg.watchPaths)")
        return
    }

    if args[0] == "add-path" && args.count >= 2 {
        let newPath = (args[1] as NSString).expandingTildeInPath
        guard posixLstat(newPath) != nil else {
            print("❌ 존재하지 않는 경로입니다: \(newPath)")
            exit(1)
        }
        var cfg = loadConfig()
        if !cfg.watchPaths.contains(newPath) {
            cfg.watchPaths.append(newPath)
            saveConfig(cfg)
        }
        print("✔ 감시 경로 추가 완료: \(newPath)")
        return
    }

    if args[0] == "remove-path" && args.count >= 2 {
        let rmPath = (args[1] as NSString).expandingTildeInPath
        var cfg = loadConfig()
        cfg.watchPaths.removeAll { $0 == rmPath }
        if cfg.watchPaths.isEmpty { cfg.watchPaths = defaultWatchPaths() }
        saveConfig(cfg)
        print("✔ 감시 경로 제거 완료: \(rmPath)")
        return
    }

    if args[0] == "set" || args[0] == "--set" {
        if args.count >= 3 && args[1] == "auto_clean_zip" {
            let val = args[2].lowercased()
            let enabled = (val == "true" || val == "on" || val == "1" || val == "yes")
            setAutoCleanZip(enabled: enabled)
            print("✔ 설정 저장 완료: auto_clean_zip = \(enabled)")
            return
        }
    }

    if args[0] == "--auto-clean-zip" || args[0] == "auto_clean_zip" {
        if args.count >= 2 {
            let val = args[1].lowercased()
            let enabled = (val == "true" || val == "on" || val == "1" || val == "yes")
            setAutoCleanZip(enabled: enabled)
            print("✔ 설정 저장 완료: auto_clean_zip = \(enabled)")
            return
        } else {
            print("현재 auto_clean_zip: \(isAutoCleanZipEnabled())")
            return
        }
    }

    print("사용법: nfc_watcher config [reset-default | set auto_clean_zip true|false | add-path <dir> | remove-path <dir> | fix-git]")
}

// MARK: - Subcommands: TCC Permissions Probe & Post-Install Auto-Bootstrap

func probeDirAccessState(_ path: String) -> String {
    guard posixLstat(path) != nil else { return "not_present" }
    if let dir = path.withCString({ opendir($0) }) {
        closedir(dir)
        return "granted"
    }
    let code = errno
    if code == EPERM || code == EACCES {
        return "denied"
    }
    return "error_\(code)"
}

func probeFullDiskAccessState() -> (granted: Bool, sentinel: String) {
    let dirSentinels = [
        "\(homeLibraryPath)/Safari",
        "\(homeLibraryPath)/Mail",
        "\(homeLibraryPath)/Messages"
    ]
    var checkedAny = false
    var firstDenied = ""

    for s in dirSentinels {
        guard posixLstat(s) != nil else { continue }
        checkedAny = true
        let st = probeDirAccessState(s)
        if st == "granted" {
            return (true, s)
        }
        if firstDenied.isEmpty { firstDenied = s }
    }

    if !isCustomHomeOverride {
        let sysTcc = "/Library/Application Support/com.apple.TCC/TCC.db"
        if posixLstat(sysTcc) != nil {
            checkedAny = true
            let fd = sysTcc.withCString { open($0, O_RDONLY) }
            if fd >= 0 {
                close(fd)
                return (true, sysTcc)
            }
            if firstDenied.isEmpty { firstDenied = sysTcc }
        }
    }

    if checkedAny {
        return (false, firstDenied)
    }

    // Fallback when sentinels do not exist on disk (e.g., fresh account or isolated sandbox)
    let userFolders = [
        "\(cleanHomePath)/Desktop",
        "\(cleanHomePath)/Documents",
        "\(cleanHomePath)/Downloads",
        homeCloudStoragePath
    ]
    for f in userFolders {
        if probeDirAccessState(f) == "denied" {
            return (false, f)
        }
    }
    return (true, "user_folders_fallback")
}

func probeProtectedFoldersAccess() -> [String: String] {
    return [
        "desktop": probeDirAccessState("\(cleanHomePath)/Desktop"),
        "documents": probeDirAccessState("\(cleanHomePath)/Documents"),
        "downloads": probeDirAccessState("\(cleanHomePath)/Downloads"),
        "cloud_storage": probeDirAccessState(homeCloudStoragePath),
        "icloud_drive": probeDirAccessState(homeICloudDocsPath)
    ]
}

func writeDaemonHealthSnapshot(monitoredPaths: [String]) {
    let fda = probeFullDiskAccessState()
    let folders = probeProtectedFoldersAccess()
    let allAccessible = !folders.values.contains("denied")
    let payload: [String: Any] = [
        "schema": "grive-hangul-guard.daemon-health.v2",
        "daemon_pid": Int(getpid()),
        "engine_version": ENGINE_VERSION,
        "fda_granted": fda.granted,
        "fda_sentinel": fda.sentinel,
        "folders": folders,
        "all_user_folders_accessible": allAccessible,
        "monitored_paths": monitoredPaths,
        "checked_at": isoNow()
    ]
    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        try? data.write(to: daemonHealthFileURL)
    }
}

func queryLaunchctlDaemonPID() -> Int32? {
    if isCustomHomeOverride { return nil }
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    task.arguments = ["list"]
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    do {
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if let out = String(data: data, encoding: .utf8) {
            for line in out.split(separator: "\n") {
                if line.contains(launchAgentLabel) {
                    let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                    if let first = cols.first, first != "-", let pid = Int32(first), pid > 0 {
                        return pid
                    }
                }
            }
        }
    } catch {}
    return nil
}

func checkZshrcCombiningChars() -> Bool {
    let zshrcPath = "\(cleanHomePath)/.zshrc"
    guard let txt = try? String(contentsOfFile: zshrcPath, encoding: .utf8) else { return false }
    return txt.contains("COMBINING_CHARS")
}

func queryGitPrecomposeForCurrentHome() -> String {
    if let gitBin = resolveSafeGitExecutable() {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: gitBin)
        task.arguments = ["config", "--global", "--get", "core.precomposeUnicode"]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = cleanHomePath
        task.environment = env
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            if let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !out.isEmpty {
                return out
            }
        } catch {}
        return readPureSwiftGitPrecompose(homePath: cleanHomePath) ?? "unset"
    }
    return readPureSwiftGitPrecompose(homePath: cleanHomePath) ?? "git_not_installed"
}

func collectPermissionsAndBootstrapSnapshot() -> [String: Any] {
    let fda = probeFullDiskAccessState()
    let folders = probeProtectedFoldersAccess()
    let allFoldersOk = !folders.values.contains("denied")
    let livePid = queryLaunchctlDaemonPID()
    let daemonRunning = (livePid != nil)

    var daemonHealth = [String: Any]()
    var daemonFdaGranted = fda.granted
    if fm.fileExists(atPath: daemonHealthFileURL.path),
       let data = try? Data(contentsOf: daemonHealthFileURL),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        daemonHealth = json
        if daemonRunning, let dFda = json["fda_granted"] as? Bool {
            daemonFdaGranted = dFda
        }
    }

    var bootstrapDict = [String: Any]()
    var isBootstrapped = false
    if fm.fileExists(atPath: bootstrapStateFileURL.path),
       let data = try? Data(contentsOf: bootstrapStateFileURL),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        bootstrapDict = json
        isBootstrapped = (json["initial_scan_completed"] as? Bool) ?? true
    }

    let targetBin = "\(cleanHomePath)/.local/bin/finder-tools/nfc_watcher"
    let binaryInstalled = fm.isExecutableFile(atPath: targetBin)

    return [
        "schema": "grive-hangul-guard.permissions.v2",
        "engine_version": ENGINE_VERSION,
        "timestamp": isoNow(),
        "caller_fda_granted": fda.granted,
        "caller_fda_sentinel": fda.sentinel,
        "daemon_fda_granted": daemonFdaGranted,
        "folders": folders,
        "all_user_folders_accessible": allFoldersOk,
        "binary_installed": binaryInstalled,
        "daemon_running": daemonRunning,
        "daemon_pid": Int(livePid ?? 0),
        "daemon_health": daemonHealth,
        "bootstrapped": isBootstrapped,
        "bootstrap_state": bootstrapDict,
        "git_core_precompose_unicode": queryGitPrecomposeForCurrentHome(),
        "zshrc_combining_chars": checkZshrcCombiningChars(),
        "watch_paths": loadMonitoredPaths()
    ]
}

func runCheckPermissionsCommand(args: [String]) {
    let jsonOut = args.contains("--json")
    let snap = collectPermissionsAndBootstrapSnapshot()
    if jsonOut {
        if let data = try? JSONSerialization.data(withJSONObject: snap, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            print(str)
        }
        return
    }
    let fda = snap["caller_fda_granted"] as? Bool ?? false
    let dFda = snap["daemon_fda_granted"] as? Bool ?? false
    let allFolders = snap["all_user_folders_accessible"] as? Bool ?? false
    let dRun = snap["daemon_running"] as? Bool ?? false
    let dPid = snap["daemon_pid"] as? Int ?? 0
    let boot = snap["bootstrapped"] as? Bool ?? false
    let gitP = snap["git_core_precompose_unicode"] as? String ?? "unset"
    let zshC = snap["zshrc_combining_chars"] as? Bool ?? false
    print("════════════════════════════════════════════════════════════════════════════")
    print("  🔐 Grive한글가드 v\(ENGINE_VERSION) — 권한 승인 및 부트스트랩 상태 진단")
    print("════════════════════════════════════════════════════════════════════════════")
    print("  • 전체 디스크 접근(FDA) : \(fda ? "✅ 승인됨" : "⚠️ 미승인 (시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근 권한)")")
    print("  • 상주 데몬 FDA 상태    : \(dFda ? "✅ 승인됨" : "⚠️ 미확인/미승인")")
    print("  • 사용자 보호 폴더 접근 : \(allFolders ? "✅ 전체 허용 (Desktop/Documents/Downloads/CloudStorage)" : "⚠️ 일부 폴더 권한 필요")")
    print("  • 상주 데몬 가동 상태   : \(dRun ? "✅ 가동 중 (PID \(dPid))" : "⚠️ 미가동")")
    print("  • 초기 부트스트랩 완료  : \(boot ? "✅ 완료" : "⚠️ 미완료 ('nfc_watcher bootstrap' 실행 권장)")")
    print("  • Git precomposeUnicode : \(gitP) | zsh COMBINING_CHARS: \(zshC)")
    print("  • 감시 영역             : \(snap["watch_paths"] ?? [])")
    print("════════════════════════════════════════════════════════════════════════════")
}

let embeddedLaunchAgentPlistTemplate = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>Label</key>
\t<string>com.grive.hangulguard</string>
\t<key>ProgramArguments</key>
\t<array>
\t\t<string>{{HOME}}/.local/bin/finder-tools/nfc_watcher</string>
\t</array>
\t<key>RunAtLoad</key>
\t<true/>
\t<key>KeepAlive</key>
\t<true/>
\t<key>ProcessType</key>
\t<string>Interactive</string>
\t<key>LowPriorityIO</key>
\t<false/>
\t<key>StandardOutPath</key>
\t<string>{{HOME}}/.local/state/finder-tools/launchd_out.log</string>
\t<key>StandardErrorPath</key>
\t<string>{{HOME}}/.local/state/finder-tools/launchd_err.log</string>
</dict>
</plist>
"""

func resolveCurrentExecutablePath() -> String {
    var size = UInt32(MAXPATHLEN)
    var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    if _NSGetExecutablePath(&buf, &size) == 0 {
        let raw = String(cString: buf)
        return URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
    }
    return URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
}

func runGitGlobalConfig(key: String, value: String) {
    guard let gitBin = resolveSafeGitExecutable() else {
        _ = writePureSwiftGitCoreDefaults(homePath: cleanHomePath)
        return
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: gitBin)
    task.arguments = ["config", "--global", key, value]
    var env = ProcessInfo.processInfo.environment
    env["HOME"] = cleanHomePath
    task.environment = env
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    try? task.run()
    task.waitUntilExit()
}

func runBootstrapCommand(args: [String]) {
    var skipLaunchctl = false
    var skipInitialScan = false
    var guiProgress = false
    var jsonOut = false
    var bundleRoot: String? = nil

    var idx = 0
    while idx < args.count {
        let arg = args[idx]
        if arg == "--skip-launchctl" {
            skipLaunchctl = true
        } else if arg == "--skip-initial-scan" {
            skipInitialScan = true
        } else if arg == "--gui-progress" {
            guiProgress = true
        } else if arg == "--json" {
            jsonOut = true
        } else if arg == "--bundle-root" && idx + 1 < args.count {
            bundleRoot = (args[idx + 1] as NSString).expandingTildeInPath
            idx += 1
        }
        idx += 1
    }

    let emitStep: (Int, String) -> Void = { step, msg in
        if guiProgress {
            print("[STREAM:BOOTSTRAP_STEP:\(step):\(msg)]")
            fflush(stdout)
        } else if !jsonOut {
            print("  [\(step)/5] \(msg)")
        }
    }

    if !guiProgress && !jsonOut {
        print("════════════════════════════════════════════════════════════════════════════")
        print("  🚀 Grive한글가드 v\(ENGINE_VERSION) — 전체 사용자 영역 자동 부트스트래핑 & 초기 NFC 정규화")
        print("════════════════════════════════════════════════════════════════════════════")
    }

    let selfExec = resolveCurrentExecutablePath()
    let execDir = (selfExec as NSString).deletingLastPathComponent
    // Infer bundleRoot if running from Contents/Helpers/nfc_watcher or <repo>/bin/nfc_watcher
    let inferredRoot: String = {
        if let br = bundleRoot, !br.isEmpty { return stripTrailingSlash(br) }
        if execDir.hasSuffix("/Contents/Helpers") {
            return ((execDir as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        }
        return (execDir as NSString).deletingLastPathComponent
    }()

    // [1/5] Install binaries & CLI symlinks
    emitStep(1, "네이티브 엔진·Python SDK 및 터미널 CLI 심볼릭 링크(7종) 설치 중...")
    let targetBinDir = "\(cleanHomePath)/.local/bin/finder-tools"
    let localBinDir = "\(cleanHomePath)/.local/bin"
    let servicesTargetDir = "\(homeLibraryPath)/Services"
    for d in [targetBinDir, localBinDir, logDir.path, configDir.path, servicesTargetDir] {
        try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
    }

    let installedWatcher = "\(targetBinDir)/nfc_watcher"
    if URL(fileURLWithPath: selfExec).resolvingSymlinksInPath().path != URL(fileURLWithPath: installedWatcher).resolvingSymlinksInPath().path {
        let tmpBin = "\(targetBinDir)/.__nfc_tmp_bootstrap_bin"
        try? fm.removeItem(atPath: tmpBin)
        try? fm.copyItem(atPath: selfExec, toPath: tmpBin)
        _ = tmpBin.withCString { chmod($0, mode_t(0o755)) }
        _ = tmpBin.withCString { src in installedWatcher.withCString { dst in rename(src, dst) } }
    }

    let ingressCandidates = [
        "\(inferredRoot)/Contents/Resources/hangulguard_ingress.py",
        "\(inferredRoot)/src/hangulguard_ingress.py",
        "\(execDir)/hangulguard_ingress.py"
    ]
    let installedIngress = "\(targetBinDir)/hangulguard_ingress.py"
    for cand in ingressCandidates {
        if fm.fileExists(atPath: cand) {
            if URL(fileURLWithPath: cand).resolvingSymlinksInPath().path != URL(fileURLWithPath: installedIngress).resolvingSymlinksInPath().path {
                try? fm.removeItem(atPath: installedIngress)
                try? fm.copyItem(atPath: cand, toPath: installedIngress)
                _ = installedIngress.withCString { chmod($0, mode_t(0o755)) }
            }
            break
        }
    }

    let cliLinks = ["winzip", "fix-korean-jamo", "nfc-watcher", "grive-scan", "grive-ai-audit", "grive-nfc-text"]
    for linkName in cliLinks {
        let linkPath = "\(localBinDir)/\(linkName)"
        _ = linkPath.withCString { unlink($0) }
        try? fm.createSymbolicLink(atPath: linkPath, withDestinationPath: installedWatcher)
    }
    if fm.fileExists(atPath: installedIngress) {
        let ingressLink = "\(localBinDir)/hangulguard-ingress"
        _ = ingressLink.withCString { unlink($0) }
        try? fm.createSymbolicLink(atPath: ingressLink, withDestinationPath: installedIngress)
    }

    // [2/5] Install Finder Quick Actions (.workflow)
    emitStep(2, "Finder 우클릭 빠른 동작(한글 자모 결합 / 윈도우 호환 압축) 등록 중...")
    var quickActionsInstalled = 0
    let repoServicesDir = "\(inferredRoot)/services"
    let bundledQuickActionsDir = "\(inferredRoot)/Contents/Resources/QuickActions"
    let xmlSafeHome = xmlEscape(cleanHomePath)
    if let items = try? fm.contentsOfDirectory(atPath: repoServicesDir) {
        for item in items where item.hasSuffix(".workflow") {
            let srcWf = "\(repoServicesDir)/\(item)"
            let dstWf = "\(servicesTargetDir)/\(item)"
            try? fm.removeItem(atPath: dstWf)
            if (try? fm.copyItem(atPath: srcWf, toPath: dstWf)) != nil {
                let wflowDoc = "\(dstWf)/Contents/document.wflow"
                if let xml = try? String(contentsOfFile: wflowDoc, encoding: .utf8) {
                    let rendered = xml.replacingOccurrences(of: "{{HOME}}", with: xmlSafeHome)
                    try? rendered.write(toFile: wflowDoc, atomically: true, encoding: .utf8)
                }
                quickActionsInstalled += 1
            }
        }
    } else if let items = try? fm.contentsOfDirectory(atPath: bundledQuickActionsDir) {
        for item in items where !item.hasPrefix(".") {
            let srcDir = "\(bundledQuickActionsDir)/\(item)"
            let infoXml = "\(srcDir)/workflow_info.xml"
            let docXml = "\(srcDir)/document.wflow.xml"
            guard fm.fileExists(atPath: infoXml) && fm.fileExists(atPath: docXml) else { continue }
            let dstContents = "\(servicesTargetDir)/\(item).workflow/Contents"
            try? fm.removeItem(atPath: "\(servicesTargetDir)/\(item).workflow")
            try? fm.createDirectory(atPath: dstContents, withIntermediateDirectories: true)
            try? fm.copyItem(atPath: infoXml, toPath: "\(dstContents)/Info.plist")
            if let xml = try? String(contentsOfFile: docXml, encoding: .utf8) {
                let rendered = xml.replacingOccurrences(of: "{{HOME}}", with: xmlSafeHome)
                try? rendered.write(toFile: "\(dstContents)/document.wflow", atomically: true, encoding: .utf8)
            }
            quickActionsInstalled += 1
        }
    }
    if !isCustomHomeOverride && quickActionsInstalled > 0 {
        let pbs = Process()
        pbs.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
        pbs.arguments = ["-update"]
        pbs.standardOutput = FileHandle.nullDevice
        pbs.standardError = FileHandle.nullDevice
        try? pbs.run()
        pbs.waitUntilExit()
    }

    // [3/5] Configure User-Wide Default Scope ($HOME + CloudStorage + iCloud Drive), Git, and Login Shell
    emitStep(3, "전체 사용자 영역 기본값($HOME + CloudStorage + iCloud Drive), Git NFC, 터미널 표준 설정 중...")
    let defaultPaths = defaultWatchPaths()
    saveConfig(WatcherConfig(watchPaths: defaultPaths, autoCleanZip: true))
    runGitGlobalConfig(key: "core.precomposeUnicode", value: "true")
    runGitGlobalConfig(key: "core.quotepath", value: "false")

    let userShell = (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh").lowercased()
    let zshrcPath = "\(cleanHomePath)/.zshrc"
    if userShell.hasSuffix("/zsh") || fm.fileExists(atPath: zshrcPath) {
        let canWriteZshrc: Bool = {
            if fm.fileExists(atPath: zshrcPath) {
                if isSymlinkPath(zshrcPath) && zshrcPath.withCString({ access($0, W_OK) != 0 }) {
                    return false
                }
                return zshrcPath.withCString { access($0, W_OK) == 0 }
            }
            return isDirectoryWritable(cleanHomePath)
        }()
        if canWriteZshrc {
            var zshContent = (try? String(contentsOfFile: zshrcPath, encoding: .utf8)) ?? ""
            var zshMutated = false
            if !zshContent.contains("COMBINING_CHARS") {
                if !zshContent.isEmpty && !zshContent.hasSuffix("\n") { zshContent += "\n" }
                zshContent += "\n# GriveHangulGuard macOS Hangul NFD terminal rendering hygiene\nsetopt COMBINING_CHARS\n"
                zshMutated = true
            }
            if !zshContent.contains(".local/bin") {
                if !zshContent.hasSuffix("\n") { zshContent += "\n" }
                zshContent += "export PATH=\"$HOME/.local/bin:$PATH\"\n"
                zshMutated = true
            }
            if zshMutated {
                try? zshContent.write(toFile: zshrcPath, atomically: true, encoding: .utf8)
            }
        }
    } else if userShell.hasSuffix("/bash") {
        let bashProfile = fm.fileExists(atPath: "\(cleanHomePath)/.bash_profile")
            ? "\(cleanHomePath)/.bash_profile"
            : "\(cleanHomePath)/.bashrc"
        let canWriteBash = fm.fileExists(atPath: bashProfile)
            ? bashProfile.withCString { access($0, W_OK) == 0 }
            : isDirectoryWritable(cleanHomePath)
        if canWriteBash {
            var bashContent = (try? String(contentsOfFile: bashProfile, encoding: .utf8)) ?? ""
            if !bashContent.contains(".local/bin") {
                if !bashContent.isEmpty && !bashContent.hasSuffix("\n") { bashContent += "\n" }
                bashContent += "\n# GriveHangulGuard CLI PATH\nexport PATH=\"$HOME/.local/bin:$PATH\"\n"
                try? bashContent.write(toFile: bashProfile, atomically: true, encoding: .utf8)
            }
        }
    }

    // [4/5] Bootstrap or Respawn LaunchAgent Daemon for Future Real-Time NFC Protection
    emitStep(4, "향후 생성 파일 상시 NFC 보호를 위한 실시간 데몬 부트스트래핑 중...")
    var daemonAction = "skipped"
    let plistTemplateCandidates = [
        "\(inferredRoot)/Contents/Resources/com.grive.hangulguard.plist.template",
        "\(inferredRoot)/launchd/com.grive.hangulguard.plist.template"
    ]
    var rawPlistTemplate = embeddedLaunchAgentPlistTemplate
    for cand in plistTemplateCandidates {
        if let txt = try? String(contentsOfFile: cand, encoding: .utf8), !txt.isEmpty {
            rawPlistTemplate = txt
            break
        }
    }
    let renderedPlist = rawPlistTemplate.replacingOccurrences(of: "{{HOME}}", with: xmlSafeHome)
    let launchAgentsDir = "\(homeLibraryPath)/LaunchAgents"
    let plistTarget = "\(launchAgentsDir)/\(launchAgentLabel).plist"

    if isCustomHomeOverride {
        try? fm.createDirectory(atPath: launchAgentsDir, withIntermediateDirectories: true)
        try? renderedPlist.write(toFile: plistTarget, atomically: true, encoding: .utf8)
        daemonAction = "staged_in_custom_home"
    } else if !skipLaunchctl {
        let existingPlist = ((try? String(contentsOfFile: plistTarget, encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let targetPlistTrimmed = renderedPlist.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existingPid = queryLaunchctlDaemonPID(), existingPlist == targetPlistTrimmed {
            _ = kill(existingPid, SIGTERM)
            daemonAction = "respawned_keepalive_pid_\(existingPid)"
        } else {
            let uid = getuid()
            let bootoutTask = Process()
            bootoutTask.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            bootoutTask.arguments = ["bootout", "gui/\(uid)/\(launchAgentLabel)"]
            bootoutTask.standardOutput = FileHandle.nullDevice
            bootoutTask.standardError = FileHandle.nullDevice
            try? bootoutTask.run()
            bootoutTask.waitUntilExit()
            Thread.sleep(forTimeInterval: 0.4)

            try? fm.createDirectory(atPath: launchAgentsDir, withIntermediateDirectories: true)
            try? renderedPlist.write(toFile: plistTarget, atomically: true, encoding: .utf8)
            let bootTask = Process()
            bootTask.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            bootTask.arguments = ["bootstrap", "gui/\(uid)", plistTarget]
            bootTask.standardOutput = FileHandle.nullDevice
            bootTask.standardError = FileHandle.nullDevice
            try? bootTask.run()
            bootTask.waitUntilExit()
            if bootTask.terminationStatus != 0 {
                let loadTask = Process()
                loadTask.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                loadTask.arguments = ["load", "-w", plistTarget]
                loadTask.standardOutput = FileHandle.nullDevice
                loadTask.standardError = FileHandle.nullDevice
                try? loadTask.run()
                loadTask.waitUntilExit()
            }
            daemonAction = "bootstrapped_launchd"
        }
    }

    // [5/5] Immediate Retroactive Full-Domain NFC Normalization
    var scanSummary = (scanned: 0, fixed: 0, failed: 0, datalessSkipped: 0)
    if !skipInitialScan {
        emitStep(5, "설치 직후 기존 전체 사용자 영역($HOME + CloudStorage 내부) 전수 NFC 정규화 진행 중...")
        var scanArgs = [String]()
        if guiProgress {
            scanArgs.append("--gui-progress")
        } else if jsonOut {
            scanArgs.append("--quiet")
        }
        scanSummary = runScanCommand(args: scanArgs)
    } else {
        emitStep(5, "초기 전수 스캔 생략됨 (--skip-initial-scan)")
    }

    let permSnap = collectPermissionsAndBootstrapSnapshot()
    let receipt: [String: Any] = [
        "schema": "grive-hangul-guard.bootstrap.v2",
        "bootstrapped_version": ENGINE_VERSION,
        "completed_at": isoNow(),
        "watch_paths": defaultPaths,
        "auto_clean_zip": true,
        "quick_actions_installed": quickActionsInstalled,
        "daemon_action": daemonAction,
        "initial_scan_completed": !skipInitialScan,
        "initial_scan_entries": scanSummary.scanned,
        "initial_scan_fixed": scanSummary.fixed,
        "initial_scan_failed": scanSummary.failed,
        "initial_scan_dataless_skipped": scanSummary.datalessSkipped,
        "fda_granted": permSnap["caller_fda_granted"] as? Bool ?? false,
        "all_user_folders_accessible": permSnap["all_user_folders_accessible"] as? Bool ?? false,
        "git_core_precompose_unicode": permSnap["git_core_precompose_unicode"] as? String ?? "unset",
        "zshrc_combining_chars": permSnap["zshrc_combining_chars"] as? Bool ?? false
    ]
    if let rData = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]) {
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        try? rData.write(to: bootstrapStateFileURL)
    }

    if guiProgress {
        print("[STREAM:BOOTSTRAP_COMPLETE:\(scanSummary.scanned):\(scanSummary.fixed):\(scanSummary.failed)]")
        fflush(stdout)
    } else if jsonOut {
        if let rData = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: rData, encoding: .utf8) {
            print(str)
        }
    } else {
        print("════════════════════════════════════════════════════════════════════════════")
        print("  ✅ 부트스트랩 및 전체 영역 NFC 정규화 세팅 완료!")
        print("     • 감시 경로 : \(defaultPaths)")
        print("     • 초기 수복 : 검사 \(scanSummary.scanned)개 중 NFD \(scanSummary.fixed)건 수복 (실패 \(scanSummary.failed)건)")
        print("     • 상시 보호 : 향후 생성되는 모든 파일·ZIP이 실시간 Strict NFC로 유지됩니다.")
        print("════════════════════════════════════════════════════════════════════════════")
    }
}

// MARK: - Subcommand: Self-Contained Native Uninstaller (Zero External Script Dependency)

func runUninstallCommand(args: [String]) {
    let purgeData = args.contains("--purge-data") || args.contains("--all")
    let skipLaunchctl = args.contains("--skip-launchctl")
    let jsonOut = args.contains("--json")

    let uid = getuid()
    let legacyLabel = "com.coos.korean-nfc-normalizer"
    let launchAgentsDir = "\(homeLibraryPath)/LaunchAgents"
    let plistPath = "\(launchAgentsDir)/\(launchAgentLabel).plist"
    let legacyPlistPath = "\(launchAgentsDir)/\(legacyLabel).plist"

    if !isCustomHomeOverride && !skipLaunchctl {
        for (lbl, pPath) in [(launchAgentLabel, plistPath), (legacyLabel, legacyPlistPath)] {
            let bootout = Process()
            bootout.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            bootout.arguments = ["bootout", "gui/\(uid)/\(lbl)"]
            bootout.standardOutput = FileHandle.nullDevice
            bootout.standardError = FileHandle.nullDevice
            try? bootout.run()
            bootout.waitUntilExit()

            if fm.fileExists(atPath: pPath) {
                let unload = Process()
                unload.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                unload.arguments = ["unload", pPath]
                unload.standardOutput = FileHandle.nullDevice
                unload.standardError = FileHandle.nullDevice
                try? unload.run()
                unload.waitUntilExit()
            }
        }
    }
    try? fm.removeItem(atPath: plistPath)
    try? fm.removeItem(atPath: legacyPlistPath)

    let servicesDir = "\(homeLibraryPath)/Services"
    for wf in ["윈도우 호환 압축 (ZIP).workflow", "한글 자모 결합 (NFC 변환).workflow"] {
        try? fm.removeItem(atPath: "\(servicesDir)/\(wf)")
    }
    if !isCustomHomeOverride {
        let pbs = Process()
        pbs.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
        pbs.arguments = ["-update"]
        pbs.standardOutput = FileHandle.nullDevice
        pbs.standardError = FileHandle.nullDevice
        try? pbs.run()
        pbs.waitUntilExit()
    }

    let localBin = "\(cleanHomePath)/.local/bin"
    let allLinks = ["winzip", "fix-korean-jamo", "nfc-watcher", "grive-scan", "grive-ai-audit", "grive-nfc-text", "hangulguard-ingress"]
    var removedLinks = 0
    for linkName in allLinks {
        let lp = "\(localBin)/\(linkName)"
        if posixLstat(lp) != nil {
            if lp.withCString({ unlink($0) }) == 0 {
                removedLinks += 1
            }
        }
    }

    let targetBinDir = "\(cleanHomePath)/.local/bin/finder-tools"
    try? fm.removeItem(atPath: targetBinDir)

    if purgeData {
        try? fm.removeItem(atPath: stateDirURL.path)
        try? fm.removeItem(atPath: configDirURL.path)
    }

    let receipt: [String: Any] = [
        "schema": "grive-hangul-guard.uninstall.v1",
        "engine_version": ENGINE_VERSION,
        "purged_data": purgeData,
        "removed_cli_links": removedLinks,
        "plist_removed": !fm.fileExists(atPath: plistPath),
        "binaries_removed": !fm.fileExists(atPath: targetBinDir)
    ]
    if jsonOut {
        if let d = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]),
           let s = String(data: d, encoding: .utf8) {
            print(s)
        }
    } else {
        print("✅ Grive한글가드 시스템 등록 해제 및 제거 완료 (CLI 링크 \(removedLinks)종 제거, 데이터 삭제=\(purgeData))")
    }
}

// MARK: - Entry Point Router (Multi-call Binary Support)

func main() {
    let args = CommandLine.arguments
    let invokedName = (args[0] as NSString).lastPathComponent

    // BusyBox multi-call binary routing
    if invokedName == "winzip" {
        runZipCommand(args: Array(args.dropFirst()))
        return
    }
    if invokedName == "fix-korean-jamo" || invokedName == "fix_korean_jamo" {
        runFixCommand(args: Array(args.dropFirst()))
        return
    }
    if invokedName == "grive-scan" || invokedName == "hangul-scan" {
        runScanCommand(args: Array(args.dropFirst()))
        return
    }
    if invokedName == "grive-ai-audit" || invokedName == "ai-audit" {
        runAIAuditCommand(args: Array(args.dropFirst()))
        return
    }
    if invokedName == "grive-nfc-text" || invokedName == "ai-nfc" {
        runNormalizeTextCommand(args: Array(args.dropFirst()))
        return
    }

    if args.count <= 1 {
        runDaemonCommand()
        return
    }

    let subcommand = args[1]
    let remainingArgs = Array(args.dropFirst(2))

    switch subcommand {
    case "daemon":
        runDaemonCommand()
    case "bootstrap", "--bootstrap":
        runBootstrapCommand(args: remainingArgs)
    case "uninstall", "--uninstall":
        runUninstallCommand(args: remainingArgs)
    case "check-permissions", "--check-permissions", "permissions":
        runCheckPermissionsCommand(args: remainingArgs)
    case "fix", "--fix":
        runFixCommand(args: remainingArgs)
    case "scan", "--scan":
        runScanCommand(args: remainingArgs)
    case "ai-audit", "--ai-audit":
        runAIAuditCommand(args: remainingArgs)
    case "normalize-text", "--normalize-text":
        runNormalizeTextCommand(args: remainingArgs)
    case "manifest", "--manifest":
        runManifestCommand(args: remainingArgs)
    case "self-test", "--self-test":
        runSelfTestCommand(args: remainingArgs)
    case "history", "--history", "sessions":
        runHistoryCommand()
    case "failures", "--failures", "failed":
        runFailuresCommand()
    case "zip", "--zip":
        runZipCommand(args: remainingArgs)
    case "patch-zip", "--patch-zip":
        for p in remainingArgs {
            let full = (p as NSString).expandingTildeInPath
            autoProcessZip(path: full)
        }
    case "config", "--config":
        runConfigCommand(args: remainingArgs)
    case "version", "--version", "-v":
        print("GriveHangulGuard \(ENGINE_VERSION)")
    case "help", "--help", "-h":
        print("""
        GriveHangulGuard v\(ENGINE_VERSION) — macOS AI-Era Unicode Hygiene & Ingress Engine
        Usage:
          nfc_watcher [daemon]                       Run real-time FSEvents + kqueue NFC normalizer
          nfc_watcher bootstrap [options]            One-shot system bootstrap + full-domain NFC normalization
          nfc_watcher check-permissions [--json]     Verify Full Disk Access, protected folders & bootstrap state
          nfc_watcher scan [paths...] [--dry-run]    Deep POSIX bottom-up scan & recovery (SF_DATALESS safe)
          nfc_watcher ai-audit [paths...] [--content] [--json] [--strict]
                                                     Audit filenames, RAG/prompt text, NFKC traps & Git precompose
          nfc_watcher normalize-text [--in-place] [--dry-run] [--json] <paths... | ->
                                                     Strict NFC-only text purifier (preserves ㅋㅋㅋ & E=mc²)
          nfc_watcher manifest <dir> [--json]        Emit Dual-Handle Ingress Manifest (canonical_nfc + raw_os_handle)
          nfc_watcher self-test [--dir <p>] [--json] Run ground-truth POSIX readdir() & NFKC-trap self-test
          nfc_watcher fix <paths...>                 Batch normalize NFD Hangul filenames to NFC
          nfc_watcher zip <paths...>                 Create Windows & AI-clean ZIP (NFC entries + 0x0800 + no junk)
          nfc_watcher patch-zip <zips...>            Structurally rewrite existing ZIP to NFC + 0x0800 + strip junk
          nfc_watcher history | failures             View SQLite audit ledger & failed items
          nfc_watcher config [options]               Manage watch_paths, auto_clean_zip, or fix-git
          nfc_watcher --version | --help             Show version or help
        """)
    default:
        if posixLstat((subcommand as NSString).expandingTildeInPath) != nil {
            runFixCommand(args: Array(args.dropFirst(1)))
        } else {
            print("Unknown command: \(subcommand). Use --help for usage.")
            exit(1)
        }
    }
}

main()
