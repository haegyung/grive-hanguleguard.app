import SwiftUI
import AppKit
import CoreServices
import ServiceManagement
import Darwin
import SQLite3
import CryptoKit
import UniformTypeIdentifiers

// ==============================================================================
// GriveHangulGuard MAS Edition v2.2.0 — Apple Mac App Store Universal Engine
// - 100% App Sandbox Compliant (Guideline 2.4.5): Security-Scoped Bookmarks Vault
// - Bilingual KO/EN Adaptive UI (Guideline 2.3.3 Screenshot Parity & Global Macs)
// - In-Process Darwin POSIX Engine (opendir / readdir / lstat / renamex_np / rename)
// - Cross-Filesystem Safe: APFS, HFS+, ExFAT, iCloud Drive, SMB/NAS/FUSE, Read-Only
// - Zero-Copy mmap Structural 0x0800 Clean ZIP Rewriter (512MB Auto / 2GB Manual)
// - AI Pipeline Hygiene Auditor, Strict NFC Text Purifier & Dual-Handle Manifest
// - Native Menu Bar Guard (NSStatusItem) + SMAppService Launch-at-Login (macOS 13+)
// ==============================================================================

private let MAS_ENGINE_VERSION = "2.2.0"
private let MAS_BUILD_NUMBER = "9"
private let MAS_SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
private let MAS_MAX_AUTO_ZIP_BYTES: Int64 = 512 * 1024 * 1024
private let MAS_MAX_MANUAL_ZIP_BYTES: Int64 = 2 * 1024 * 1024 * 1024

private let masExcludePrefixes = [".__nfc_tmp_", "._", ".DS_Store"]
private let masExcludeExtensions = Set(["crdownload", "download", "part", "tmp", "swp", "aria2"])
private let masExcludeDirNames = Set([".git", "node_modules", ".venv", "venv", "__pycache__", ".Trash", ".Spotlight-V100", ".fseventsd"])
private let masPackageExtensions = Set(["app", "framework", "bundle", "xcodeproj", "xcworkspace", "photoslibrary", "workflow", "pkg", "kext", "plugin", "rtfd", "pages", "numbers", "key"])
private let masTextAuditExtensions = Set([
    "md", "markdown", "txt", "json", "jsonl", "yaml", "yml", "csv", "tsv",
    "py", "ts", "tsx", "js", "jsx", "swift", "rs", "go", "java", "kt",
    "html", "htm", "css", "xml", "sql", "toml", "ini", "cfg", "sh", "zsh", "prompt", "rst"
])
private let masMaxTextAuditBytes: Int64 = 10 * 1024 * 1024

private let masSystemRootPrefixes = [
    "/System", "/Library", "/Applications", "/bin", "/sbin", "/usr",
    "/dev", "/cores", "/private/var/db", "/private/var/vm"
]

// MARK: - Bilingual KO / EN Localization (Auto System Locale + Manual Override)

enum MASLanguagePreference: String, CaseIterable, Identifiable {
    case auto = "auto"
    case ko = "ko"
    case en = "en"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto (System)"
        case .ko: return "한국어"
        case .en: return "English"
        }
    }
}

private func masSystemPrefersKorean() -> Bool {
    if let envLang = ProcessInfo.processInfo.environment["GRIVE_LANG"]?.lowercased(), !envLang.isEmpty {
        return envLang.hasPrefix("ko")
    }
    let first = Locale.preferredLanguages.first?.lowercased() ?? "en"
    return first.hasPrefix("ko")
}

private func masResolveIsKorean(_ pref: MASLanguagePreference) -> Bool {
    switch pref {
    case .ko: return true
    case .en: return false
    case .auto: return masSystemPrefersKorean()
    }
}

@inline(__always)
private func tr(_ ko: Bool, _ koText: String, _ enText: String) -> String {
    return ko ? koText : enText
}

// MARK: - Sandboxed State Directory & Helpers

