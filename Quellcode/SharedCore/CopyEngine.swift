import Foundation
import Darwin
import CryptoKit
import AppKit

struct Job: Codable, Identifiable, Sendable {
    var id = UUID(); var name = "Neuer Auftrag"; var sources: [String] = []; var target = ""; var mode = "Ergänzen"; var filters = ""; var verify = true; var retries = 2; var daily = false; var hour = 20; var minute = 0; var nasAddress: String?; var nasIdentity: String?; var warningGB: Int?; var warningPercent: Int?; var selectedPaths: [String]?; var postCompare: Bool?; var explorerRoots: Bool?; var sourceMounts: [String: String]?; var destinationNames: [String: String]?; var cleanupVersion: Int?
}
// Only a single selected directory may be copied into its own immediate root.
// Publication uses an exclusive rename from a staging directory excluded by walk().
func explorerSelfCopy(_ source: URL, _ target: URL, count: Int, customNames: Bool) -> Bool {
    count == 1 && !customNames && source.path == target.path && source.path != "/"
}
struct LightProfile: Codable, Identifiable {
    var id = UUID(); var name: String; var sources: [String]; var target: String; var identity: String; var filters: String
}
struct RecoveryState: Codable { var active: Job?; var waiting: [Job] }
struct Record: Codable, Identifiable { var id = UUID(); var date = Date(); var name: String; var result: String; var log: String; var written: Int64? = nil; var duration: Double? = nil; var succeeded: Bool? = nil }
struct ProgressInfo: Sendable { var total: Int64 = 0; var bytes: Int64 = 0; var verifiedBytes: Int64 = 0; var count = 0; var done = 0; var skipped = 0; var current = ""; var speed = 0.0; var message = "Bereit"; var free: Int64?; var capacity: Int64?; var nasStatus = "" }
struct CopyConflict: LocalizedError { let detail: String; var errorDescription: String? { detail } }
struct CopyFailure: LocalizedError { var detail: String; var errorDescription: String? { detail } }
final class Control: @unchecked Sendable {
    private let lock = NSCondition(); private var paused = false; private var cancelled = false
    func pause(_ value: Bool) { lock.lock(); paused = value; lock.broadcast(); lock.unlock() }
    func cancel() { lock.lock(); cancelled = true; lock.broadcast(); lock.unlock() }
    func check() throws { lock.lock(); defer { lock.unlock() }; while paused && !cancelled { lock.wait() }; if cancelled { throw CopyFailure(detail: "Abgebrochen") } }
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}
// Use the kernel mount identity, not merely the /Volumes folder name.
func mountIdentity(_ path: String) -> String? {
    var info = statfs()
    guard path.withCString({ statfs($0, &info) }) == 0 else { return nil }
    let source = withUnsafeBytes(of: &info.f_mntfromname) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    let kind = withUnsafeBytes(of: &info.f_fstypename) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    return kind + ":" + source
}
func smbURL(_ address: String?) -> URL? {
    guard let address = address, let url = URL(string: address), url.scheme?.lowercased() == "smb", url.host != nil, url.user == nil, url.password == nil, !url.path.isEmpty, url.path != "/" else { return nil }
    return url
}
// Single-slot mailbox: a stalled UI cannot accumulate thousands of progress closures.
final class ProgressMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: ProgressInfo?
    func put(_ value: ProgressInfo) { lock.lock(); latest = value; lock.unlock() }
    func take() -> ProgressInfo? { lock.lock(); defer { lock.unlock() }; let value = latest; latest = nil; return value }
}
struct CreatedCopyDirectory: Codable {
    let path: String
    let device: Int64
    let inode: UInt64
}
func copyJournalFolder() -> URL {
    #if FOLDERCOPY_TESTS
    if let testRoot = ProcessInfo.processInfo.environment["FOLDERCOPY_TEST_JOURNAL"], !testRoot.isEmpty { return URL(fileURLWithPath: testRoot) }
    #endif
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FolderCopyLight").appendingPathComponent("copy-safety")
}
func copyDirectoryJournal(_ job: Job) -> URL { copyJournalFolder().appendingPathComponent(job.id.uuidString + ".directories.jsonl") }
func copyIdentity(_ path: String) -> CreatedCopyDirectory? {
    var st = stat()
    guard path.withCString({ Darwin.lstat($0, &st) }) == 0 else { return nil }
    return CreatedCopyDirectory(path: path, device: Int64(st.st_dev), inode: UInt64(st.st_ino))
}
struct DirectCopyOwner: Codable {
    let jobID: UUID
    let file: CreatedCopyDirectory
    let temporary: CreatedCopyDirectory
}
struct CompletedCopyFile: Codable {
    let file: CreatedCopyDirectory
    let digest: String
    let size: Int64
    let modified: Date?
}
func sameCopyIdentity(_ a: CreatedCopyDirectory, _ b: CreatedCopyDirectory?) -> Bool {
    guard let b = b else { return false }
    return a.path == b.path && a.device == b.device && a.inode != 0 && a.inode == b.inode
}
func copyDigestString(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
func copyFileJournal(_ job: Job) -> URL { copyJournalFolder().appendingPathComponent(job.id.uuidString + ".files.jsonl") }
func appendCopyJournal<T: Encodable>(_ value: T, to url: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: copyJournalFolder(), withIntermediateDirectories: true)
    if !fm.fileExists(atPath: url.path) { _ = fm.createFile(atPath: url.path, contents: nil) }
    let h = try FileHandle(forWritingTo: url); defer { try? h.close() }
    try h.seekToEnd(); var line = try JSONEncoder().encode(value); line.append(10)
    try h.write(contentsOf: line); try h.synchronize()
}
func directOwnerURL(_ marker: URL) -> URL { marker.appendingPathExtension("owner") }
func directCopyMarker(_ dst: URL) -> URL {
    let key = SHA256.hash(data: Data(dst.path.utf8)).map { String(format: "%02x", $0) }.joined()
    return copyJournalFolder().appendingPathComponent(key + ".direct-pending")
}
final class CopyEngine {
    // Per-worker capability cache: never persisted across jobs or reconnects.
    private var publication = NASPublicationPolicy()
    private var publicationGeneration = 0
    let fm = FileManager.default; let job: Job; let recovering: Bool; let control: Control; let report: (ProgressInfo)->Void; let log: (String)->Void
    var p = ProgressInfo(); var last = Date(); var lastBytes: Int64 = 0; var errors = 0; var skipped = 0; var targetVolume: URL?; var targetRoot: URL?; var networkTarget = false; var lastMountCheck = Date.distantPast; var transferred: Int64 = 0; var expectedIdentity: String?; var lastSpaceCheck = Date.distantPast; var partial: URL?; var partialDestination: URL?
    init(_ job: Job, _ control: Control, recovering: Bool = false, report: @escaping (ProgressInfo)->Void, log: @escaping (String)->Void) { self.job = job; self.control = control; self.recovering = recovering; self.report = report; self.log = log }
    func fail(_ s: String) -> CopyFailure { CopyFailure(detail: s) }
    func update(_ force: Bool = false) { p.skipped = skipped; let now = Date(); let dt = now.timeIntervalSince(last); if force || dt >= 0.25 { if dt >= 0.25 { p.speed = max(0,Double(transferred-lastBytes)/dt); last = now; lastBytes = transferred }; report(p) } }
    func canonical(_ path: String) -> URL { URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath() }
    func inside(_ a: URL, _ b: URL) -> Bool { a.path == b.path || a.path.hasPrefix(b.path == "/" ? "/" : b.path + "/") }
    func excluded(_ rel: String) -> Bool { let parts = rel.split(separator: "/").map(String.init); if parts.contains(where: { $0.hasPrefix(".foldercopy-light-") && $0.hasSuffix(".tmp") }) { return true }; return job.filters.split(whereSeparator: { $0 == "\n" || $0 == "," }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.contains { pattern in
        let regex = "^" + NSRegularExpression.escapedPattern(for: pattern).replacingOccurrences(of: "\\*", with: ".*").replacingOccurrences(of: "\\?", with: ".") + "$"
        return ([rel] + parts).contains { $0.range(of: regex, options: .regularExpression) != nil }
    } }
    let keys: Set<URLResourceKey> = [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey]
    func values(_ u: URL) throws -> URLResourceValues { try URL(fileURLWithPath: u.path).resourceValues(forKeys: keys) }
    func walk(_ root: URL, _ body: (URL,String,URLResourceValues)throws->Void) throws {
        var traversalError: Error?; guard let en = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, e in traversalError = e; return false }) else { throw fail("Ordner nicht lesbar: \(root.path)") }
        while try autoreleasepool(invoking: { () throws -> Bool in
            try control.check()
            guard let u = en.nextObject() as? URL else { return false }
            guard let rel = CopyTraversalPath.relativeEntry(u, root: root) else { throw fail("Eintrag außerhalb des Quellordners oder Pfad nicht eindeutig: \(u.path)") }
            // Preserve the job's source path spelling for selection/mount checks.
            let source = root.appendingPathComponent(rel)
            let v = try values(source)
            if excluded(rel) { if v.isDirectory == true { en.skipDescendants() }; return true }
            if v.isSymbolicLink == true { en.skipDescendants() }
            try body(source,rel,v); return true
        }) {} ; if let e = traversalError { throw e }
    }
    func volume(_ url: URL) throws -> URLResourceValues {
        var fresh = URL(fileURLWithPath: url.path); fresh.removeAllCachedResourceValues()
        return try fresh.resourceValues(forKeys: [.volumeURLKey, .volumeIsLocalKey, .isDirectoryKey])
    }
    func space(_ force: Bool = false) {
        guard let root = targetRoot, force || Date().timeIntervalSince(lastSpaceCheck) >= 5 else { return }
        lastSpaceCheck = Date()
        let v = try? URL(fileURLWithPath: root.path).resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        p.free = v.flatMap { $0.volumeAvailableCapacity }.map { Int64($0) }; p.capacity = v.flatMap { $0.volumeTotalCapacity }.map { Int64($0) }
    }
    func targetMatches() -> Bool {
        guard let root = targetRoot, let expected = targetVolume, let v = try? volume(root), v.isDirectory == true,
              v.volume?.standardizedFileURL.path == expected.path, v.volumeIsLocal == !networkTarget else { return false }
        return expectedIdentity == nil || mountIdentity(root.path) == expectedIdentity
    }
    func reconnect() throws {
        guard networkTarget, let url = smbURL(job.nasAddress) else { throw fail("Ziellaufwerk getrennt; keine SMB-Adresse für Neuverbindung hinterlegt") }
        p.nasStatus = "Warte auf NAS-Neuverbindung…"; p.free = nil; p.capacity = nil; update(true)
        log("NAS-Neuverbindung angefordert: \(url.host ?? "NAS")")
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
        for _ in 0..<60 {
            try control.check()
            if targetMatches() { publication = NASPublicationPolicy(); publicationGeneration += 1; p.nasStatus = "NAS wieder verbunden"; space(true); update(true); return }
            Thread.sleep(forTimeInterval: 1)
        }
        throw fail("NAS nicht am ursprünglichen Einhängepunkt verfügbar; bitte Freigabe und Anmeldung prüfen")
    }
    func checkTarget(_ force: Bool = false) throws {
        guard let root = targetRoot, targetVolume != nil else { return }
        if !force && Date().timeIntervalSince(lastMountCheck) < 2 { return }
        guard targetMatches() else { throw fail("Ziellaufwerk getrennt oder geändert: \(root.path)") }
        lastMountCheck = Date(); space()
    }
    func checkSpace(_ needed: Int64) throws {
        space(true)
        if let free = p.free, needed > free { throw fail("Nicht genügend freier Zielspeicher: \(free) Bytes verfügbar, \(needed) benötigt") }
    }
    func waitRetry(_ seconds: Int) throws {
        for _ in 0..<(seconds * 4) { try control.check(); Thread.sleep(forTimeInterval: 0.25) }
    }
    func ensureSafe(_ url: URL, root: URL) throws { if networkTarget && !targetMatches() { try reconnect() }; try checkTarget(true); guard inside(url.standardizedFileURL, root), inside(url.resolvingSymlinksInPath(), root) else { throw fail("Unsicherer Zielpfad: \(url.path)") }; var c = url; while c.path != root.path { if (try? values(c).isSymbolicLink) == true { throw fail("Symbolischer Link im Ziel: \(c.path)") }; let parent = c.deletingLastPathComponent(); if parent.path == c.path { throw fail("Ungültiger Zielpfad") }; c = parent } }
    func checkSource(_ url: URL) throws {
        guard let mounts = job.sourceMounts else { return }
        guard let pair = mounts.first(where: { url.path == $0.key || url.path.hasPrefix($0.key + "/") }), mountIdentity(url.path) == pair.value else { throw fail("Quelllaufwerk geändert: \(url.path)") }
    }
    func hash(_ url: URL) throws -> SHA256.Digest { let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }; var sha = SHA256(); while try autoreleasepool(invoking: { () throws -> Bool in
        try control.check(); let d = try h.read(upToCount: 1024*1024) ?? Data(); if d.isEmpty { return false }; sha.update(data: d); return true
    }) {}; return sha.finalize() }
    func createTrackedDirectory(_ dst: URL, root: URL) throws {
        try ensureSafe(dst, root: root)
        // Parents are created in traversal order. mkdir is exclusive and establishes ownership.
        if dst.path.withCString({ Darwin.mkdir($0, 0o777) }) != 0 {
            let code = errno
            guard code == EEXIST, let v = try? values(dst), v.isDirectory == true, v.isSymbolicLink != true else { throw fail("Ordner erstellen (errno \(code)): \(dst.path)") }
            return
        }
        guard let entry = copyIdentity(dst.path), entry.inode != 0 else { log("Ordneridentität nicht verfügbar; bleibt beim Aufräumen erhalten: \(dst.path)"); return }
        do {
            try fm.createDirectory(at: copyJournalFolder(), withIntermediateDirectories: true)
            let journal = copyDirectoryJournal(job)
            if !fm.fileExists(atPath: journal.path) { _ = fm.createFile(atPath: journal.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: journal); defer { try? handle.close() }
            try handle.seekToEnd(); var line = try JSONEncoder().encode(entry); line.append(10)
            try handle.write(contentsOf: line); try handle.synchronize()
        } catch { log("Ordnerjournal nicht speicherbar; Ordner bleibt beim Aufräumen erhalten: \(dst.path): \(error.localizedDescription)") }
    }
    // SMB servers may reject both RENAME_EXCL and hardlinks. O_EXCL creates a new
    // file only. The local marker prevents an interrupted visible file from being skipped.
    func publishDirect(_ temp: URL, _ dst: URL, _ src: URL, root: URL, expectedSize: Int64) throws {
        try ensureSafe(temp, root: root); try ensureSafe(dst, root: root)
        try checkSpace(expectedSize)
        let marker = directCopyMarker(dst)
        try fm.createDirectory(at: copyJournalFolder(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: marker.path) { try Data(job.id.uuidString.utf8).write(to: marker, options: .withoutOverwriting) }
        guard (try? String(contentsOf: marker, encoding: .utf8)) == job.id.uuidString else { throw fail("Offene Direktkopie eines anderen Auftrags: \(dst.path)") }
        let markerHandle = try FileHandle(forWritingTo: marker)
        do { try markerHandle.synchronize(); try markerHandle.close() } catch { try? markerHandle.close(); throw error }
        let fd = dst.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600)) }
        guard fd >= 0 else { let code = errno; throw fail("NAS: exklusive Dateierstellung (errno \(code)): \(dst.path)") }
        let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? out.close() }
        var st = stat()
        var owner: DirectCopyOwner?
        if Darwin.fstat(fd, &st) == 0, st.st_ino != 0, let tempID = copyIdentity(temp.path), tempID.inode != 0 {
            let candidate = DirectCopyOwner(jobID: job.id, file: CreatedCopyDirectory(path: dst.path, device: Int64(st.st_dev), inode: UInt64(st.st_ino)), temporary: tempID)
            if sameCopyIdentity(candidate.file, copyIdentity(dst.path)) {
                do { try JSONEncoder().encode(candidate).write(to: directOwnerURL(marker), options: .atomic); owner = candidate }
                catch { log("Aufräumnachweis nicht speicherbar: \(dst.path): \(error.localizedDescription)") }
            }
        }
        if owner == nil { log("Keine verlässliche NAS-Dateiidentität für Aufräumen: \(dst.path). Kopieren bleibt möglich; automatische Löschung gesperrt.") }
        let input = try FileHandle(forReadingFrom: temp); defer { try? input.close() }
        var count: Int64 = 0
        while try autoreleasepool(invoking: { () throws -> Bool in
            try control.check(); try checkTarget(); try checkSource(src)
            let data = try input.read(upToCount: 1024*1024) ?? Data()
            if data.isEmpty { return false }
            try out.write(contentsOf: data); count += Int64(data.count); transferred += Int64(data.count); update(); return true
        }) {}
        if Darwin.fsync(fd) != 0 { let code = errno; guard code == ENOTSUP || code == EOPNOTSUPP else { throw fail("NAS: Direktkopie fsync (errno \(code)): \(dst.path)") }; log("NAS: fsync nicht unterstützt; Inhalt wird geprüft, Server-Persistenz nicht garantiert") }
        try out.close(); try ensureSafe(dst, root: root); try checkSource(src)
        let verifiedDigest = try hash(dst)
        guard count == expectedSize, (try values(dst)).fileSize.map({ Int64($0) }) == expectedSize, try hash(temp) == verifiedDigest, try hash(src) == verifiedDigest else { throw fail("NAS-Direktkopie unvollständig oder abweichend: \(dst.path). Nicht überschreiben; manuell prüfen.") }
        if let date = try values(temp).contentModificationDate { do { try fm.setAttributes([.modificationDate: date], ofItemAtPath: dst.path) } catch { log("NAS: Zeitstempel nicht übernommen: \(dst.path)") } }
        if job.cleanupVersion == 1, let owner = owner {
            try recordCompleted(dst, identity: owner.file, digest: verifiedDigest, size: expectedSize)
        }
        try ensureSafe(temp, root: root); try fm.removeItem(at: temp)
        try fm.removeItem(at: marker)
        try? fm.removeItem(at: directOwnerURL(marker))
        log("NAS: exklusiv erstellt und SHA-256 geprüft: \(dst.path)")
    }
    func recordCompleted(_ dst: URL, identity: CreatedCopyDirectory, digest: SHA256.Digest, size: Int64) throws {
        guard job.cleanupVersion == 1 else { return }
        guard sameCopyIdentity(identity, copyIdentity(dst.path)) else { throw fail("Zieldatei wurde vor dem Protokollieren ersetzt: \(dst.path)") }
        let v = try values(dst)
        guard v.isRegularFile == true, v.isSymbolicLink != true, Int64(v.fileSize ?? -1) == size else { throw fail("Zieldatei vor Protokollierung verändert: \(dst.path)") }
        try appendCopyJournal(CompletedCopyFile(file: identity, digest: copyDigestString(digest), size: size, modified: v.contentModificationDate), to: copyFileJournal(job))
    }
    func file(_ src: URL, _ dst: URL, _ v: URLResourceValues, root: URL) throws {
        try ensureSafe(dst, root: root); let size = Int64(v.fileSize ?? 0); var isDir: ObjCBool = false; let exists = fm.fileExists(atPath: dst.path, isDirectory: &isDir)
        let marker = directCopyMarker(dst)
        if fm.fileExists(atPath: marker.path) {
            // fileExists alone cannot distinguish absence from a failed SMB lookup.
            var probe = stat()
            let lookup = dst.path.withCString { Darwin.lstat($0, &probe) }
            let lookupError = errno
            try checkTarget(true)
            if lookup != 0 && lookupError != ENOENT { throw CopyConflict(detail: "NAS-Zielstatus nicht eindeutig (errno \(lookupError)): \(dst.path)") }
            let markerOwner = try String(contentsOf: marker, encoding: .utf8)
            if markerOwner != job.id.uuidString {
                guard UUID(uuidString: markerOwner) != nil else { throw CopyConflict(detail: "Ungültige NAS-Sicherheitsmarkierung: \(dst.path)") }
                if lookup == 0 {
                    guard let dv = try? values(dst), dv.isRegularFile == true, dv.isSymbolicLink != true, dv.fileSize == v.fileSize, try hash(src) == hash(dst) else { throw CopyConflict(detail: "Offene NAS-Direktkopie eines anderen Auftrags: \(dst.path). Abweichendes Ziel bleibt erhalten; bitte manuell prüfen.") }
                    try checkTarget(true); try checkSource(src)
                    log("Ältere NAS-Direktkopie inhaltlich geprüft; kein Eigentumsübergang: \(dst.path)")
                    skipped += 1; p.bytes += size; return
                }
                guard !exists, mountIdentity(dst.deletingLastPathComponent().path) == expectedIdentity, expectedIdentity != nil else { throw CopyConflict(detail: "NAS-Zielstatus nicht eindeutig: \(dst.path)") }
                // Only local bookkeeping is retired; never delete a foreign target or temp file.
                try fm.removeItem(at: marker)
                if fm.fileExists(atPath: directOwnerURL(marker).path) { try fm.removeItem(at: directOwnerURL(marker)) }
                log("Veraltete NAS-Markierung entfernt; Ziel nachweislich nicht vorhanden: \(dst.path)")
            } else {
                guard (lookup == 0) == exists else { throw CopyConflict(detail: "NAS-Zielstatus hat sich geändert: \(dst.path)") }
            if exists {
                guard !isDir.boolValue, let dv = try? values(dst), dv.isRegularFile == true, dv.fileSize == v.fileSize, try hash(src) == hash(dst) else { throw CopyConflict(detail: "Unvollständige sichtbare NAS-Direktkopie: \(dst.path). Bitte manuell prüfen und gegebenenfalls entfernen; keine automatische Löschung.") }
                let key = SHA256.hash(data: Data(dst.path.utf8)).map { String(format: "%02x", $0) }.joined()
                let old = dst.deletingLastPathComponent().appendingPathComponent(".foldercopy-light-\(job.id.uuidString)-\(key).tmp")
                if job.cleanupVersion == 1 {
                    if let data = try? Data(contentsOf: directOwnerURL(marker)), let owner = try? JSONDecoder().decode(DirectCopyOwner.self, from: data), owner.jobID == job.id, owner.file.path == dst.path, sameCopyIdentity(owner.file, copyIdentity(dst.path)) {
                        try recordCompleted(dst, identity: owner.file, digest: hash(dst), size: size)
                    } else { log("Direktkopie geprüft; kein Lösch-Eigentumsnachweis: \(dst.path)") }
                }
                if fm.fileExists(atPath: old.path) { try ensureSafe(old, root: root); try fm.removeItem(at: old) }
                try fm.removeItem(at: marker); try? fm.removeItem(at: directOwnerURL(marker)); log("Wiederaufnahme: sichtbare NAS-Direktkopie vollständig per SHA-256 geprüft: \(dst.path)"); skipped += 1; p.bytes += size; return
            }
            // No visible file remains; the owning job may retry publication.
            try fm.removeItem(at: marker); try? fm.removeItem(at: directOwnerURL(marker))
            }
        }
        if exists { if isDir.boolValue { throw fail("Ziel ist ein Ordner: \(dst.path)") }; if recovering { guard let dv = try? values(dst), dv.isRegularFile == true, dv.isSymbolicLink != true, dv.fileSize == v.fileSize, try hash(src) == hash(dst) else { throw CopyConflict(detail: "Wiederaufnahme: vorhandene Zieldatei weicht ab oder ist unvollständig: \(dst.path). Nicht überschrieben; Aufräumen oder manuelle Prüfung erforderlich.") }; log("Wiederaufnahme: vorhandene Datei vollständig per SHA-256 geprüft: \(dst.path)"); skipped += 1; p.bytes += size; return }; if job.destinationNames != nil { throw fail("Duplikat-Ziel existiert bereits: \(dst.path)") }; if job.mode == "Ergänzen" { log("Vorhandenes Ziel bleibt unverändert (nicht als neue geprüfte Kopie gezählt): \(dst.path)"); skipped += 1; p.bytes += size; return }; if job.mode != "Kopieren", let dv = try? values(dst), dv.fileSize == v.fileSize, let a = dv.contentModificationDate, let b = v.contentModificationDate, abs(a.timeIntervalSince(b)) < 1 { if !job.verify { skipped += 1; p.bytes += size; return }; if try hash(src) == hash(dst) { skipped += 1; p.bytes += size; return } } }
        let temp: URL
        let key = SHA256.hash(data: Data(dst.path.utf8)).map { String(format: "%02x", $0) }.joined()
        temp = dst.deletingLastPathComponent().appendingPathComponent(".foldercopy-light-\(job.id.uuidString)-\(key).tmp")
        partial = temp; partialDestination = dst
        try ensureSafe(temp, root: root)
        if !fm.fileExists(atPath: temp.path) {
            try checkSpace(size)
            let fd = temp.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600)) }; guard fd >= 0 else { let code = errno; throw fail("Temporäre Datei konnte nicht exklusiv erstellt werden (errno \(code)): \(temp.path)") }; Darwin.close(fd)
        }
        let tv = try values(temp); guard tv.isRegularFile == true, tv.isSymbolicLink != true else { throw fail("Ungültige temporäre Datei") }
        var offset = Int64(tv.fileSize ?? 0)
        if offset > size { let reset = try FileHandle(forWritingTo: temp); defer { try? reset.close() }; try reset.truncate(atOffset: 0); offset = 0; log("Teilkopie zurückgesetzt: Quelle kleiner") }
        try checkSpace(size-offset)
        let input = try FileHandle(forReadingFrom: src); defer { try? input.close() }
        let output = try FileHandle(forWritingTo: temp); defer { try? output.close() }
        var sha = SHA256(); var copied: Int64 = 0
        // Validate every existing byte before appending, even if final verification is disabled.
        if offset > 0 {
            let prefix = try FileHandle(forReadingFrom: temp); defer { try? prefix.close() }
            while copied < offset {
                try control.check(); try checkTarget(); try checkSource(src)
                try autoreleasepool {
                let n = Int(min(1024*1024, offset-copied))
                let a = try input.read(upToCount:n) ?? Data(); let b = try prefix.read(upToCount:n) ?? Data()
                guard a.count == n, a == b else { try output.truncate(atOffset:0); throw fail("Teilkopie abweichend; nächster Versuch startet neu") }
                if job.verify { sha.update(data:a) }; copied += Int64(n)
                }
            }
            log("Fortsetzung ab \(offset) Bytes: \(dst.lastPathComponent)")
        }
        try output.seek(toOffset:UInt64(offset)); p.bytes += offset; update()
        while try autoreleasepool(invoking: { () throws -> Bool in
            try control.check(); try checkTarget(); try checkSource(src); let data = try input.read(upToCount: 1024*1024) ?? Data(); if data.isEmpty { return false }; try output.write(contentsOf: data); if job.verify { sha.update(data: data) }; copied += Int64(data.count); p.bytes += Int64(data.count); transferred += Int64(data.count); update(); return true
        }) {}
        if Darwin.fsync(output.fileDescriptor) != 0 {
            let code = errno
            if networkTarget && job.verify && (code == ENOTSUP || code == EOPNOTSUPP) { log("NAS: fsync nicht unterstützt; prüfe Inhalt nach Schließen vollständig. Server-Persistenz nicht garantiert.") }
            else { throw fail("Synchronisieren (errno \(code)): \(dst.path)") }
        }
        do { try output.close() } catch { throw fail("Schließen: \(dst.path): \(error.localizedDescription)") }; guard copied == size else { throw fail("Dateigröße während Kopieren verändert") }; var journalDigest: SHA256.Digest?; if job.verify { let digest = sha.finalize(); guard try digest == hash(temp) else { try ensureSafe(temp,root:root); try fm.removeItem(at:temp); throw fail("SHA-256 stimmt nicht überein") }; journalDigest = digest }; let after = try values(src); guard after.fileSize == v.fileSize, after.contentModificationDate == v.contentModificationDate else { throw fail("Quelle während Kopieren verändert") }; try control.check()
        let attrs = try fm.attributesOfItem(atPath: src.path); var keep: [FileAttributeKey:Any] = [:]; for k in [FileAttributeKey.posixPermissions,.modificationDate,.creationDate] { keep[k] = attrs[k] }; if networkTarget { if let date = keep[.modificationDate] { do { try fm.setAttributes([.modificationDate: date], ofItemAtPath: temp.path) } catch { log("NAS: Zeitstempel nicht übernommen: \(dst.path): \(error.localizedDescription)") } } } else { try fm.setAttributes(keep, ofItemAtPath: temp.path) }
        try checkSource(src); try ensureSafe(dst, root: root)
        let publishedIdentity = copyIdentity(temp.path)
        var directPublished = false
        var strategy = publication
        let generation = publicationGeneration
        if !networkTarget || strategy.method == .rename {
            if temp.path.withCString({ a in dst.path.withCString { b in renamex_np(a, b, UInt32(RENAME_EXCL)) } }) == 0 {
                // Published atomically; preserve existing ownership journal path.
            } else {
                let code = errno
                guard networkTarget && (code == ENOTSUP || code == EOPNOTSUPP || code == ENOSYS) else { throw fail("Exklusives Umbenennen (errno \(code)): \(dst.path)") }
                strategy.unsupported(.rename)
                log("NAS: exklusives Umbenennen nicht unterstützt; verwende Hardlink für diesen Auftrag")
            }
        }
        if networkTarget && strategy.method == .hardlink {
            try ensureSafe(temp, root: root); try ensureSafe(dst, root: root)
            if temp.path.withCString({ a in dst.path.withCString { b in Darwin.link(a,b) } }) == 0 {
                try ensureSafe(temp, root: root); try fm.removeItem(at: temp)
            } else {
                let e = errno
                guard e == ENOTSUP || e == EOPNOTSUPP || e == ENOSYS else { throw fail("NAS Hardlink (errno \(e)): \(dst.path)") }
                strategy.unsupported(.hardlink)
                log("NAS: Hardlink nicht unterstützt; verwende exklusive Dateierstellung für diesen Auftrag")
            }
        }
        if networkTarget && strategy.method == .direct {
            try publishDirect(temp, dst, src, root: root, expectedSize: size)
            directPublished = true
        }
        if generation == publicationGeneration { publication = strategy }
        if job.cleanupVersion == 1, !directPublished {
            if let id = publishedIdentity, let digest = journalDigest, id.inode != 0, sameCopyIdentity(CreatedCopyDirectory(path: dst.path, device: id.device, inode: id.inode), copyIdentity(dst.path)) {
                try recordCompleted(dst, identity: CreatedCopyDirectory(path: dst.path, device: id.device, inode: id.inode), digest: digest, size: size)
            } else { log("Datei veröffentlicht; kein Lösch-Eigentumsnachweis: \(dst.path)") }
        }
        partial = nil; partialDestination = nil
    }
    // Explorer uses the same chunked file writer, verification, exclusive publication and recovery IDs.
    func runExplorer(_ target: URL) throws -> String {
        guard let mounts = job.sourceMounts, let expected = job.nasIdentity, mountIdentity(target.path) == expected else { throw fail("Laufwerksidentität fehlt oder geändert") }
        var pairs: [(URL, URL, URLResourceValues)] = []
        var selfCopyFinal: URL?
        var names = Set<String>()
        for path in job.sources {
            try control.check()
            let raw = URL(fileURLWithPath: path).standardizedFileURL
            let src = canonical(path), v = try values(raw)
            guard raw.path == src.path, v.isSymbolicLink != true, v.isDirectory == true || v.isRegularFile == true, let id = mounts[path], mountIdentity(path) == id else { throw fail("Unsichere oder getrennte Quelle: \(path)") }
            let name = job.destinationNames?[path] ?? src.lastPathComponent
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else { throw fail("Ungültiger Zielname") }
            let dst = target.appendingPathComponent(name)
            if job.destinationNames != nil && !recovering && fm.fileExists(atPath: dst.path) { throw fail("Ziel existiert bereits: \(dst.path)") }
            guard names.insert(name.lowercased()).inserted else { throw fail("Gleichnamige Ziele: \(name)") }
            if explorerSelfCopy(src, target, count: job.sources.count, customNames: job.destinationNames != nil), v.isDirectory == true {
                guard !recovering else { throw fail("Diese Sonderkopie kann nicht automatisch fortgesetzt werden. Verborgene Teilkopie prüfen und Auftrag verwerfen.") }
                try ensureSafe(dst, root: target)
                guard !fm.fileExists(atPath: dst.path) else { throw fail("Ziel existiert bereits: \(dst.path)") }
                let stage = target.appendingPathComponent(".foldercopy-light-\(job.id.uuidString)-selfcopy.tmp", isDirectory: true)
                try ensureSafe(stage, root: target)
                selfCopyFinal = dst
                pairs.append((src,stage,v))
            } else {
                guard !inside(dst, src), !inside(src, dst), !inside(target, src) else { throw fail("Ein Ordner kann nicht in einen eigenen Unterordner kopiert werden: \(path) → \(dst.path)") }
                pairs.append((src,dst,v))
            }
        }
        if selfCopyFinal == nil { for (src,dst,_) in pairs { for (other,_,_) in pairs { guard !inside(dst,other), src == other || !inside(src,other) else { throw fail("Überlappende Auswahl") } } } }
        p.message = "Analysiere Dateien…"; update(true)
        for (src,_,v) in pairs {
            if v.isDirectory == true { try walk(src) { _,_,item in if item.isRegularFile == true && item.isSymbolicLink != true { p.total += Int64(item.fileSize ?? 0); p.count += 1 }; update() } }
            else { p.total += Int64(v.fileSize ?? 0); p.count += 1 }
        }
        p.message = "Kopiere…"; update(true)
        func transfer(_ src: URL, _ dst: URL, _ v: URLResourceValues, _ sourceRoot: URL) throws {
            try control.check(); try checkTarget(true)
            guard mountIdentity(sourceRoot.path) == mounts[sourceRoot.path] else { throw fail("Quelllaufwerk getrennt: \(sourceRoot.path)") }
            p.current = src.path
            guard v.isSymbolicLink != true else { throw fail("Symbolischer Link nicht unterstützt: \(src.path)") }
            try ensureSafe(dst, root: target)
            if v.isDirectory == true { try createTrackedDirectory(dst, root: target); return }
            guard v.isRegularFile == true else { throw fail("Spezialdatei nicht unterstützt: \(src.path)") }
            let before = p.bytes, oldSkipped = skipped
            for attempt in 0...2 {
                do { try file(src,dst,v,root:target); p.done += 1; if skipped == oldSkipped { p.verifiedBytes += Int64(v.fileSize ?? 0) }; log((skipped > oldSkipped ? "Übersprungen: " : "Kopiert und geprüft: ") + src.path); update(); return }
                catch { p.bytes = before; log("Fehler: \(src.path) → \(dst.path): \(error.localizedDescription)"); if control.stopped || error is CopyConflict || attempt == 2 { throw error }; try waitRetry(1) }
            }
        }
        for (src,dst,v) in pairs {
            if selfCopyFinal != nil {
                try ensureSafe(dst, root: target)
                guard dst.path.withCString({ Darwin.mkdir($0, 0o700) }) == 0 else { throw fail("Temporärer Ordner konnte nicht exklusiv erstellt werden: \(dst.path)") }
                log("Sonderkopie in temporären Ordner: \(dst.path)")
            } else if job.destinationNames != nil && v.isDirectory == true {
                guard !recovering else { throw fail("Ordnerduplikat nicht automatisch fortsetzbar; Teilkopie prüfen und Auftrag verwerfen") }
                try ensureSafe(dst, root: target)
                guard dst.path.withCString({ Darwin.mkdir($0, 0o777) }) == 0 else { throw fail("Duplikat-Ordner konnte nicht exklusiv erstellt werden: \(dst.path)") }
            } else { try transfer(src,dst,v,src) }
            if v.isDirectory == true { try walk(src) { u,rel,item in try transfer(u,dst.appendingPathComponent(rel),item,src) } }
        }
        if let final = selfCopyFinal, let (source, stage, _) = pairs.first {
            try control.check(); try checkSource(source); try ensureSafe(stage, root: target); try ensureSafe(final, root: target)
            guard skipped == 0 else { throw fail("Sonderkopie unvollständig; temporärer Ordner bleibt erhalten: \(stage.path)") }
            guard stage.path.withCString({ a in final.path.withCString { b in renamex_np(a, b, UInt32(RENAME_EXCL)) } }) == 0 else { let code = errno; throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: final.path]) }
        }
        p.message = "Fertig"; p.speed = 0; update(true)
        return "\(p.done-skipped) kopiert, \(skipped) übersprungen"
    }
    func run() throws -> String {
        guard !job.sources.isEmpty, !job.target.isEmpty else { throw fail("Quelle und Ziel fehlen") }; let target = canonical(job.target); if job.explorerRoots == true && mountIdentity(target.path) != job.nasIdentity { throw fail("Ursprüngliches Ziellaufwerk verbinden") }; if recovering && job.target.hasPrefix("/Volumes/") && job.nasIdentity == nil { throw fail("Gespeicherte Laufwerksidentität fehlt; bitte Auftrag neu anlegen") }; if let identity = job.nasIdentity, (mountIdentity(target.path) != identity || !fm.fileExists(atPath:target.path)) { targetRoot = target; networkTarget = true; expectedIdentity = identity; let parts = target.pathComponents; guard parts.count >= 3, parts[1] == "Volumes" else { throw fail("NAS-Einhängepunkt unbekannt") }; targetVolume = URL(fileURLWithPath: "/Volumes/" + parts[2]); try reconnect() }; guard (try values(target)).isDirectory == true else { throw fail("Ziel ist kein Ordner") }; let mount = try volume(target); guard let mountURL = mount.volume?.standardizedFileURL, let local = mount.volumeIsLocal else { throw fail("Ziellaufwerk nicht bestimmbar") }; targetRoot = target; targetVolume = mountURL; networkTarget = !local; expectedIdentity = mountIdentity(target.path); if networkTarget { guard expectedIdentity != nil, job.nasIdentity == nil || job.nasIdentity == expectedIdentity else { throw fail("NAS-Identität stimmt nicht mit Profil überein") }; p.nasStatus = "NAS verbunden" }; space(true)
        if job.target.hasPrefix("/Volumes/") && mountURL.path == "/" { throw fail("Laufwerk unter /Volumes nicht eingebunden") }
        if networkTarget && job.mode == "Spiegeln" { throw fail("Spiegeln auf Netzlaufwerken ist aus Sicherheitsgründen deaktiviert") }
        log(networkTarget ? "Netzlaufwerk erkannt: \(mountURL.path)" : "Lokales Laufwerk: \(mountURL.path)")
        if job.explorerRoots == true { return try runExplorer(target) }
        for path in job.sources { let u = URL(fileURLWithPath:path); try checkSource(u); let v = try volume(u); guard v.isDirectory == true, v.volume != nil, (!path.hasPrefix("/Volumes/") || v.volume?.path != "/"), (try values(u)).isSymbolicLink != true else { throw fail("Quelle nicht verfügbar oder symbolischer Link: \(path)") } }; let sources = job.sources.map(canonical); var names = Set<String>(); var pairs: [(URL,URL)] = []
        for s in sources { guard (try values(s)).isDirectory == true, s.path != "/" else { throw fail("Ungültige Quelle") }; let name = s.lastPathComponent; guard names.insert(name.lowercased()).inserted else { throw fail("Gleichnamige Quellordner") }; let d = target.appendingPathComponent(name, isDirectory: true); try ensureSafe(d, root: target); for other in sources { guard !inside(d,other), !inside(other,d), !inside(target,other) else { throw fail("Quelle und Ziel überschneiden sich") } }; pairs.append((s,d)) }
        p.message = "Analysiere Dateien…"; update(true)
        let chosen = job.selectedPaths.map { Set($0) }; let chosenParents = chosen.map { paths in Set(paths.flatMap { path -> [String] in var u = URL(fileURLWithPath:path).deletingLastPathComponent(); var result:[String]=[]; while u.path != "/" { result.append(u.path); u=u.deletingLastPathComponent() }; return result }) }; for (s,_) in pairs { try walk(s) { u,_,v in if v.isRegularFile == true && v.isSymbolicLink != true && (chosen?.contains(u.path) ?? true) { p.total += Int64(v.fileSize ?? 0); p.count += 1 }; update() } }
        p.message = "Kopiere…"; update(true)
        for (s,d) in pairs { try control.check(); try checkSource(s); try ensureSafe(d, root: target); try createTrackedDirectory(d, root: target); try walk(s) { u,rel,v in
            if let chosen = chosen, !chosen.contains(u.path) { if v.isDirectory != true { return }; if chosenParents?.contains(u.path) != true { return } }; let dst = d.appendingPathComponent(rel); p.current = rel; try control.check(); try checkSource(u); if v.isSymbolicLink == true { errors += 1; log("Übersprungen (symbolischer Link): \(u.path)"); return }; if v.isDirectory == true { try ensureSafe(dst, root: target); try createTrackedDirectory(dst, root: target); return }; guard v.isRegularFile == true else { errors += 1; log("Spezialdatei übersprungen: \(u.path)"); return }; let before = p.bytes, oldSkipped = skipped; partial = nil; partialDestination = nil
            for attempt in 0...max(0,min(job.retries,5)) { do { if networkTarget && !targetMatches() { try reconnect() }; try file(u,dst,v,root:target); p.done += 1; if skipped == oldSkipped { p.verifiedBytes += Int64(v.fileSize ?? 0) }; break } catch { p.bytes = before; if control.stopped || error is CopyConflict { throw error }; if attempt == max(0,min(job.retries,5)) { errors += 1; log("Fehler: \(u.path): \(error.localizedDescription)") } else { log("Wiederholung \(attempt+1): \(rel)"); try waitRetry(networkTarget ? min(60, 5 * (1 << attempt)) : 1) } } }; if errors > 0 { throw fail("Auftrag unterbrochen; Teilkopie bleibt für Wiederaufnahme erhalten. Details im Protokoll.") }; partial = nil; partialDestination = nil; update()
        } }
        p.message = errors == 0 ? "Fertig" : "Mit Fehlern beendet"; p.speed = 0; update(true); return "\(p.done-skipped) kopiert, \(skipped) übersprungen, \(errors) Fehler"
    }
}