private func masStateDirectoryURL() -> URL {
    let fm = FileManager.default
    if let overrideDir = ProcessInfo.processInfo.environment["GRIVE_MAS_STATE_DIR"], !overrideDir.isEmpty {
        let url = URL(fileURLWithPath: (overrideDir as NSString).expandingTildeInPath)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSTemporaryDirectory())
    let dir = base.appendingPathComponent("GriveHangulGuard", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func masISO8601Now() -> String {
    return ISO8601DateFormatter().string(from: Date())
}

private func masStripTrailingSlash(_ p: String) -> String {
    return (p.count > 1 && p.hasSuffix("/")) ? String(p.dropLast()) : p
}

private func masIsDirectoryWritable(_ dirPath: String) -> Bool {
    return dirPath.withCString { access($0, W_OK) == 0 }
}

private func masSHA256Hex(_ string: String) -> String {
    let digest = SHA256.hash(data: Data(string.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
}

private func masBytesToHex(_ bytes: [UInt8]) -> String {
    return bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
}

private func masBytesToCompactHex(_ bytes: [UInt8]) -> String {
    return bytes.map { String(format: "%02x", $0) }.joined()
}

// MARK: - Strict NFC Unicode Primitives (UAX #15 — NEVER NFKC)

private func masToStrictNFC(_ string: String) -> String {
    return (string as NSString).precomposedStringWithCanonicalMapping
}

private func masToCanonicalNFD(_ string: String) -> String {
    return (string as NSString).decomposedStringWithCanonicalMapping
}

private func masIsDecomposed(_ string: String) -> Bool {
    let nfc = masToStrictNFC(string)
    return !string.utf8.elementsEqual(nfc.utf8)
}

private func masCountConjoiningJamo(_ string: String) -> Int {
    var count = 0
    for scalar in string.unicodeScalars {
        let v = scalar.value
        if (0x1100...0x11FF).contains(v) || (0xA960...0xA97F).contains(v) || (0xD7B0...0xD7FF).contains(v) {
            count += 1
        }
    }
    return count
}

private func masCountHangulSyllables(_ string: String) -> Int {
    var count = 0
    for scalar in string.unicodeScalars {
        if (0xAC00...0xD7A3).contains(scalar.value) {
            count += 1
        }
    }
    return count
}

private func masHasRegexBypassRisk(_ string: String) -> Bool {
    if !masIsDecomposed(string) { return false }
    return masCountHangulSyllables(masToStrictNFC(string)) > masCountHangulSyllables(string)
}

private func masHasNFKCSensitiveChars(_ string: String) -> Bool {
    for scalar in string.unicodeScalars {
        let v = scalar.value
        if (0x3131...0x3163).contains(v) || v == 0x00B2 || v == 0x00B3 || v == 0x00B9 || (0x2460...0x2473).contains(v) {
            return true
        }
    }
    return false
}

// MARK: - Pure POSIX Filesystem Primitives

struct MASPosixEntry {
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

private func masPosixLstat(_ path: String) -> stat? {
    var st = stat()
    let rc = path.withCString { lstat($0, &st) }
    return rc == 0 ? st : nil
}

private func masIsMountContainerRoot(_ path: String) -> Bool {
    let cp = masStripTrailingSlash(path)
    if cp == "/" || cp == "/Volumes" { return true }
    let parent = (cp as NSString).deletingLastPathComponent
    if parent == "/Volumes" { return true }
    if parent.hasSuffix("/Library/CloudStorage") || parent.hasSuffix("/Library/Mobile Documents") {
        return true
    }
    return false
}

private func masIsSystemProtected(_ path: String) -> Bool {
    let cp = masStripTrailingSlash(path)
    if cp == "/" || cp == "/Volumes" { return true }
    for sys in masSystemRootPrefixes {
        if cp == sys || cp.hasPrefix(sys + "/") {
            return true
        }
    }
    return false
}

private func masShouldIgnoreEntryName(_ name: String, isDirectory: Bool) -> Bool {
    for prefix in masExcludePrefixes {
        if name.hasPrefix(prefix) { return true }
    }
    if isDirectory {
        if masExcludeDirNames.contains(name) { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty && masPackageExtensions.contains(ext) { return true }
    } else {
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty && masExcludeExtensions.contains(ext) { return true }
    }
    return false
}

private func masShouldIgnoreEventPath(_ path: String) -> Bool {
    if masIsSystemProtected(path) || masIsMountContainerRoot(path) { return true }
    let nsPath = path as NSString
    let name = nsPath.lastPathComponent
    for prefix in masExcludePrefixes {
        if name.hasPrefix(prefix) { return true }
    }
    let ext = nsPath.pathExtension.lowercased()
    if !ext.isEmpty && masExcludeExtensions.contains(ext) { return true }
    for comp in nsPath.pathComponents {
        if masExcludeDirNames.contains(comp) { return true }
    }
    return false
}

private func masReadRawDirectoryEntries(dirPath: String) -> [MASPosixEntry] {
    var entries = [MASPosixEntry]()
    guard let dir = dirPath.withCString({ opendir($0) }) else { return entries }
    defer { closedir(dir) }

    let cleanDir = masStripTrailingSlash(dirPath)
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
        guard let st = masPosixLstat(fullPath) else { continue }
        let modeType = st.st_mode & S_IFMT
        entries.append(MASPosixEntry(
            name: name,
            fullPath: fullPath,
            utf8Bytes: rawBytes,
            isDirectory: modeType == S_IFDIR,
            isSymlink: modeType == S_IFLNK,
            isRegularFile: modeType == S_IFREG,
            isDataless: (st.st_flags & UInt32(SF_DATALESS)) != 0,
            inode: UInt64(st.st_ino),
            size: Int64(st.st_size)
        ))
    }
    return entries
}

/// Primary O(1) dirent.d_ino lookup with unambiguous canonical-NFC fallback for SMB/NAS/FUSE virtual mounts.
private func masResolveExactDiskEntry(forPath path: String) -> MASPosixEntry? {
    let cleanPath = masStripTrailingSlash(path)
    guard let st = masPosixLstat(cleanPath) else { return nil }
    let targetIno = UInt64(st.st_ino)
    let parent = (cleanPath as NSString).deletingLastPathComponent
    if parent.isEmpty { return nil }

    guard let dir = parent.withCString({ opendir($0) }) else { return nil }
    defer { closedir(dir) }
    let cleanDir = masStripTrailingSlash(parent)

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
        return MASPosixEntry(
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

    let expectedNFC = masToStrictNFC((cleanPath as NSString).lastPathComponent)
    let matches = masReadRawDirectoryEntries(dirPath: cleanDir).filter { masToStrictNFC($0.name) == expectedNFC }
    if matches.count == 1 {
        return matches[0]
    }
    return nil
}

private func masFindCollidingSiblingInode(inParent parent: String, targetNFCBytes: [UInt8], excludingInode: UInt64) -> UInt64? {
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

private func masCollectPosixTree(
    rootPath: String,
    onProgress: ((Int, String) -> Void)? = nil
) -> (entries: [MASPosixEntry], skippedDataless: Int) {
    var collected = [MASPosixEntry]()
    var skippedDataless = 0
    let cleanRoot = masStripTrailingSlash(rootPath)
    if masIsSystemProtected(cleanRoot) {
        return (collected, skippedDataless)
    }
    var stack = [cleanRoot]
    while let currentDir = stack.popLast() {
        let isContainerCollection = currentDir == "/Volumes"
            || currentDir.hasSuffix("/Library/CloudStorage")
            || currentDir.hasSuffix("/Library/Mobile Documents")
        let children = masReadRawDirectoryEntries(dirPath: currentDir)
        for entry in children {
            if entry.isDataless {
                skippedDataless += 1
                continue
            }
            if masIsSystemProtected(entry.fullPath) { continue }
            if isContainerCollection {
                if !entry.name.hasPrefix(".") && entry.isDirectory && !entry.isSymlink {
                    stack.append(entry.fullPath)
                }
                continue
            }
            if masShouldIgnoreEntryName(entry.name, isDirectory: entry.isDirectory) { continue }
            collected.append(entry)
            onProgress?(collected.count, entry.fullPath)
            if entry.isDirectory && !entry.isSymlink {
                stack.append(entry.fullPath)
            }
        }
    }
    collected.sort {
        let d1 = $0.fullPath.utf8.filter { $0 == 0x2F }.count
        let d2 = $1.fullPath.utf8.filter { $0 == 0x2F }.count
        if d1 != d2 { return d1 > d2 }
        return $0.fullPath > $1.fullPath
    }
    return (collected, skippedDataless)
}

// MARK: - Sandboxed SQLite3 Audit Ledger

struct MASAuditRecordItem: Identifiable {
    let id: Int
    let sourceType: String
    let originalName: String
    let targetName: String
    let originalPath: String
    let status: String
    let errorReason: String
    let timestamp: String
}

final class MASAuditDatabase {
    static let shared = MASAuditDatabase()
    private var db: OpaquePointer?
    private let lock = NSLock()
    let dbURL: URL

    private init() {
        dbURL = masStateDirectoryURL().appendingPathComponent("hangul_guard_mas.db")
        open()
        createTables()
    }

    deinit {
        if let db = db { sqlite3_close(db) }
    }

    private func open() {
        if sqlite3_open(dbURL.path, &db) != SQLITE_OK {
            db = nil
            return
        }
        sqlite3_busy_timeout(db, 3000)
        sqlite3_exec(db, "PRAGMA journal_mode = WAL;", nil, nil, nil)
        sqlite3_exec(db, "PRAGMA synchronous = NORMAL;", nil, nil, nil)
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let v = value {
            _ = v.withCString { cStr in
                sqlite3_bind_text(stmt, index, cStr, -1, MAS_SQLITE_TRANSIENT)
            }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func createTables() {
        guard let db = db else { return }
        let sql = """
        CREATE TABLE IF NOT EXISTS audit_records (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            source_type TEXT,
            original_path TEXT,
            original_name TEXT,
            target_path TEXT,
            target_name TEXT,
            status TEXT,
            error_reason TEXT,
            timestamp TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_mas_audit_status ON audit_records(status);
        CREATE INDEX IF NOT EXISTS idx_mas_audit_ts ON audit_records(timestamp);
        """
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    func record(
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
        let sql = """
        INSERT INTO audit_records
        (source_type, original_path, original_name, target_path, target_name, status, error_reason, timestamp)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, sourceType)
            bindText(stmt, 2, originalPath)
            bindText(stmt, 3, originalName)
            bindText(stmt, 4, targetPath)
            bindText(stmt, 5, targetName)
            bindText(stmt, 6, status)
            bindText(stmt, 7, errorReason)
            bindText(stmt, 8, masISO8601Now())
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    func recentRecords(limit: Int = 80) -> [MASAuditRecordItem] {
        lock.lock()
        defer { lock.unlock() }
        var items = [MASAuditRecordItem]()
        guard let db = db else { return items }
        let sql = """
        SELECT id, source_type, original_name, target_name, original_path, status, COALESCE(error_reason, ''), timestamp
        FROM audit_records ORDER BY id DESC LIMIT ?;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int(stmt, 1, Int32(limit))
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = Int(sqlite3_column_int(stmt, 0))
                let src = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let origName = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                let tgtName = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
                let origPath = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
                let st = sqlite3_column_text(stmt, 5).map { String(cString: $0) } ?? ""
                let err = sqlite3_column_text(stmt, 6).map { String(cString: $0) } ?? ""
                let ts = sqlite3_column_text(stmt, 7).map { String(cString: $0) } ?? ""
                items.append(MASAuditRecordItem(
                    id: id,
                    sourceType: src,
                    originalName: origName,
                    targetName: tgtName,
                    originalPath: origPath,
                    status: st,
                    errorReason: err,
                    timestamp: ts
                ))
            }
        }
        sqlite3_finalize(stmt)
        return items
    }

    func overallCounts() -> (converted: Int, zipPatched: Int, textPurified: Int, failed: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = db else { return (0, 0, 0, 0) }
        var converted = 0
        var zipPatched = 0
        var textPurified = 0
        var failed = 0
        var stmt: OpaquePointer?
        let sql = "SELECT source_type, status, COUNT(*) FROM audit_records GROUP BY source_type, status;"
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let src = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let st = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let cnt = Int(sqlite3_column_int(stmt, 2))
                if st == "FAILED" {
                    failed += cnt
                } else if st == "SUCCESS" {
                    if src == "ZIP_0x0800" {
                        zipPatched += cnt
                    } else if src == "TEXT_NFC" {
                        textPurified += cnt
                    } else {
                        converted += cnt
                    }
                }
            }
        }
        sqlite3_finalize(stmt)
        return (converted, zipPatched, textPurified, failed)
    }
}

// MARK: - Crash-Safe POSIX Rename & Orphan Recovery

private var masProcessingSet = Set<String>()
private let masProcessingLock = NSLock()

enum MASRenameOutcome {
    case converted(originalName: String, targetName: String, finalPath: String)
    case failed(originalName: String, reason: String)
    case skipped
}

private func masIsFileReady(_ path: String) -> Bool {
    guard let st = masPosixLstat(path) else { return false }
    if (st.st_flags & UInt32(SF_DATALESS)) != 0 { return false }
    let modeType = st.st_mode & S_IFMT
    if modeType == S_IFDIR || modeType == S_IFLNK { return true }
    let fd = path.withCString { open($0, O_RDONLY | O_NONBLOCK) }
    if fd < 0 { return false }
    close(fd)
    return true
}

private func masRecoverOrphanTempFiles(at rootPath: String) {
    let prefix = ".__nfc_tmp_"
    let cleanRoot = masStripTrailingSlash(rootPath)
    if masIsSystemProtected(cleanRoot) { return }
    var stack = [cleanRoot]
    while let currentDir = stack.popLast() {
        let dirWritable = masIsDirectoryWritable(currentDir)
        for entry in masReadRawDirectoryEntries(dirPath: currentDir) {
            if entry.isDataless || masIsSystemProtected(entry.fullPath) { continue }
            if entry.name.hasPrefix(prefix) && dirWritable {
                let remainder = String(entry.name.dropFirst(prefix.count))
                if let firstUnderscore = remainder.firstIndex(of: "_") {
                    let rawTarget = String(remainder[remainder.index(after: firstUnderscore)...])
                    let targetName = masToStrictNFC(rawTarget)
                    let finalPath = "\(currentDir)/\(targetName)"
                    if masPosixLstat(finalPath) == nil {
                        let rc = entry.fullPath.withCString { src in
                            finalPath.withCString { dst in rename(src, dst) }
                        }
                        if rc == 0 {
                            MASAuditDatabase.shared.record(
                                sourceType: "RECOVERY",
                                originalPath: entry.fullPath,
                                originalName: entry.name,
                                targetPath: finalPath,
                                targetName: targetName,
                                status: "SUCCESS",
                                errorReason: "Crash journal recovery"
                            )
                        }
                    } else {
                        _ = entry.fullPath.withCString { unlink($0) }
                    }
                }
            } else if entry.isDirectory && !entry.isSymlink && !masShouldIgnoreEntryName(entry.name, isDirectory: true) {
                stack.append(entry.fullPath)
            }
        }
    }
}

private func masSafeRenameToNFC(path: String, sourceType: String = "WATCHER") -> MASRenameOutcome {
    if masIsSystemProtected(path) || masIsMountContainerRoot(path) { return .skipped }
    let lockKey = masToStrictNFC(path)
    masProcessingLock.lock()
    if masProcessingSet.contains(lockKey) {
        masProcessingLock.unlock()
        return .skipped
    }
    masProcessingSet.insert(lockKey)
    masProcessingLock.unlock()

    defer {
        masProcessingLock.lock()
        masProcessingSet.remove(lockKey)
        masProcessingLock.unlock()
    }

    guard let diskEntry = masResolveExactDiskEntry(forPath: path) else { return .skipped }
    if diskEntry.isDataless || diskEntry.isSymlink { return .skipped }

    let actualPath = diskEntry.fullPath
    if masIsSystemProtected(actualPath) || masIsMountContainerRoot(actualPath) { return .skipped }

    let originalName = diskEntry.name
    guard masIsDecomposed(originalName) else { return .skipped }
    guard masIsFileReady(actualPath) else { return .skipped }

    let parent = (actualPath as NSString).deletingLastPathComponent
    guard masIsDirectoryWritable(parent) else { return .skipped }
    let nfcName = masToStrictNFC(originalName)

    if let existingIno = masFindCollidingSiblingInode(
        inParent: parent,
        targetNFCBytes: Array(nfcName.utf8),
        excludingInode: diskEntry.inode
    ) {
        let reason = "Distinct-inode collision blocked (src=\(diskEntry.inode), dst=\(existingIno))"
        MASAuditDatabase.shared.record(
            sourceType: sourceType,
            originalPath: actualPath,
            originalName: originalName,
            targetPath: "\(parent)/\(nfcName)",
            targetName: nfcName,
            status: "FAILED",
            errorReason: reason
        )
        return .failed(originalName: originalName, reason: reason)
    }

    let finalPath = "\(parent)/\(nfcName)"
    let fullJournalTmpName = ".__nfc_tmp_\(UUID().uuidString)_\(nfcName)"

    if fullJournalTmpName.utf8.count > Int(NAME_MAX) {
        let directRc = actualPath.withCString { src in
            finalPath.withCString { dst in renamex_np(src, dst, UInt32(RENAME_EXCL)) }
        }
        if directRc == 0,
           let verified = masResolveExactDiskEntry(forPath: finalPath),
           verified.name.utf8.elementsEqual(nfcName.utf8) {
            MASAuditDatabase.shared.record(
                sourceType: sourceType,
                originalPath: actualPath,
                originalName: originalName,
                targetPath: finalPath,
                targetName: nfcName,
                status: "SUCCESS"
            )
            return .converted(originalName: originalName, targetName: nfcName, finalPath: finalPath)
        }
    }

    let tmpName = fullJournalTmpName.utf8.count <= Int(NAME_MAX)
        ? fullJournalTmpName
        : ".__nfc_tmp_\(UUID().uuidString)"
    let tmpPath = "\(parent)/\(tmpName)"

    let step1 = actualPath.withCString { src in
        tmpPath.withCString { dst in rename(src, dst) }
    }
    if step1 != 0 {
        let code = errno
        if code == ENOENT || code == EROFS { return .skipped }
        let reason = "Temp journal rename failed: \(String(cString: strerror(code))) (\(code))"
        MASAuditDatabase.shared.record(
            sourceType: sourceType,
            originalPath: actualPath,
            originalName: originalName,
            targetPath: finalPath,
            targetName: nfcName,
            status: "FAILED",
            errorReason: reason
        )
        return .failed(originalName: originalName, reason: reason)
    }

    let step2 = tmpPath.withCString { src in
        finalPath.withCString { dst in rename(src, dst) }
    }
    if step2 != 0 {
        let code = errno
        let reason = "Final NFC rename failed: \(String(cString: strerror(code))) (\(code))"
        _ = tmpPath.withCString { src in
            actualPath.withCString { dst in rename(src, dst) }
        }
        MASAuditDatabase.shared.record(
            sourceType: sourceType,
            originalPath: actualPath,
            originalName: originalName,
            targetPath: finalPath,
            targetName: nfcName,
            status: "FAILED",
            errorReason: reason
        )
        return .failed(originalName: originalName, reason: reason)
    }

    MASAuditDatabase.shared.record(
        sourceType: sourceType,
        originalPath: actualPath,
        originalName: originalName,
        targetPath: finalPath,
        targetName: nfcName,
        status: "SUCCESS"
    )
    return .converted(originalName: originalName, targetName: nfcName, finalPath: finalPath)
}

// MARK: - Zero-Copy mmap Structural 0x0800 Clean ZIP Rewriter

enum MASZipDisposition: String {
    case patched = "PATCHED"
    case alreadyClean = "ALREADY_CLEAN"
    case skippedZip64 = "SKIPPED_ZIP64"
    case skippedLegacyEncoding = "SKIPPED_LEGACY_NON_UTF8"
    case skippedTooLarge = "SKIPPED_TOO_LARGE"
    case skippedUnreadable = "SKIPPED_UNREADABLE"
}

struct MASZipSummary {
    let modified: Bool
    let flagsPatched: Int
    let filenamesNormalized: Int
    let junkRemoved: Int
    let disposition: MASZipDisposition
}

private func masReadDataU16LE(_ data: Data, _ offset: Int) -> UInt16 {
    return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
}

private func masReadDataU32LE(_ data: Data, _ offset: Int) -> UInt32 {
    return UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
}

private func masAppendU16LE(_ v: UInt16, into out: inout Data) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
}

private func masAppendU32LE(_ v: UInt32, into out: inout Data) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 24) & 0xFF))
}

private func masIsZipJunkEntry(_ entryName: String) -> Bool {
    if entryName.hasPrefix("__MACOSX/") || entryName == "__MACOSX" { return true }
    for c in entryName.split(separator: "/") {
        if c == "__MACOSX" || c == ".DS_Store" || c.hasPrefix("._") {
            return true
        }
    }
    return false
}

private func masRewriteZipToCleanNFC(zipPath: String, maxBytes: Int64 = MAS_MAX_MANUAL_ZIP_BYTES) -> MASZipSummary {
    guard let st = masPosixLstat(zipPath), (st.st_flags & UInt32(SF_DATALESS)) == 0 else {
        return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }
    if Int64(st.st_size) > maxBytes {
        return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedTooLarge)
    }
    let parent = (zipPath as NSString).deletingLastPathComponent
    guard masIsDirectoryWritable(parent) else {
        return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: zipPath), options: [.mappedIfSafe]) else {
        return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }
    let totalLen = data.count
    guard totalLen >= 22 else {
        return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }

    let minEocdPos = max(0, totalLen - 65557)
    var eocdPos = -1
    var pos = totalLen - 22
    while pos >= minEocdPos {
        if data[pos] == 0x50 && data[pos + 1] == 0x4B && data[pos + 2] == 0x05 && data[pos + 3] == 0x06 {
            let commentLen = Int(masReadDataU16LE(data, pos + 20))
            if pos + 22 + commentLen == totalLen {
                eocdPos = pos
                break
            }
        }
        pos -= 1
    }
    guard eocdPos >= 0 else {
        return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }

    let diskNum = masReadDataU16LE(data, eocdPos + 4)
    let cdDisk = masReadDataU16LE(data, eocdPos + 6)
    let cdEntriesOnDisk = masReadDataU16LE(data, eocdPos + 8)
    let cdEntryCount = masReadDataU16LE(data, eocdPos + 10)
    let cdSize = masReadDataU32LE(data, eocdPos + 12)
    let cdOffset = masReadDataU32LE(data, eocdPos + 16)
    let eocdCommentLen = Int(masReadDataU16LE(data, eocdPos + 20))

    if diskNum != 0 || cdDisk != 0 || cdEntriesOnDisk != cdEntryCount
        || cdEntryCount == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF {
        return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedZip64)
    }

    let cdStart = Int(cdOffset)
    let cdEnd = cdStart + Int(cdSize)
    guard cdStart >= 0 && cdEnd <= eocdPos else {
        return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }

    struct ZipEntryRange {
        let cdOffset: Int
        let cdNameLen: Int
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

    var parsed = [ZipEntryRange]()
    parsed.reserveCapacity(Int(cdEntryCount))
    var cur = cdStart
    var sawNonUtf8 = false

    for _ in 0..<Int(cdEntryCount) {
        guard cur + 46 <= cdEnd,
              data[cur] == 0x50 && data[cur + 1] == 0x4B && data[cur + 2] == 0x01 && data[cur + 3] == 0x02 else {
            return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
        }
        let cdFlag = masReadDataU16LE(data, cur + 8)
        let cdCompSize = Int(masReadDataU32LE(data, cur + 20))
        let cdNameLen = Int(masReadDataU16LE(data, cur + 28))
        let cdExtraLen = Int(masReadDataU16LE(data, cur + 30))
        let cdCommentLen = Int(masReadDataU16LE(data, cur + 32))
        let lfhOffset = Int(masReadDataU32LE(data, cur + 42))

        let cdExtraStart = cur + 46 + cdNameLen
        let cdEntryEnd = cdExtraStart + cdExtraLen + cdCommentLen
        guard cdEntryEnd <= cdEnd else {
            return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
        }

        let rawNameBytes = [UInt8](data[(cur + 46)..<cdExtraStart])
        let entryCdOffset = cur
        cur = cdEntryEnd

        guard lfhOffset >= 0 && lfhOffset + 30 <= cdStart,
              data[lfhOffset] == 0x50 && data[lfhOffset + 1] == 0x4B && data[lfhOffset + 2] == 0x03 && data[lfhOffset + 3] == 0x04 else {
            return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
        }

        let lfhFlag = masReadDataU16LE(data, lfhOffset + 6)
        let lfhNameLen = Int(masReadDataU16LE(data, lfhOffset + 26))
        let lfhExtraLen = Int(masReadDataU16LE(data, lfhOffset + 28))
        let dataStart = lfhOffset + 30 + lfhNameLen + lfhExtraLen
        var dataEnd = dataStart + cdCompSize
        guard dataEnd <= cdStart else {
            return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
        }

        if (lfhFlag & 0x0008) != 0 {
            if dataEnd + 16 <= cdStart && data[dataEnd] == 0x50 && data[dataEnd + 1] == 0x4B && data[dataEnd + 2] == 0x07 && data[dataEnd + 3] == 0x08 {
                dataEnd += 16
            } else if dataEnd + 12 <= cdStart {
                dataEnd += 12
            } else {
                return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
            }
        }

        var finalNameBytes = rawNameBytes
        var isValidUtf8 = false
        var nameChanged = false
        var isJunk = false

        if let decoded = String(bytes: rawNameBytes, encoding: .utf8) {
            isValidUtf8 = true
            isJunk = masIsZipJunkEntry(decoded)
            let nfc = masToStrictNFC(decoded)
            let nfcBytes = Array(nfc.utf8)
            if nfcBytes != rawNameBytes {
                finalNameBytes = nfcBytes
                nameChanged = true
            }
        } else {
            sawNonUtf8 = true
        }

        let needsFlag = isValidUtf8 && (((lfhFlag & 0x0800) == 0) || ((cdFlag & 0x0800) == 0))
        parsed.append(ZipEntryRange(
            cdOffset: entryCdOffset,
            cdNameLen: cdNameLen,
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
        let disp: MASZipDisposition = sawNonUtf8 ? .skippedLegacyEncoding : .alreadyClean
        return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: disp)
    }

    var out = Data()
    out.reserveCapacity(totalLen)
    var newOffsets = [UInt32]()
    newOffsets.reserveCapacity(kept.count)

    for entry in kept {
        newOffsets.append(UInt32(out.count))
        var lfh = [UInt8](data[entry.lfhOffset..<(entry.lfhOffset + 30)])
        if entry.setUtf8Flag { lfh[7] |= 0x08 }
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
        if entry.setUtf8Flag { cd[9] |= 0x08 }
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
    masAppendU16LE(0, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU16LE(UInt16(kept.count), into: &out)
    masAppendU16LE(UInt16(kept.count), into: &out)
    masAppendU32LE(newCdSize, into: &out)
    masAppendU32LE(newCdOffset, into: &out)
    masAppendU16LE(UInt16(eocdCommentLen), into: &out)
    if eocdCommentLen > 0 {
        out.append(data[(eocdPos + 22)..<totalLen])
    }

    let nsZip = zipPath as NSString
    let baseName = masToStrictNFC(nsZip.lastPathComponent)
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
            return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
        }
        MASAuditDatabase.shared.record(
            sourceType: "ZIP_0x0800",
            originalPath: zipPath,
            originalName: nsZip.lastPathComponent,
            targetPath: zipPath,
            targetName: "0x0800 flags=\(flagsPatched), NFC names=\(filenamesNormalized), junk=-\(junkRemoved)",
            status: "SUCCESS"
        )
        return MASZipSummary(
            modified: true,
            flagsPatched: flagsPatched,
            filenamesNormalized: filenamesNormalized,
            junkRemoved: junkRemoved,
            disposition: .patched
        )
    } catch {
        _ = tmpPath.withCString { unlink($0) }
        return MASZipSummary(modified: false, flagsPatched: 0, filenamesNormalized: 0, junkRemoved: 0, disposition: .skippedUnreadable)
    }
}

// MARK: - AI Hygiene Audit, Strict NFC Text Purifier & Container Self-Test

struct MASAIAuditSummary {
    let totalEntries: Int
    let skippedDataless: Int
    let nfdFilenames: Int
    let regexBypassFilenames: Int
    let nfdBytes: Int
    let nfcBytes: Int
    let textFilesScanned: Int
    let nfdContentFiles: Int
    let conjoiningJamoScalars: Int
    let nfkcSensitiveFiles: Int
    let sampleFindings: [String]

    var isClean: Bool { nfdFilenames == 0 && nfdContentFiles == 0 }
}

private func masRunAIAudit(roots: [String]) -> MASAIAuditSummary {
    var totalEntries = 0
    var skippedDataless = 0
    var nfdFilenames = 0
    var regexBypassFilenames = 0
    var nfdBytes = 0
    var nfcBytes = 0
    var textFilesScanned = 0
    var nfdContentFiles = 0
    var conjoiningJamoScalars = 0
    var nfkcSensitiveFiles = 0
    var sampleFindings = [String]()

    for root in roots {
        guard masPosixLstat(root) != nil else { continue }
        let (entries, dl) = masCollectPosixTree(rootPath: root)
        skippedDataless += dl
        for entry in entries {
            totalEntries += 1
            if entry.isSymlink { continue }
            if masIsDecomposed(entry.name) {
                nfdFilenames += 1
                let nfc = masToStrictNFC(entry.name)
                nfdBytes += entry.utf8Bytes.count
                nfcBytes += nfc.utf8.count
                if masHasRegexBypassRisk(entry.name) {
                    regexBypassFilenames += 1
                }
                if sampleFindings.count < 25 {
                    sampleFindings.append("[NFD Name] \(entry.name) -> \(nfc)")
                }
            }
            if entry.isRegularFile && entry.size > 0 && entry.size <= masMaxTextAuditBytes {
                let ext = (entry.name as NSString).pathExtension.lowercased()
                if masTextAuditExtensions.contains(ext),
                   let rawData = try? Data(contentsOf: URL(fileURLWithPath: entry.fullPath)),
                   !rawData.contains(0),
                   let content = String(data: rawData, encoding: .utf8) {
                    textFilesScanned += 1
                    let jamo = masCountConjoiningJamo(content)
                    if masHasNFKCSensitiveChars(content) {
                        nfkcSensitiveFiles += 1
                    }
                    if jamo > 0 {
                        nfdContentFiles += 1
                        conjoiningJamoScalars += jamo
                        if sampleFindings.count < 25 {
                            sampleFindings.append("[NFD Text Jamo=\(jamo)] \(entry.fullPath)")
                        }
                    }
                }
            }
        }
    }

    return MASAIAuditSummary(
        totalEntries: totalEntries,
        skippedDataless: skippedDataless,
        nfdFilenames: nfdFilenames,
        regexBypassFilenames: regexBypassFilenames,
        nfdBytes: nfdBytes,
        nfcBytes: nfcBytes,
        textFilesScanned: textFilesScanned,
        nfdContentFiles: nfdContentFiles,
        conjoiningJamoScalars: conjoiningJamoScalars,
        nfkcSensitiveFiles: nfkcSensitiveFiles,
        sampleFindings: sampleFindings
    )
}

private func masPurifyTextFilesNFC(roots: [String]) -> (scanned: Int, modified: Int, jamoComposed: Int) {
    var files = [String]()
    for root in roots {
        guard let st = masPosixLstat(root) else { continue }
        let modeType = st.st_mode & S_IFMT
        if modeType == S_IFDIR {
            let (entries, _) = masCollectPosixTree(rootPath: root)
            for e in entries where e.isRegularFile && !e.isSymlink && e.size > 0 && e.size <= masMaxTextAuditBytes {
                let ext = (e.name as NSString).pathExtension.lowercased()
                if masTextAuditExtensions.contains(ext) {
                    files.append(e.fullPath)
                }
            }
        } else if modeType == S_IFREG {
            files.append(root)
        }
    }

    var scanned = 0
    var modified = 0
    var jamoComposed = 0
    for filePath in files {
        let ns = filePath as NSString
        let parent = ns.deletingLastPathComponent
        guard masIsDirectoryWritable(parent),
              let rawData = try? Data(contentsOf: URL(fileURLWithPath: filePath)),
              !rawData.contains(0),
              let content = String(data: rawData, encoding: .utf8) else { continue }
        scanned += 1
        let nfc = masToStrictNFC(content)
        if !content.utf8.elementsEqual(nfc.utf8) {
            let delta = max(0, masCountConjoiningJamo(content) - masCountConjoiningJamo(nfc))
            let base = ns.lastPathComponent
            let candTmp = ".__nfc_tmp_\(UUID().uuidString)_\(masToStrictNFC(base))"
            let safeTmp = candTmp.utf8.count <= Int(NAME_MAX) ? candTmp : ".__nfc_tmp_\(UUID().uuidString)"
            let tmpPath = "\(parent)/\(safeTmp)"
            do {
                try Data(nfc.utf8).write(to: URL(fileURLWithPath: tmpPath), options: [])
                let rc = tmpPath.withCString { src in
                    filePath.withCString { dst in rename(src, dst) }
                }
                if rc == 0 {
                    modified += 1
                    jamoComposed += delta
                    MASAuditDatabase.shared.record(
                        sourceType: "TEXT_NFC",
                        originalPath: filePath,
                        originalName: base,
                        targetPath: filePath,
                        targetName: "Strict NFC text purified (composed \(delta) Jamo)",
                        status: "SUCCESS"
                    )
                } else {
                    _ = tmpPath.withCString { unlink($0) }
                }
            } catch {
                _ = tmpPath.withCString { unlink($0) }
            }
        }
    }
    return (scanned, modified, jamoComposed)
}

private func masBuildDualHandleManifestData(rootPath: String) -> Data? {
    let cleanRoot = masStripTrailingSlash(rootPath)
    let (entries, skippedDataless) = masCollectPosixTree(rootPath: cleanRoot)
    var items = [[String: Any]]()
    var nfdCount = 0

    for entry in entries.reversed() {
        let relRaw = entry.fullPath.hasPrefix(cleanRoot + "/")
            ? String(entry.fullPath.dropFirst(cleanRoot.count + 1))
            : entry.name
        let relNfc = masToStrictNFC(relRaw)
        let rawBytes = Array(relRaw.utf8)
        let nfcBytes = Array(relNfc.utf8)
        let isNfd = rawBytes != nfcBytes
        if isNfd { nfdCount += 1 }
        items.append([
            "canonical_nfc": relNfc,
            "raw_os_handle": relRaw,
            "canonical_nfc_hex": masBytesToCompactHex(nfcBytes),
            "raw_os_handle_hex": masBytesToCompactHex(rawBytes),
            "is_nfd_on_disk": isNfd,
            "is_directory": entry.isDirectory,
            "is_dataless": entry.isDataless,
            "inode": entry.inode,
            "sha256_canonical_path": masSHA256Hex(relNfc)
        ])
    }

    let manifest: [String: Any] = [
        "schema": "grive-hangul-guard.dual-handle-manifest.v2",
        "edition": "mas-sandbox",
        "engine_version": MAS_ENGINE_VERSION,
        "root_path_nfc": masToStrictNFC(cleanRoot),
        "total_entries": items.count,
        "nfd_entries_on_disk": nfdCount,
        "skipped_dataless": skippedDataless,
        "entries": items
    ]
    return try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
}

struct MASSelfTestReport {
    let passed: Bool
    let nfdCreatedOnDisk: Bool
    let apfsIllusionConfirmed: Bool
    let posixRenamedToNFC: Bool
    let zip0x0800Patched: Bool
    let nfkcImmunityPreserved: Bool
    let details: [String]
}

private func masBuildMinimalStoredZip(entryNameUTF8: [UInt8], payload: [UInt8]) -> Data {
    var crc: UInt32 = 0xFFFFFFFF
    for b in payload {
        crc ^= UInt32(b)
        for _ in 0..<8 {
            if (crc & 1) != 0 {
                crc = (crc >> 1) ^ 0xEDB88320
            } else {
                crc >>= 1
            }
        }
    }
    crc ^= 0xFFFFFFFF

    var out = Data()
    let nameLen = UInt16(entryNameUTF8.count)
    let dataLen = UInt32(payload.count)

    out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
    masAppendU16LE(20, into: &out)
    masAppendU16LE(0x0000, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU32LE(crc, into: &out)
    masAppendU32LE(dataLen, into: &out)
    masAppendU32LE(dataLen, into: &out)
    masAppendU16LE(nameLen, into: &out)
    masAppendU16LE(0, into: &out)
    out.append(contentsOf: entryNameUTF8)
    out.append(contentsOf: payload)

    let cdOffset = UInt32(out.count)
    out.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
    masAppendU16LE(20, into: &out)
    masAppendU16LE(20, into: &out)
    masAppendU16LE(0x0000, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU32LE(crc, into: &out)
    masAppendU32LE(dataLen, into: &out)
    masAppendU32LE(dataLen, into: &out)
    masAppendU16LE(nameLen, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU32LE(0, into: &out)
    masAppendU32LE(0, into: &out)
    out.append(contentsOf: entryNameUTF8)
    let cdSize = UInt32(out.count) - cdOffset

    out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
    masAppendU16LE(0, into: &out)
    masAppendU16LE(0, into: &out)
    masAppendU16LE(1, into: &out)
    masAppendU16LE(1, into: &out)
    masAppendU32LE(cdSize, into: &out)
    masAppendU32LE(cdOffset, into: &out)
    masAppendU16LE(0, into: &out)

    return out
}

private func masRunContainerSelfTest(customDir: String? = nil, ko: Bool = true) -> MASSelfTestReport {
    let fm = FileManager.default
    let baseDir = customDir ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("grive_mas_selftest_\(UUID().uuidString.prefix(8))")
    let ownsDir = (customDir == nil)
    try? fm.createDirectory(atPath: baseDir, withIntermediateDirectories: true)
    defer {
        if ownsDir {
            try? fm.removeItem(atPath: baseDir)
        }
    }

    var details = [String]()
    let nfcFileName = "한글가드_자가진단_\(UUID().uuidString.prefix(6)).txt"
    let nfdFileName = masToCanonicalNFD(nfcFileName)
    let nfdPath = "\(baseDir)/\(nfdFileName)"
    let nfcPath = "\(baseDir)/\(nfcFileName)"

    var nfdCreated = false
    var apfsIllusion = false
    var renamedToNFC = false

    let fd = nfdPath.withCString { open($0, O_CREAT | O_WRONLY | O_TRUNC, 0o644) }
    if fd >= 0 {
        let sample = "GriveHangulGuard MAS Sandbox POSIX Self-Test"
        _ = sample.withCString { write(fd, $0, strlen($0)) }
        close(fd)

        if let beforeEntry = masResolveExactDiskEntry(forPath: nfdPath) {
            nfdCreated = masIsDecomposed(beforeEntry.name)
            details.append(tr(
                ko,
                "1. POSIX open() 원시 NFD 생성 확인: \(beforeEntry.utf8Bytes.count)B (NFD=\(nfdCreated))",
                "1. Raw POSIX open() NFD creation verified: \(beforeEntry.utf8Bytes.count)B (NFD=\(nfdCreated))"
            ))
        }
        apfsIllusion = fm.fileExists(atPath: nfcPath)
        details.append(tr(
            ko,
            "2. 파일시스템 조회 특성 확인 (NFC fileExists=\(apfsIllusion))",
            "2. Filesystem lookup behavior probed (NFC fileExists=\(apfsIllusion))"
        ))

        let outcome = masSafeRenameToNFC(path: nfdPath, sourceType: "SELFTEST")
        if case .converted = outcome,
           let afterEntry = masResolveExactDiskEntry(forPath: nfcPath) {
            renamedToNFC = !masIsDecomposed(afterEntry.name) && afterEntry.utf8Bytes == Array(nfcFileName.utf8)
            details.append(tr(
                ko,
                "3. POSIX 2단계 원자적 NFC 치환 확인: \(afterEntry.utf8Bytes.count)B (순수 NFC=\(renamedToNFC))",
                "3. 2-step atomic POSIX NFC swap verified: \(afterEntry.utf8Bytes.count)B (pure NFC=\(renamedToNFC))"
            ))
        }
    }

    let zipTestPath = "\(baseDir)/자가진단_아카이브.zip"
    let nfdInternalEntry = Array(masToCanonicalNFD("보고서_초안.txt").utf8)
    let payloadBytes = Array("PK\u{03}\u{04} embedded magic payload intact".utf8)
    var zipOk = false
    do {
        try masBuildMinimalStoredZip(entryNameUTF8: nfdInternalEntry, payload: payloadBytes)
            .write(to: URL(fileURLWithPath: zipTestPath))
        let zipSummary = masRewriteZipToCleanNFC(zipPath: zipTestPath)
        if zipSummary.modified && zipSummary.flagsPatched == 1 && zipSummary.filenamesNormalized == 1,
           let patchedData = try? Data(contentsOf: URL(fileURLWithPath: zipTestPath)),
           patchedData.count >= 30 {
            let lfhHas0800 = (masReadDataU16LE(patchedData, 6) & 0x0800) != 0
            zipOk = lfhHas0800
            details.append(tr(
                ko,
                "4. ZIP 구조 파서(EOCD->CD->LFH) 0x0800 비트 주입 및 내부 파일명 NFC 변환 완료 (\(zipOk))",
                "4. Structural ZIP parser (EOCD->CD->LFH) 0x0800 flag & internal NFC verified (\(zipOk))"
            ))
        }
    } catch {
        zipOk = false
    }

    let sensitiveSample = "한글 호환자모 ㅋㅋㅋ 와 물리 수식 E=mc² 및 원문자 ① 보존"
    let decomposedMixed = masToCanonicalNFD("한글") + " 호환자모 ㅋㅋㅋ 와 물리 수식 E=mc² 및 원문자 ① 보존"
    let afterStrictNFC = masToStrictNFC(decomposedMixed)
    let nfkcImmune = (afterStrictNFC == sensitiveSample)
        && afterStrictNFC.unicodeScalars.contains(where: { $0.value == 0x314B })
        && afterStrictNFC.unicodeScalars.contains(where: { $0.value == 0x00B2 })
    details.append(tr(
        ko,
        "5. Strict NFC 비파괴성 검증 ('ㅋㅋㅋ' U+314B · 'E=mc²' U+00B2 100% 보존): \(nfkcImmune)",
        "5. Strict NFC non-destructive check ('ㅋㅋㅋ' U+314B & 'E=mc²' U+00B2 preserved): \(nfkcImmune)"
    ))

    let allPassed = nfdCreated && renamedToNFC && zipOk && nfkcImmune
    return MASSelfTestReport(
        passed: allPassed,
        nfdCreatedOnDisk: nfdCreated,
        apfsIllusionConfirmed: apfsIllusion,
        posixRenamedToNFC: renamedToNFC,
        zip0x0800Patched: zipOk,
        nfkcImmunityPreserved: nfkcImmune,
        details: details
    )
}

// MARK: - Deterministic Headless Verification Hook (--mas-self-test <dir>)

private func masRunHeadlessVerificationCLI(targetDir: String) -> Int32 {
    let isKo = masSystemPrefersKorean()
    let cleanTarget = masStripTrailingSlash((targetDir as NSString).expandingTildeInPath)
    masRecoverOrphanTempFiles(at: cleanTarget)
    let (entries, skippedDataless) = masCollectPosixTree(rootPath: cleanTarget)
    var foldersAndFilesFixed = 0
    var zipsPatched = 0
    var zipDispositions = [String]()

    for entry in entries {
        if entry.isRegularFile && entry.name.lowercased().hasSuffix(".zip") {
            let z = masRewriteZipToCleanNFC(zipPath: entry.fullPath)
            zipDispositions.append(z.disposition.rawValue)
            if z.modified { zipsPatched += 1 }
        }
        if masIsDecomposed(entry.name) {
            if case .converted = masSafeRenameToNFC(path: entry.fullPath, sourceType: "CLI_SELFTEST") {
                foldersAndFilesFixed += 1
            }
        }
    }

    let textPurified = masPurifyTextFilesNFC(roots: [cleanTarget])
    let postAudit = masRunAIAudit(roots: [cleanTarget])
    let roundTrip = masRunContainerSelfTest(ko: isKo)
    let navTitles = MASNavigationSection.allCases.map { $0.title(ko: isKo) }

    let ok = postAudit.isClean && roundTrip.passed
    let payload: [String: Any] = [
        "schema": "grive-hangul-guard.mas-selftest.v2",
        "edition": "mas-sandbox",
        "version": MAS_ENGINE_VERSION,
        "build": MAS_BUILD_NUMBER,
        "ui_lang": isKo ? "ko" : "en",
        "nav_titles": navTitles,
        "target_dir": cleanTarget,
        "entries_scanned": entries.count,
        "skipped_dataless": skippedDataless,
        "filenames_normalized": foldersAndFilesFixed,
        "zips_patched_0x0800": zipsPatched,
        "zip_dispositions": zipDispositions,
        "text_files_purified": textPurified.modified,
        "jamo_scalars_composed": textPurified.jamoComposed,
        "post_audit_clean": postAudit.isClean,
        "roundtrip_selftest_passed": roundTrip.passed,
        "nfkc_immunity_preserved": roundTrip.nfkcImmunityPreserved,
        "passed": ok
    ]
    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
       let jsonStr = String(data: data, encoding: .utf8) {
        print(jsonStr)
    }
    return ok ? 0 : 2
}

// MARK: - Security-Scoped Bookmark Vault & Live FSEvents Controller

struct BookmarkedFolderItem: Identifiable, Codable, Equatable {
    let id: UUID
    var path: String
    var displayName: String
    var bookmarkData: Data
    var addedAt: String
}

private var masGlobalStreamEngine: MASVaultEngine?

private let masFSEventCallback: FSEventStreamCallback = { (
    streamRef,
    clientCallBackInfo,
    numEvents,
    eventPaths,
    eventFlags,
    eventIds
) in
    guard let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }
    masGlobalStreamEngine?.handleFSEvents(paths: paths, flagsPtr: eventFlags, count: numEvents)
}

final class MASVaultEngine: ObservableObject {
    static let shared = MASVaultEngine()

    @Published var languagePreference: MASLanguagePreference = .auto {
        didSet {
            UserDefaults.standard.set(languagePreference.rawValue, forKey: "mas_ui_lang_pref")
            refreshLocalizedMessages()
            onStatusChange?()
        }
    }
    var isKorean: Bool { masResolveIsKorean(languagePreference) }

    @Published var bookmarks: [BookmarkedFolderItem] = []
    @Published var isWatching: Bool = true
    @Published var autoCleanZip: Bool = true {
        didSet { UserDefaults.standard.set(autoCleanZip, forKey: "mas_auto_clean_zip") }
    }
    @Published var launchAtLoginEnabled: Bool = false
    @Published var launchAtLoginMessage: String = ""

    @Published var isScanning: Bool = false
    @Published var scanProgress: Double = 0.0
    @Published var scanStatusLine: String = ""
    @Published var lastScanConverted: Int = 0
    @Published var lastScanScanned: Int = 0
    @Published var lastZipReport: String = ""

    @Published var auditSummary: MASAIAuditSummary?
    @Published var selfTestReport: MASSelfTestReport?
    @Published var auditRecords: [MASAuditRecordItem] = []
    @Published var totalConvertedCount: Int = 0
    @Published var totalZipPatchedCount: Int = 0
    @Published var totalTextPurifiedCount: Int = 0
    @Published var totalFailedCount: Int = 0

    @Published var labInputText: String = "한글가드_AI보고서_ㅋㅋㅋ_E=mc².md"

    private var activeScopedURLs: [UUID: URL] = [:]
    private var eventStream: FSEventStreamRef?
    private let streamQueue = DispatchQueue(label: "com.grive.hangulguard.mas.fsevents", qos: .userInitiated)
    private let defaultsKey = "mas_security_scoped_bookmarks_v1"

    var onStatusChange: (() -> Void)?

    private init() {
        if let savedLang = UserDefaults.standard.string(forKey: "mas_ui_lang_pref"),
           let parsed = MASLanguagePreference(rawValue: savedLang) {
            languagePreference = parsed
        }
        if UserDefaults.standard.object(forKey: "mas_auto_clean_zip") != nil {
            autoCleanZip = UserDefaults.standard.bool(forKey: "mas_auto_clean_zip")
        }
        masGlobalStreamEngine = self
        refreshLocalizedMessages()
        restoreBookmarks()
        refreshLaunchAtLoginState()
        refreshLedgerStats()
    }

    deinit {
        stopFSEvents()
        stopAllScopedResources()
    }

    private func refreshLocalizedMessages() {
        scanStatusLine = tr(
            isKorean,
            "보호할 작업 폴더나 클라우드 폴더를 금고에 추가하면 실시간 NFD 방어가 즉시 시작됩니다.",
            "Add project or cloud-synced folders to the Vault to start real-time Hangul NFD protection."
        )
        refreshLaunchAtLoginState()
    }

    // MARK: Security-Scoped Bookmark Lifecycle

    func restoreBookmarks() {
        stopAllScopedResources()
        guard let raw = UserDefaults.standard.data(forKey: defaultsKey),
              let saved = try? JSONDecoder().decode([BookmarkedFolderItem].self, from: raw) else {
            bookmarks = []
            return
        }

        var refreshed = [BookmarkedFolderItem]()
        var needsPersist = false

        for var item in saved {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: item.bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if url.startAccessingSecurityScopedResource() {
                    activeScopedURLs[item.id] = url
                }
                let resolvedPath = masStripTrailingSlash(url.path)
                item.path = resolvedPath
                item.displayName = masToStrictNFC((resolvedPath as NSString).lastPathComponent)
                if isStale,
                   let freshData = try? url.bookmarkData(
                       options: [.withSecurityScope],
                       includingResourceValuesForKeys: nil,
                       relativeTo: nil
                   ) {
                    item.bookmarkData = freshData
                    needsPersist = true
                }
                refreshed.append(item)
            }
        }

        bookmarks = refreshed
        if needsPersist { persistBookmarks() }
        rebindFSEvents()
    }

    private func persistBookmarks() {
        if let encoded = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(encoded, forKey: defaultsKey)
        }
    }

    private func stopAllScopedResources() {
        for (_, url) in activeScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeScopedURLs.removeAll()
    }

    func promptAddFolders() {
        let ko = isKorean
        let panel = NSOpenPanel()
        panel.title = tr(ko, "Grive한글가드 실시간 보호 폴더 선택", "Select Protected Folders — GriveHangulGuard")
        panel.message = tr(
            ko,
            "선택한 폴더와 하위 디렉터리의 한글 자모 분리(NFD) 및 ZIP(0x0800) 호환성을 앱 샌드박스 내에서 실시간으로 수호합니다.",
            "Selected folders and subdirectories will be protected in real time against Hangul NFD decomposition and broken Windows ZIP headers inside the App Sandbox."
        )
        panel.prompt = tr(ko, "보호 금고에 추가", "Add to Protected Vault")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true

        if panel.runModal() == .OK {
            addFolderURLs(panel.urls)
        }
    }

    func addFolderURLs(_ urls: [URL]) {
        var addedPaths = [String]()
        for url in urls {
            let cleanPath = masStripTrailingSlash(url.path)
            guard let st = masPosixLstat(cleanPath) else { continue }
            let modeType = st.st_mode & S_IFMT

            if modeType == S_IFREG && cleanPath.lowercased().hasSuffix(".zip") {
                repairSingleZip(url: url)
                continue
            }
            guard modeType == S_IFDIR else { continue }
            if masIsSystemProtected(cleanPath) {
                scanStatusLine = tr(
                    isKorean,
                    "시스템 보호 루트(\(cleanPath))는 추가할 수 없습니다. 사용자 작업 폴더를 선택해 주세요.",
                    "System root (\(cleanPath)) cannot be added. Please choose a user project or cloud folder."
                )
                continue
            }
            if bookmarks.contains(where: { $0.path == cleanPath }) {
                continue
            }

            let scopedStarted = url.startAccessingSecurityScopedResource()
            guard let bData = try? url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) else {
                if scopedStarted { url.stopAccessingSecurityScopedResource() }
                continue
            }

            let id = UUID()
            if scopedStarted {
                activeScopedURLs[id] = url
            } else {
                var staleFlag = false
                if let resolved = try? URL(
                    resolvingBookmarkData: bData,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &staleFlag
                ), resolved.startAccessingSecurityScopedResource() {
                    activeScopedURLs[id] = resolved
                }
            }

            let item = BookmarkedFolderItem(
                id: id,
                path: cleanPath,
                displayName: masToStrictNFC((cleanPath as NSString).lastPathComponent),
                bookmarkData: bData,
                addedAt: masISO8601Now()
            )
            bookmarks.append(item)
            addedPaths.append(cleanPath)
        }

        if !addedPaths.isEmpty {
            persistBookmarks()
            rebindFSEvents()
            runBatchScan(paths: addedPaths, dryRun: false)
        }
    }

    func removeBookmark(_ item: BookmarkedFolderItem) {
        if let url = activeScopedURLs.removeValue(forKey: item.id) {
            url.stopAccessingSecurityScopedResource()
        }
        bookmarks.removeAll { $0.id == item.id }
        persistBookmarks()
        rebindFSEvents()
        onStatusChange?()
    }

    // MARK: Live FSEvents Stream

    func toggleWatching() {
        isWatching.toggle()
        rebindFSEvents()
        onStatusChange?()
    }

    func rebindFSEvents() {
        stopFSEvents()
        guard isWatching, !bookmarks.isEmpty else {
            onStatusChange?()
            return
        }
        let watchPaths = bookmarks.map { $0.path }.filter { masPosixLstat($0) != nil }
        guard !watchPaths.isEmpty else { return }

        var ctx = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer
        )
        if let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            masFSEventCallback,
            &ctx,
            watchPaths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.06,
            flags
        ) {
            FSEventStreamSetDispatchQueue(stream, streamQueue)
            if FSEventStreamStart(stream) {
                eventStream = stream
            } else {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
        }
        onStatusChange?()
    }

    private func stopFSEvents() {
        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            eventStream = nil
        }
    }

    fileprivate func handleFSEvents(paths: [String], flagsPtr: UnsafePointer<FSEventStreamEventFlags>, count: Int) {
        let total = min(count, paths.count)
        var changedAny = false

        for i in 0..<total {
            let path = paths[i]
            let flag = flagsPtr[i]

            var lastSlash = -1
            let utf8 = Array(path.utf8)
            for idx in stride(from: utf8.count - 1, through: 0, by: -1) {
                if utf8[idx] == 0x2F {
                    lastSlash = idx
                    break
                }
            }
            let baseStart = lastSlash + 1
            if baseStart >= utf8.count { continue }
            let baseBytes = Array(utf8[baseStart..<utf8.count])
            let hasNonAscii = baseBytes.contains { $0 >= 0x80 }
            let isZip: Bool = {
                guard baseBytes.count >= 4 else { return false }
                let t = Array(baseBytes.suffix(4))
                return t[0] == 0x2E
                    && (t[1] == 0x7A || t[1] == 0x5A)
                    && (t[2] == 0x69 || t[2] == 0x49)
                    && (t[3] == 0x70 || t[3] == 0x50)
            }()
            if !hasNonAscii && !isZip { continue }
            if masShouldIgnoreEventPath(path) { continue }

            let isCreateOrRename = (flag & FSEventStreamEventFlags(
                kFSEventStreamEventFlagItemCreated |
                kFSEventStreamEventFlagItemRenamed |
                kFSEventStreamEventFlagItemModified
            )) != 0
            if !isCreateOrRename { continue }

            if isZip && autoCleanZip {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    var currentPath = path
                    if case .converted(_, _, let renamedPath) = masSafeRenameToNFC(path: path, sourceType: "WATCHER") {
                        currentPath = renamedPath
                    }
                    let summary = masRewriteZipToCleanNFC(zipPath: currentPath, maxBytes: MAS_MAX_AUTO_ZIP_BYTES)
                    if summary.modified {
                        DispatchQueue.main.async {
                            guard let self = self else { return }
                            let base = (currentPath as NSString).lastPathComponent
                            self.lastZipReport = tr(
                                self.isKorean,
                                "자동 ZIP 0x0800 수복 완료: \(base)",
                                "Auto-repaired ZIP (0x0800 + NFC): \(base)"
                            )
                            self.refreshLedgerStats()
                        }
                    }
                }
            } else if hasNonAscii {
                if case .converted = masSafeRenameToNFC(path: path, sourceType: "WATCHER") {
                    changedAny = true
                }
            }
        }

        if changedAny {
            DispatchQueue.main.async { [weak self] in
                self?.refreshLedgerStats()
            }
        }
    }

    // MARK: Batch POSIX Scan, ZIP Repair, AI Hygiene & Export

    func runBatchScanAll(dryRun: Bool = false) {
        if bookmarks.isEmpty {
            promptAddFolders()
            return
        }
        runBatchScan(paths: bookmarks.map { $0.path }, dryRun: dryRun)
    }

    func runBatchScan(paths: [String], dryRun: Bool) {
        guard !isScanning else { return }
        let ko = isKorean
        isScanning = true
        scanProgress = 0.05
        scanStatusLine = dryRun
            ? tr(ko, "POSIX 원시 카탈로그 미리보기 스캔 중...", "Running dry-run POSIX catalog inspection...")
            : tr(ko, "POSIX 원시 카탈로그 전수 검사 및 원자적 NFC 수복 중...", "Scanning raw POSIX catalog and composing NFD filenames to NFC...")

        let autoZip = autoCleanZip
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var totalScanned = 0
            var totalConverted = 0
            var totalZips = 0

            for root in paths {
                if !dryRun {
                    masRecoverOrphanTempFiles(at: root)
                }
                let (entries, _) = masCollectPosixTree(rootPath: root)
                let count = max(1, entries.count)
                for (idx, entry) in entries.enumerated() {
                    totalScanned += 1
                    if !dryRun && autoZip && entry.isRegularFile && entry.name.lowercased().hasSuffix(".zip") {
                        let z = masRewriteZipToCleanNFC(zipPath: entry.fullPath, maxBytes: MAS_MAX_AUTO_ZIP_BYTES)
                        if z.modified { totalZips += 1 }
                    }
                    if masIsDecomposed(entry.name) {
                        if dryRun {
                            totalConverted += 1
                        } else if case .converted = masSafeRenameToNFC(path: entry.fullPath, sourceType: "SCAN") {
                            totalConverted += 1
                        }
                    }
                    if idx % 40 == 0 {
                        let frac = Double(idx + 1) / Double(count)
                        DispatchQueue.main.async {
                            self?.scanProgress = min(0.98, max(0.08, frac))
                        }
                    }
                }
            }

            DispatchQueue.main.async {
                guard let self = self else { return }
                let koNow = self.isKorean
                self.isScanning = false
                self.scanProgress = 1.0
                self.lastScanScanned = totalScanned
                self.lastScanConverted = totalConverted
                if dryRun {
                    self.scanStatusLine = tr(
                        koNow,
                        "[미리보기 완료] 총 \(totalScanned)개 항목 중 NFD 변환 대상 \(totalConverted)건 발견",
                        "[Dry-Run Complete] Found \(totalConverted) decomposed NFD items across \(totalScanned) entries"
                    )
                } else {
                    let zipNote = totalZips > 0
                        ? tr(koNow, " · ZIP 0x0800 패치 \(totalZips)건", " · \(totalZips) ZIPs patched (0x0800)")
                        : ""
                    self.scanStatusLine = tr(
                        koNow,
                        "전수 수복 완료: 검사 \(totalScanned)개 · NFD->NFC 결합 \(totalConverted)건\(zipNote)",
                        "Scan Complete: \(totalScanned) entries inspected · \(totalConverted) NFD filenames composed to NFC\(zipNote)"
                    )
                }
                self.refreshLedgerStats()
            }
        }
    }

    func promptRepairZipArchives() {
        let ko = isKorean
        let panel = NSOpenPanel()
        panel.title = tr(ko, "Windows 호환 Clean ZIP (0x0800 + NFC) 무결성 수복", "Repair Clean ZIP (0x0800 + NFC) for Windows")
        panel.message = tr(
            ko,
            "압축 페이로드를 재압축하거나 훼손하지 않고, 중앙 디렉터리(CDH)와 로컬 헤더(LFH)에 UTF-8 0x0800 비트를 주입하고 내부 NFD 파일명을 NFC로 교정합니다.",
            "Injects UTF-8 Bit 11 (0x0800) into LFH/CDH headers, normalizes internal filenames to NFC, and strips __MACOSX clutter without recompressing payload bytes."
        )
        panel.prompt = tr(ko, "ZIP 아카이브 수복", "Repair ZIP Archive")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.zip]

        if panel.runModal() == .OK {
            for url in panel.urls {
                repairSingleZip(url: url)
            }
        }
    }

    func repairSingleZip(url: URL) {
        let ko = isKorean
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var targetPath = url.path
        if case .converted(_, _, let nfcPath) = masSafeRenameToNFC(path: targetPath, sourceType: "ZIP_NAME") {
            targetPath = nfcPath
        }
        let summary = masRewriteZipToCleanNFC(zipPath: targetPath, maxBytes: MAS_MAX_MANUAL_ZIP_BYTES)
        let baseName = (targetPath as NSString).lastPathComponent
        switch summary.disposition {
        case .patched:
            lastZipReport = tr(
                ko,
                "[\(baseName)] 수복 완료 — 0x0800 플래그 \(summary.flagsPatched)건 · 내부 파일명 NFC \(summary.filenamesNormalized)건 · macOS 정크 제거 \(summary.junkRemoved)건",
                "[\(baseName)] Repaired — \(summary.flagsPatched) flags patched (0x0800) · \(summary.filenamesNormalized) names composed to NFC · \(summary.junkRemoved) junk entries stripped"
            )
        case .alreadyClean:
            lastZipReport = tr(
                ko,
                "[\(baseName)] 이미 완벽한 Clean NFC + 0x0800 UTF-8 상태입니다.",
                "[\(baseName)] Already clean (pure NFC + 0x0800 UTF-8 verified)."
            )
        case .skippedLegacyEncoding:
            lastZipReport = tr(
                ko,
                "[\(baseName)] 비-UTF-8 레거시 인코딩(CP949 등) 아카이브 — 원본 손상 방지를 위해 무변경 보존했습니다.",
                "[\(baseName)] Legacy non-UTF-8 (e.g. CP949) archive detected — preserved untouched without corruption."
            )
        case .skippedZip64:
            lastZipReport = tr(
                ko,
                "[\(baseName)] 대용량 ZIP64/멀티디스크 아카이브 — 안전을 위해 원본 그대로 보존했습니다.",
                "[\(baseName)] Large ZIP64 / multi-disk archive — preserved untouched for safety."
            )
        case .skippedTooLarge:
            lastZipReport = tr(
                ko,
                "[\(baseName)] 2GB 초과 초대형 아카이브 — 메모리 보호를 위해 수정을 건너뛰었습니다.",
                "[\(baseName)] Archive exceeds 2 GB in-memory safety limit — skipped."
            )
        case .skippedUnreadable:
            lastZipReport = tr(
                ko,
                "[\(baseName)] 읽기 전용 경로이거나 유효한 표준 ZIP 형식이 아닙니다.",
                "[\(baseName)] Read-only location or unrecognized ZIP header format."
            )
        }
        refreshLedgerStats()
    }

    func runAIAuditAction() {
        let ko = isKorean
        var roots = bookmarks.map { $0.path }
        var tempScopedURL: URL?
        if roots.isEmpty {
            let panel = NSOpenPanel()
            panel.title = tr(ko, "AI 파이프라인 유니코드 위생 감사 대상 폴더 선택", "Select Folder for AI Pipeline Unicode Hygiene Audit")
            panel.prompt = tr(ko, "위생 감사 실행", "Run Hygiene Audit")
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let picked = panel.url else { return }
            if picked.startAccessingSecurityScopedResource() {
                tempScopedURL = picked
            }
            roots = [masStripTrailingSlash(picked.path)]
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let summary = masRunAIAudit(roots: roots)
            tempScopedURL?.stopAccessingSecurityScopedResource()
            DispatchQueue.main.async {
                self?.auditSummary = summary
            }
        }
    }

    func runPurifyTextAction() {
        let roots = bookmarks.map { $0.path }
        guard !roots.isEmpty else {
            promptAddFolders()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = masPurifyTextFilesNFC(roots: roots)
            let updatedAudit = masRunAIAudit(roots: roots)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.auditSummary = updatedAudit
                self.scanStatusLine = tr(
                    self.isKorean,
                    "본문 Strict NFC 정화 완료: 텍스트 \(res.scanned)개 검사 · \(res.modified)개 파일 정화 (자모 \(res.jamoComposed)개 결합, 호환자모·수식 보존)",
                    "Strict NFC Text Purification Complete: \(res.scanned) files scanned · \(res.modified) purified (\(res.jamoComposed) Jamo composed, 'ㅋㅋㅋ' & math intact)"
                )
                self.refreshLedgerStats()
            }
        }
    }

    func exportDualHandleManifest() {
        let ko = isKorean
        var targetRoot: String? = bookmarks.first?.path
        var tempScoped: URL?
        if targetRoot == nil {
            let openPanel = NSOpenPanel()
            openPanel.title = tr(ko, "Dual-Handle 매니페스트 추출 대상 폴더 선택", "Select Folder for Dual-Handle Manifest Export")
            openPanel.prompt = tr(ko, "폴더 선택", "Select Folder")
            openPanel.canChooseFiles = false
            openPanel.canChooseDirectories = true
            guard openPanel.runModal() == .OK, let picked = openPanel.url else { return }
            if picked.startAccessingSecurityScopedResource() { tempScoped = picked }
            targetRoot = masStripTrailingSlash(picked.path)
        }
        defer { tempScoped?.stopAccessingSecurityScopedResource() }
        guard let root = targetRoot, let jsonData = masBuildDualHandleManifestData(rootPath: root) else { return }

        let savePanel = NSSavePanel()
        savePanel.title = tr(ko, "Dual-Handle Ingress JSON 매니페스트 저장", "Export Dual-Handle Ingress JSON Manifest")
        savePanel.nameFieldStringValue = "grive-dual-handle-manifest.json"
        savePanel.allowedContentTypes = [.json]
        if savePanel.runModal() == .OK, let outURL = savePanel.url {
            let scopedOut = outURL.startAccessingSecurityScopedResource()
            defer { if scopedOut { outURL.stopAccessingSecurityScopedResource() } }
            try? jsonData.write(to: outURL, options: [.atomic])
            scanStatusLine = tr(
                ko,
                "Dual-Handle JSON 매니페스트 저장 완료: \(outURL.lastPathComponent)",
                "Exported Dual-Handle JSON Manifest: \(outURL.lastPathComponent)"
            )
        }
    }

    func runSelfTestAction() {
        let ko = isKorean
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = masRunContainerSelfTest(ko: ko)
            DispatchQueue.main.async {
                self?.selfTestReport = report
                self?.refreshLedgerStats()
            }
        }
    }

    func refreshLedgerStats() {
        auditRecords = MASAuditDatabase.shared.recentRecords(limit: 80)
        let counts = MASAuditDatabase.shared.overallCounts()
        totalConvertedCount = counts.converted
        totalZipPatchedCount = counts.zipPatched
        totalTextPurifiedCount = counts.textPurified
        totalFailedCount = counts.failed
        onStatusChange?()
    }

    // MARK: SMAppService Launch-at-Login (MAS Approved macOS 13+)

    func refreshLaunchAtLoginState() {
        let ko = isKorean
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            launchAtLoginEnabled = true
            launchAtLoginMessage = tr(ko, "활성화됨 (macOS 로그인 시 메뉴 막대 가드 자동 시작)", "Enabled (Menu Bar Guard starts automatically at macOS login)")
        case .requiresApproval:
            launchAtLoginEnabled = false
            launchAtLoginMessage = tr(ko, "시스템 설정 > 일반 > 로그인 항목에서 승인이 필요합니다.", "Approval required in System Settings > General > Login Items.")
        case .notRegistered, .notFound:
            launchAtLoginEnabled = false
            launchAtLoginMessage = tr(ko, "비활성화됨 (필요 시 언제든 켤 수 있습니다)", "Disabled (enable anytime to start automatically at login)")
        @unknown default:
            launchAtLoginEnabled = false
            launchAtLoginMessage = tr(ko, "상태 확인 불가", "Status unavailable")
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let ko = isKorean
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginState()
        } catch {
            refreshLaunchAtLoginState()
            launchAtLoginMessage = tr(
                ko,
                "로그인 항목 설정 안내: /Applications 폴더에 설치된 상태에서 전환할 수 있습니다.",
                "Note: Launch at Login requires the app to reside in /Applications."
            )
        }
    }
}

// MARK: - Design Tokens (xsDesignSystems High-Contrast Native macOS Surface)

private enum MASTheme {
    static let teal = Color(red: 0.075, green: 0.306, blue: 0.369)      // #134E5E
    static let crimson = Color(red: 0.706, green: 0.239, blue: 0.090)   // #B43D17
    static let emerald = Color(red: 0.059, green: 0.463, blue: 0.431)   // #0F766E
}

// MARK: - Main SwiftUI Dashboard Window (Bilingual KO / EN)

enum MASNavigationSection: String, CaseIterable, Identifiable {
    case vault
    case aiHygiene
    case selfTestLedger
    case settings

    var id: String { rawValue }

    func title(ko: Bool) -> String {
        switch self {
        case .vault: return tr(ko, "보호 금고 · 실시간 감시", "Protected Vault & Watcher")
        case .aiHygiene: return tr(ko, "AI 위생 감사 · 본문 정화", "AI Hygiene & Text Purifier")
        case .selfTestLedger: return tr(ko, "POSIX 자가진단 · 감사 원장", "POSIX Self-Test & Ledger")
        case .settings: return tr(ko, "메뉴 막대 · 환경설정", "Menu Bar & Preferences")
        }
    }

    var symbolName: String {
        switch self {
        case .vault: return "shield.lefthalf.filled.badge.checkmark"
        case .aiHygiene: return "cpu"
        case .selfTestLedger: return "checkmark.seal"
        case .settings: return "menubar.rectangle"
        }
    }
}

struct MASMainDashboardView: View {
    @ObservedObject var engine = MASVaultEngine.shared
    @State private var selectedSection: MASNavigationSection = .vault
    @State private var isDropTargeted: Bool = false

    private var ko: Bool { engine.isKorean }

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(MASTheme.teal)
                            .frame(width: 38, height: 38)
                        Text("한")
                            .font(.system(size: 20, weight: .heavy, design: .rounded))
                            .foregroundColor(.white)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr(ko, "Grive한글가드", "GriveHangulGuard"))
                            .font(.system(size: 15, weight: .bold))
                        Text("Mac App Store v\(MAS_ENGINE_VERSION)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)

                List(MASNavigationSection.allCases, selection: $selectedSection) { section in
                    Label(section.title(ko: ko), systemImage: section.symbolName)
                        .font(.system(size: 13, weight: .medium))
                        .tag(section)
                }
                .listStyle(.sidebar)

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(engine.isWatching && !engine.bookmarks.isEmpty ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(engine.bookmarks.isEmpty
                             ? tr(ko, "보호 폴더 대기 중", "Waiting for Protected Folders")
                             : (engine.isWatching
                                ? tr(ko, "FSEvents 실시간 방어 중 (\(engine.bookmarks.count)개)", "Live FSEvents Active (\(engine.bookmarks.count) Folders)")
                                : tr(ko, "실시간 감시 일시중지됨", "Live Watcher Paused")))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    Text("Strict NFC · 0x0800 Clean ZIP · Zero Network")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 245, max: 270)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    topMetricsBanner
                    switch selectedSection {
                    case .vault:
                        vaultSectionView
                    case .aiHygiene:
                        aiHygieneSectionView
                    case .selfTestLedger:
                        selfTestAndLedgerSectionView
                    case .settings:
                        settingsSectionView
                    }
                }
                .padding(24)
            }
            .frame(minWidth: 680, minHeight: 560)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
    }

    // MARK: Top Metrics Banner

    private var topMetricsBanner: some View {
        HStack(spacing: 12) {
            metricCard(
                title: tr(ko, "보호 금고 폴더", "Protected Folders"),
                value: ko ? "\(engine.bookmarks.count)개" : "\(engine.bookmarks.count)",
                subtitle: engine.isWatching ? tr(ko, "실시간 FSEvents 활성", "Security-Scoped Bookmarks") : tr(ko, "일시중지됨", "Paused"),
                accent: MASTheme.teal
            )
            metricCard(
                title: tr(ko, "파일명 NFC 결합", "Filenames Composed"),
                value: ko ? "\(engine.totalConvertedCount)건" : "\(engine.totalConvertedCount)",
                subtitle: tr(ko, "POSIX 원자적 2단계 치환", "2-Step Atomic POSIX Rename"),
                accent: MASTheme.emerald
            )
            metricCard(
                title: tr(ko, "ZIP 0x0800 수복", "ZIPs Repaired (0x0800)"),
                value: ko ? "\(engine.totalZipPatchedCount)건" : "\(engine.totalZipPatchedCount)",
                subtitle: tr(ko, "재압축 없는 헤더 패치", "Zero Payload Recompression"),
                accent: MASTheme.teal
            )
            metricCard(
                title: tr(ko, "AI 본문 NFC 정화", "AI Text Purified"),
                value: ko ? "\(engine.totalTextPurifiedCount)건" : "\(engine.totalTextPurifiedCount)",
                subtitle: tr(ko, "호환자모·수식 100% 보존", "Preserves 'ㅋㅋㅋ' & Math"),
                accent: MASTheme.emerald
            )
        }
    }

    private func metricCard(title: String, value: String, subtitle: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundColor(accent)
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    // MARK: Section 1 — Protected Folder Vault & ZIP Repair

    private var vaultSectionView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tr(ko, "보안 범위 북마크 보호 금고 (Security-Scoped Vault)", "Security-Scoped Bookmark Vault"))
                            .font(.system(size: 16, weight: .bold))
                        Text(tr(
                            ko,
                            "사용자가 직접 승인한 작업 폴더, iCloud Drive, 외장·네트워크 볼륨을 Apple App Sandbox 내에서 영구 보호합니다.",
                            "Bypasses Cocoa path illusions via raw POSIX opendir/readdir byte inspection while respecting cloud-evicted SF_DATALESS stubs."
                        ))
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(action: { engine.promptAddFolders() }) {
                        Label(tr(ko, "보호 폴더 추가", "Add Protected Folder"), systemImage: "folder.badge.plus")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MASTheme.teal)
                }

                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(
                            isDropTargeted ? MASTheme.teal : Color.secondary.opacity(0.32),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.2, dash: [6, 4])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(isDropTargeted ? MASTheme.teal.opacity(0.08) : Color.primary.opacity(0.02))
                        )
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 22))
                            .foregroundColor(MASTheme.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr(ko, "작업 폴더 또는 .zip 압축 파일을 이곳에 드래그 앤 드롭하세요", "Drag & Drop Project Folders or .zip Archives Here"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(tr(
                                ko,
                                "폴더는 실시간 FSEvents 보호 금고에 즉시 등록되며, ZIP 파일은 페이로드 손상 없이 UTF-8(0x0800) + NFC로 즉시 수복됩니다.",
                                "Folders join real-time FSEvents protection across restarts; .zip files receive instant UTF-8 (0x0800) + NFC header repair."
                            ))
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    .padding(14)
                }
                .frame(minHeight: 68)

                HStack(spacing: 10) {
                    Button(action: { engine.runBatchScanAll(dryRun: false) }) {
                        Label(tr(ko, "전체 보호 폴더 즉시 전수 수복", "Repair All Protected Folders"), systemImage: "bolt.shield.fill")
                    }
                    .disabled(engine.isScanning)

                    Button(action: { engine.runBatchScanAll(dryRun: true) }) {
                        Label(tr(ko, "미리보기 진단 (Dry-Run)", "Dry-Run Scan"), systemImage: "magnifyingglass")
                    }
                    .disabled(engine.isScanning)

                    Button(action: { engine.promptRepairZipArchives() }) {
                        Label(tr(ko, "ZIP 아카이브 0x0800 수복...", "Repair ZIP (0x0800)..."), systemImage: "doc.zipper")
                    }

                    Spacer()

                    Toggle(tr(ko, "실시간 감시", "Live Guard"), isOn: Binding(
                        get: { engine.isWatching },
                        set: { _ in engine.toggleWatching() }
                    ))
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5, weight: .semibold))
                }

                if engine.isScanning {
                    ProgressView(value: engine.scanProgress)
                        .tint(MASTheme.teal)
                }

                Text(engine.scanStatusLine)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)

                if !engine.lastZipReport.isEmpty {
                    Text(engine.lastZipReport)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(MASTheme.teal)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(MASTheme.teal.opacity(0.08)))
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

            VStack(alignment: .leading, spacing: 10) {
                Text(tr(ko, "등록된 보호 폴더 (\(engine.bookmarks.count))", "Protected Folders (\(engine.bookmarks.count))"))
                    .font(.system(size: 14, weight: .bold))

                if engine.bookmarks.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.badge.questionmark")
                            .font(.system(size: 20))
                            .foregroundColor(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tr(ko, "아직 등록된 폴더가 없습니다.", "No folders added yet."))
                                .font(.system(size: 13, weight: .semibold))
                            Text(tr(
                                ko,
                                "상단 [보호 폴더 추가] 버튼을 눌러 Desktop, Documents, Downloads, iCloud Drive, CloudStorage 폴더를 선택하거나, 좌측 [POSIX 자가진단] 탭에서 즉시 엔진 검증을 실행해 보세요.",
                                "Click [Add Protected Folder] above to authorize Desktop, Documents, Downloads, iCloud Drive, or external folders—or open [POSIX Self-Test & Ledger] on the left for instant zero-setup verification."
                            ))
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                        }
                    }
                    .padding(14)
                } else {
                    ForEach(engine.bookmarks) { item in
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill.badge.gearshape")
                                .foregroundColor(MASTheme.teal)
                                .font(.system(size: 18))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayName)
                                    .font(.system(size: 13, weight: .bold))
                                Text(item.path)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button(tr(ko, "즉시 스캔", "Scan Now")) {
                                engine.runBatchScan(paths: [item.path], dryRun: false)
                            }
                            .controlSize(.small)

                            Button(tr(ko, "Finder 열기", "Reveal")) {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                            }
                            .controlSize(.small)

                            Button(role: .destructive) {
                                engine.removeBookmark(item)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .controlSize(.small)
                            .help(tr(ko, "보호 목록에서 제거 (원본 폴더는 삭제되지 않습니다)", "Remove from Protected Vault (does not delete files on disk)"))
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
                    }
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        }
    }

    // MARK: Section 2 — AI Pipeline Hygiene & Live Unicode Forensics Lab

    private var aiHygieneSectionView: some View {
        let nfcStr = masToStrictNFC(engine.labInputText)
        let nfdStr = masToCanonicalNFD(engine.labInputText)
        let nfcBytes = Array(nfcStr.utf8)
        let nfdBytes = Array(nfdStr.utf8)
        let inflationPct = nfcBytes.isEmpty ? 0 : Int(round((Double(nfdBytes.count - nfcBytes.count) / Double(nfcBytes.count)) * 100.0))
        let nfkcSensitive = masHasNFKCSensitiveChars(engine.labInputText)

        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(tr(ko, "AI 파이프라인 유니코드 위생 감사 & Strict NFC 본문 정화", "AI Pipeline Unicode Hygiene Audit & Strict NFC Purifier"))
                        .font(.system(size: 16, weight: .bold))
                    Text(tr(
                        ko,
                        "LLM 토크나이저(BBPE) 비용 팽창(+94%), RAG 검색 누락, [가-힣]+ 정규식 우회를 유발하는 NFD 자모 분리를 검출하고 호환자모(ㅋㅋㅋ)·수식(²) 손상 없이 정화합니다.",
                        "Detects decomposed Conjoining Jamo (U+1100..U+11FF) that inflate BBPE token counts and degrade RAG recall, purifying text via Strict NFC without NFKC corruption of 'ㅋㅋㅋ' or 'E=mc²'."
                    ))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                }

                HStack(spacing: 10) {
                    Button(action: { engine.runAIAuditAction() }) {
                        Label(tr(ko, "AI 위생 감사 실행", "Run AI Hygiene Audit"), systemImage: "stethoscope")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MASTheme.teal)

                    Button(action: { engine.runPurifyTextAction() }) {
                        Label(tr(ko, "본문 텍스트 Strict NFC 원자적 정화", "Purify Text (Strict NFC)"), systemImage: "wand.and.stars")
                    }

                    Button(action: { engine.exportDualHandleManifest() }) {
                        Label(tr(ko, "Dual-Handle JSON 매니페스트 내보내기...", "Export Dual-Handle JSON..."), systemImage: "square.and.arrow.up")
                    }
                }

                if let summary = engine.auditSummary {
                    Divider()
                    HStack(spacing: 16) {
                        Label(
                            summary.isClean
                                ? tr(ko, "AI 파이프라인 무결성 통과 (NFD 오염 0건)", "AI Corpus Audit Clean (0 NFD Issues)")
                                : tr(ko, "NFD 오염 감지됨 — 정화 권장", "Decomposed NFD Detected — Purification Recommended"),
                            systemImage: summary.isClean ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(summary.isClean ? MASTheme.emerald : MASTheme.crimson)
                        Spacer()
                        Text(tr(
                            ko,
                            "검사 항목 \(summary.totalEntries)개 · 텍스트 \(summary.textFilesScanned)개 · Dataless 제외 \(summary.skippedDataless)개",
                            "\(summary.totalEntries) entries · \(summary.textFilesScanned) text files · \(summary.skippedDataless) dataless skipped"
                        ))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    }

                    HStack(spacing: 12) {
                        auditStatPill(tr(ko, "NFD 파일명", "NFD Filenames"), "\(summary.nfdFilenames)", warn: summary.nfdFilenames > 0)
                        auditStatPill(tr(ko, "[가-힣]+ 우회 위험", "[가-힣]+ Regex Bypasses"), "\(summary.regexBypassFilenames)", warn: summary.regexBypassFilenames > 0)
                        auditStatPill(tr(ko, "NFD 본문 (조합 자모)", "NFD Text (Jamo)"), "\(summary.nfdContentFiles) (\(summary.conjoiningJamoScalars))", warn: summary.nfdContentFiles > 0)
                        auditStatPill(tr(ko, "NFKC 민감 파일 보호", "NFKC-Sensitive Files"), "\(summary.nfkcSensitiveFiles)", warn: false)
                    }

                    if !summary.sampleFindings.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(summary.sampleFindings.prefix(8), id: \.self) { line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(MASTheme.crimson)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(MASTheme.crimson.opacity(0.07)))
                    }
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(tr(ko, "실시간 유니코드 UTF-8 바이트 & NFKC 비파괴 검증 실험실", "Live UTF-8 Byte & NFKC Non-Destructive Forensics Playground"))
                        .font(.system(size: 14.5, weight: .bold))
                    Spacer()
                    Button(tr(ko, "기본 예제 복원", "Reset Sample")) {
                        engine.labInputText = "한글가드_AI보고서_ㅋㅋㅋ_E=mc².md"
                    }
                    .controlSize(.small)
                }

                TextField(tr(ko, "분석할 파일명 또는 한국어 문장을 입력하세요", "Type any Korean filename or text to inspect UTF-8 bytes"), text: $engine.labInputText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tr(
                            ko,
                            "Strict NFC 완성형 (\(nfcBytes.count) UTF-8 Bytes · [가-힣] 음절 \(masCountHangulSyllables(nfcStr))개)",
                            "Strict NFC Precomposed (\(nfcBytes.count) UTF-8 Bytes · \(masCountHangulSyllables(nfcStr)) [가-힣] Syllables Matched)"
                        ))
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(MASTheme.emerald)
                        Text(masBytesToHex(Array(nfcBytes.prefix(36))) + (nfcBytes.count > 36 ? " ..." : ""))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(MASTheme.emerald.opacity(0.08)))

                    VStack(alignment: .leading, spacing: 5) {
                        Text(tr(
                            ko,
                            "macOS NFD 분리형 (\(nfdBytes.count) UTF-8 Bytes · +\(inflationPct)% · [가-힣] 음절 \(masCountHangulSyllables(nfdStr))개)",
                            "macOS NFD Decomposed (\(nfdBytes.count) UTF-8 Bytes · +\(inflationPct)% Inflation · \(masCountHangulSyllables(nfdStr)) Syllables Matched)"
                        ))
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(MASTheme.crimson)
                        Text(masBytesToHex(Array(nfdBytes.prefix(36))) + (nfdBytes.count > 36 ? " ..." : ""))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(MASTheme.crimson.opacity(0.08)))
                }

                Text(nfkcSensitive
                     ? tr(ko,
                          "NFKC 민감 문자(호환자모 'ㅋㅋㅋ' 또는 위첨자 수식 '²' / 원문자) 감지됨: Grive한글가드는 NFKC를 절대 사용하지 않고 Strict NFC만 적용하여 원문 의미를 100% 보존합니다.",
                          "NFKC-sensitive characters ('ㅋㅋㅋ' U+314B or superscript '²' / circled digits) detected: GriveHangulGuard never uses destructive NFKC, preserving 100% semantic fidelity via Strict NFC.")
                     : tr(ko,
                          "Strict NFC 정규화 완료: 모든 한글 음절이 표준 U+AC00..U+D7A3 3바이트 완성형으로 정렬됩니다.",
                          "Strict NFC verified: every Hangul syllable aligns to canonical 3-byte U+AC00..U+D7A3 precomposed UTF-8."))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        }
    }

    private func auditStatPill(_ label: String, _ value: String, warn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(warn ? MASTheme.crimson : .primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
    }

    // MARK: Section 3 — Container-Safe POSIX Round-Trip Self-Test & SQLite Audit Ledger

    private var selfTestAndLedgerSectionView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tr(ko, "컨테이너 안전 POSIX 왕복 자가진단 (Ground-Truth Self-Test)", "In-Container POSIX Round-Trip Self-Test"))
                            .font(.system(size: 16, weight: .bold))
                        Text(tr(
                            ko,
                            "외부 폴더 권한 없이도 앱 샌드박스 임시 컨테이너 내에서 원시 NFD 생성 -> 파일시스템 착시 검증 -> POSIX 원자적 치환 -> ZIP 0x0800 헤더 패치 -> NFKC 면역성을 즉시 실측합니다.",
                            "Verifies raw NFD creation -> filesystem lookup probe -> 2-step atomic POSIX NFC swap -> structural 0x0800 ZIP patch -> NFKC immunity inside the sandbox temporary container with zero external folder setup."
                        ))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(action: { engine.runSelfTestAction() }) {
                        Label(tr(ko, "POSIX 왕복 자가진단 실행", "Run POSIX Round-Trip Self-Test"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MASTheme.teal)
                }

                if let report = engine.selfTestReport {
                    HStack(spacing: 8) {
                        Image(systemName: report.passed ? "checkmark.seal.fill" : "xmark.octagon.fill")
                            .foregroundColor(report.passed ? MASTheme.emerald : MASTheme.crimson)
                        Text(report.passed
                             ? tr(ko, "5단계 커널·아카이브·유니코드 무결성 검증 100% 통과", "5 / 5 PASS — Kernel, Structural ZIP & Strict NFC Invariants Verified")
                             : tr(ko, "자가진단 항목 일부 확인 필요", "One or more self-test checks require attention"))
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(report.passed ? MASTheme.emerald : MASTheme.crimson)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(report.details, id: \.self) { line in
                            Text(line)
                                .font(.system(size: 11.5, design: .monospaced))
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(MASTheme.emerald.opacity(0.08)))
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(tr(ko, "로컬 SQLite3 감사 원장 (최근 \(engine.auditRecords.count)건)", "Local SQLite3 Audit Ledger (Recent \(engine.auditRecords.count))"))
                        .font(.system(size: 14.5, weight: .bold))
                    Spacer()
                    Button(tr(ko, "새로고침", "Refresh")) { engine.refreshLedgerStats() }
                        .controlSize(.small)
                }

                if engine.auditRecords.isEmpty {
                    Text(tr(
                        ko,
                        "아직 기록된 변환 이력이 없습니다. 상단 [POSIX 왕복 자가진단 실행] 또는 폴더 스캔을 실행하면 모든 원자적 치환 영수증이 로컬 SQLite3에 기록됩니다.",
                        "No audit receipts yet. Click [Run POSIX Round-Trip Self-Test] above or scan a folder to record atomic normalization receipts in local SQLite3."
                    ))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
                } else {
                    ForEach(engine.auditRecords.prefix(25)) { rec in
                        HStack(spacing: 10) {
                            Text(rec.sourceType)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 4).fill(MASTheme.teal.opacity(0.14)))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(rec.originalName) -> \(rec.targetName)")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                Text(rec.originalPath)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Text(rec.status)
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(rec.status == "SUCCESS" ? MASTheme.emerald : MASTheme.crimson)
                        }
                        .padding(.vertical, 4)
                        Divider()
                    }
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        }
    }

    // MARK: Section 4 — Menu Bar Guard, Language & SMAppService Settings

    private var settingsSectionView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                Text(tr(ko, "시스템 통합 · 언어 · 자동 실행 설정", "System Integration, Language & Startup Preferences"))
                    .font(.system(size: 16, weight: .bold))

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr(ko, "인터페이스 언어 (Interface Language)", "Interface Language"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(tr(ko, "macOS 시스템 언어를 자동 감지하며 즉시 전환할 수 있습니다.", "Automatically follows macOS language or switches immediately."))
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $engine.languagePreference) {
                        ForEach(MASLanguagePreference.allCases) { pref in
                            Text(pref.label).tag(pref)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 260)
                }

                Divider()

                Toggle(isOn: Binding(
                    get: { engine.launchAtLoginEnabled },
                    set: { engine.setLaunchAtLogin($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr(ko, "macOS 로그인 시 자동 시작 (SMAppService)", "Launch at macOS Login (SMAppService)"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(engine.launchAtLoginMessage)
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    }
                }
                .toggleStyle(.switch)

                Divider()

                Toggle(isOn: $engine.autoCleanZip) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr(ko, "감시 폴더 내 신규 ZIP 아카이브 자동 0x0800 + NFC 수복 (Auto-Clean ZIP)", "Auto-Clean New ZIP Archives in Watched Folders (0x0800 + NFC)"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(tr(
                            ko,
                            "Finder 등에서 압축한 .zip 파일(512MB 이하 자동, 수동 최대 2GB 무복사 mmap)에 UTF-8 플래그(0x0800)를 주입하고 __MACOSX · .DS_Store 정크를 제거합니다.",
                            "Injects Bit 11 (0x0800) UTF-8 flags via zero-copy mmap (auto <= 512 MB, manual <= 2 GB) and strips __MACOSX / .DS_Store clutter."
                        ))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    }
                }
                .toggleStyle(.switch)

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text(tr(ko, "메뉴 막대 상주 가드 안내", "Menu Bar Guard Behavior"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(tr(
                        ko,
                        "메인 대시보드 창을 닫아도(⌘W) 우측 상단 macOS 메뉴 막대의 '한' 아이콘에서 실시간 FSEvents 감시가 계속 작동합니다. 완전히 종료하려면 '종료(⌘Q)'를 선택하세요.",
                        "Closing the dashboard window (⌘W) keeps real-time FSEvents protection running from the '한' icon in the macOS menu bar. Choose Quit (⌘Q) to exit completely."
                    ))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

            VStack(alignment: .leading, spacing: 8) {
                Text(tr(ko, "Apple App Sandbox & 개인정보 보호 선언", "Apple App Sandbox & Zero-Data Privacy Declaration"))
                    .font(.system(size: 14.5, weight: .bold))
                Text(tr(
                    ko,
                    "• 네트워크 통신 0 바이트: 외부 서버 전송, 분석 SDK, 텔레메트리가 전혀 포함되지 않은 100% 온디바이스 네이티브 엔진입니다.",
                    "• Zero Network Bytes: Zero network entitlements, zero analytics SDKs, and zero telemetry—100% on-device native execution."
                ))
                .font(.system(size: 12))
                Text(tr(
                    ko,
                    "• 범용 볼륨 호환성: APFS, HFS+, iCloud Drive, CloudStorage, 외장 ExFAT 및 SMB/NAS 마운트를 안전하게 지원합니다.",
                    "• Universal Volume Compatibility: Safely supports APFS, HFS+, iCloud Drive, CloudStorage, external ExFAT drives, and SMB/NAS shares."
                ))
                .font(.system(size: 12))
                Text("• SQLite3 Ledger: \(MASAuditDatabase.shared.dbURL.path)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        }
    }

    // MARK: Drag & Drop Handler

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let resolvedURL: URL? = {
                    if let data = item as? Data {
                        return URL(dataRepresentation: data, relativeTo: nil)
                    }
                    return item as? URL
                }()
                if let url = resolvedURL {
                    DispatchQueue.main.async {
                        engine.addFolderURLs([url])
                    }
                }
            }
        }
        return accepted
    }
}

// MARK: - AppKit AppDelegate (Main Window + Menu Bar NSStatusItem + Standard NSMenu)

final class MASAppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindow: NSWindow?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildStandardMainMenu()
        setupStatusBarItem()
        openOrFocusMainWindow()

        MASVaultEngine.shared.onStatusChange = { [weak self] in
            DispatchQueue.main.async {
                self?.updateWindowTitle()
                self?.buildStandardMainMenu()
                self?.rebuildStatusBarMenu()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openOrFocusMainWindow()
        }
        return true
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        MASVaultEngine.shared.addFolderURLs(urls)
        openOrFocusMainWindow()
    }

    private func updateWindowTitle() {
        let ko = MASVaultEngine.shared.isKorean
        mainWindow?.title = tr(
            ko,
            "Grive한글가드 — AI 시대 유니코드 NFC & Clean ZIP 방어 엔진",
            "GriveHangulGuard — Unicode Strict NFC & Clean ZIP (0x0800) Guard"
        )
    }

    @objc func openOrFocusMainWindow() {
        if mainWindow == nil {
            let hosting = NSHostingController(rootView: MASMainDashboardView())
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.minSize = NSSize(width: 900, height: 600)
            win.contentViewController = hosting
            win.isReleasedWhenClosed = false
            win.center()
            mainWindow = win
            updateWindowTitle()
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Menu Bar Guard (NSStatusItem)

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.title = "한"
            btn.toolTip = "GriveHangulGuard — Strict NFC & Clean ZIP Guard"
        }
        statusItem = item
        rebuildStatusBarMenu()
    }

    private func rebuildStatusBarMenu() {
        guard let item = statusItem else { return }
        let engine = MASVaultEngine.shared
        let ko = engine.isKorean
        let menu = NSMenu()

        let statusText: String
        if engine.bookmarks.isEmpty {
            statusText = tr(ko, "보호 대기 중 (폴더를 추가해 주세요)", "Idle (Add folders to start protection)")
        } else if engine.isWatching {
            statusText = tr(ko, "실시간 FSEvents 감시 중 (\(engine.bookmarks.count)개 폴더)", "Live FSEvents Active (\(engine.bookmarks.count) folders)")
        } else {
            statusText = tr(ko, "실시간 감시 일시중지됨", "Live Watcher Paused")
        }
        let header = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let statsLine = NSMenuItem(
            title: tr(
                ko,
                "누적 NFC 결합 \(engine.totalConvertedCount)건 · ZIP 패치 \(engine.totalZipPatchedCount)건",
                "Composed \(engine.totalConvertedCount) NFC · Repaired \(engine.totalZipPatchedCount) ZIPs"
            ),
            action: nil,
            keyEquivalent: ""
        )
        statsLine.isEnabled = false
        menu.addItem(statsLine)
        menu.addItem(.separator())

        let openItem = NSMenuItem(title: tr(ko, "대시보드 열기", "Open Dashboard"), action: #selector(openOrFocusMainWindow), keyEquivalent: "d")
        openItem.target = self
        menu.addItem(openItem)

        let addFolderItem = NSMenuItem(title: tr(ko, "보호 폴더 추가...", "Add Protected Folder..."), action: #selector(menuAddFolder), keyEquivalent: "o")
        addFolderItem.target = self
        menu.addItem(addFolderItem)

        let scanItem = NSMenuItem(title: tr(ko, "전체 보호 폴더 즉시 수복", "Repair All Protected Folders"), action: #selector(menuScanAll), keyEquivalent: "r")
        scanItem.target = self
        menu.addItem(scanItem)

        let zipItem = NSMenuItem(title: tr(ko, "ZIP 아카이브 0x0800 수복...", "Repair ZIP Archive (0x0800)..."), action: #selector(menuRepairZip), keyEquivalent: "")
        zipItem.target = self
        menu.addItem(zipItem)

        let toggleTitle = engine.isWatching
            ? tr(ko, "실시간 감시 일시중지", "Pause Live Watcher")
            : tr(ko, "실시간 감시 재개", "Resume Live Watcher")
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(menuToggleWatch), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: tr(ko, "Grive한글가드 종료", "Quit GriveHangulGuard"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        item.menu = menu
    }

    @objc private func menuAddFolder() {
        openOrFocusMainWindow()
        MASVaultEngine.shared.promptAddFolders()
    }

    @objc private func menuScanAll() {
        MASVaultEngine.shared.runBatchScanAll(dryRun: false)
    }

    @objc private func menuRepairZip() {
        openOrFocusMainWindow()
        MASVaultEngine.shared.promptRepairZipArchives()
    }

    @objc private func menuToggleWatch() {
        MASVaultEngine.shared.toggleWatching()
    }

    // MARK: Standard macOS Menu Bar (Apple HIG Required, Bilingual)

    private func buildStandardMainMenu() {
        let ko = MASVaultEngine.shared.isKorean
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu
        appMenu.addItem(withTitle: tr(ko, "Grive한글가드에 관하여", "About GriveHangulGuard"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: tr(ko, "Grive한글가드 가리기", "Hide GriveHangulGuard"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: tr(ko, "기타 가리기", "Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: tr(ko, "모두 보기", "Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: tr(ko, "Grive한글가드 종료", "Quit GriveHangulGuard"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: tr(ko, "파일", "File"))
        fileMenuItem.submenu = fileMenu
        let addFolder = NSMenuItem(title: tr(ko, "보호 폴더 추가...", "Add Protected Folder..."), action: #selector(menuAddFolder), keyEquivalent: "o")
        addFolder.target = self
        fileMenu.addItem(addFolder)
        let scanNow = NSMenuItem(title: tr(ko, "전체 보호 폴더 즉시 스캔", "Scan All Protected Folders"), action: #selector(menuScanAll), keyEquivalent: "r")
        scanNow.target = self
        fileMenu.addItem(scanNow)
        let zipFix = NSMenuItem(title: tr(ko, "ZIP 아카이브 0x0800 수복...", "Repair ZIP Archive (0x0800)..."), action: #selector(menuRepairZip), keyEquivalent: "Z")
        zipFix.keyEquivalentModifierMask = [.command, .shift]
        zipFix.target = self
        fileMenu.addItem(zipFix)
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: tr(ko, "창 닫기", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: tr(ko, "편집", "Edit"))
        editMenuItem.submenu = editMenu
        editMenu.addItem(withTitle: tr(ko, "실행 취소", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: tr(ko, "실행 복귀", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: tr(ko, "오려두기", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: tr(ko, "복사하기", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: tr(ko, "붙여넣기", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: tr(ko, "모두 선택", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: tr(ko, "윈도우", "Window"))
        windowMenuItem.submenu = windowMenu
        let showMain = NSMenuItem(title: tr(ko, "메인 대시보드 보기", "Show Main Dashboard"), action: #selector(openOrFocusMainWindow), keyEquivalent: "0")
        showMain.target = self
        windowMenu.addItem(showMain)
        windowMenu.addItem(withTitle: tr(ko, "최소화", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: tr(ko, "확대/축소", "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }
}

// MARK: - Application Entrypoint

@main
struct GriveHangulGuardMASEntry {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--mas-self-test"), idx + 1 < args.count {
            let code = masRunHeadlessVerificationCLI(targetDir: args[idx + 1])
            Darwin.exit(code)
        }

        let app = NSApplication.shared
        let delegate = MASAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
