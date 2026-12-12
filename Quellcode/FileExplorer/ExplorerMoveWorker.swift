import Foundation
import Darwin
import CryptoKit

// File Explorer only. A successful move never overwrites an existing destination.
// SMB fallback is restricted to regular files, never a recursive copy-and-delete.
enum ExplorerMoveWorker {
    private static func posix(_ code: Int32, _ path: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
    }
    private static func inspect(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posix(errno, "fstat") }
        return info
    }
    private static func lookup(_ fd: Int32, _ name: String) throws -> stat {
        var info = stat()
        guard name.withCString({ fstatat(fd, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0 else { throw posix(errno, name) }
        return info
    }
    private static func matches(_ info: stat, _ id: CreatedCopyDirectory) -> Bool {
        id.inode != 0 && Int64(info.st_dev) == id.device && UInt64(info.st_ino) == id.inode
    }
    private static func sameSnapshot(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }
    private static func digest(_ fd: Int32) throws -> SHA256.Digest {
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try handle.seek(toOffset: 0)
        var hash = SHA256()
        while true {
            let data = try autoreleasepool { try handle.read(upToCount: 1024 * 1024) ?? Data() }
            if data.isEmpty { break }
            hash.update(data: data)
        }
        return hash.finalize()
    }
    static func validate(_ source: URL, _ destination: URL, mount: String, sourceID: CreatedCopyDirectory, targetID: CreatedCopyDirectory) throws {
        let parent = destination.deletingLastPathComponent()
        guard source.path != destination.path, source.path != "/", parent.path != source.path,
              !parent.path.hasPrefix(source.path + "/"),
              source.standardizedFileURL.resolvingSymlinksInPath().path == source.standardizedFileURL.path,
              parent.standardizedFileURL.resolvingSymlinksInPath().path == parent.standardizedFileURL.path,
              mountIdentity(source.path) == mount, mountIdentity(parent.path) == mount,
              !source.path.hasPrefix("/Volumes/") || mount != mountIdentity("/"),
              !parent.path.hasPrefix("/Volumes/") || mount != mountIdentity("/"),
              sameCopyIdentity(sourceID, copyIdentity(source.path)), sameCopyIdentity(targetID, copyIdentity(parent.path)) else {
            throw CopyFailure(detail: "Quelle/Ziel geändert oder unsicher: " + source.path)
        }
        var existing = stat()
        let result = destination.path.withCString { Darwin.lstat($0, &existing) }
        let code = errno
        guard result != 0 && code == ENOENT else { throw posix(result == 0 ? EEXIST : code, destination.path) }
    }
    static func move(_ source: URL, _ destination: URL, mount: String, sourceID: CreatedCopyDirectory, targetID: CreatedCopyDirectory) throws -> CreatedCopyDirectory {
        try validate(source, destination, mount: mount, sourceID: sourceID, targetID: targetID)
        let result = source.path.withCString { a in destination.path.withCString { b in Darwin.renamex_np(a, b, UInt32(RENAME_EXCL)) } }
        if result == 0 {
            guard let actual = copyIdentity(destination.path), actual.device == sourceID.device, actual.inode == sourceID.inode else {
                throw CopyFailure(detail: "Verschoben, aber Zielidentität nicht verifizierbar: " + destination.path)
            }
            return actual
        }
        let code = errno
        guard mount.hasPrefix("smbfs:"), [ENOTSUP, EOPNOTSUPP, ENOSYS].contains(code) else { throw posix(code, destination.path) }
        return try verifiedFileMove(source, destination, mount: mount, sourceID: sourceID, targetID: targetID)
    }
    // Native tests also exercise this exact fallback on a local test fixture.
    // The local marker is shared with the existing copy engine, which will refuse to
    // overwrite or silently accept an incomplete destination from an interrupted move.
    static func verifiedFileMove(_ source: URL, _ destination: URL, mount: String, sourceID: CreatedCopyDirectory, targetID: CreatedCopyDirectory) throws -> CreatedCopyDirectory {
        try validate(source, destination, mount: mount, sourceID: sourceID, targetID: targetID)
        let sourceParent = source.deletingLastPathComponent(), targetParent = destination.deletingLastPathComponent()
        guard let sourceParentID = copyIdentity(sourceParent.path), sourceParentID.device == sourceID.device else { throw CopyFailure(detail: "Quellordner nicht verfügbar") }
        let sourceDir = sourceParent.path.withCString { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard sourceDir >= 0 else { throw posix(errno, sourceParent.path) }
        defer { _ = Darwin.close(sourceDir) }
        let targetDir = targetParent.path.withCString { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard targetDir >= 0 else { throw posix(errno, targetParent.path) }
        defer { _ = Darwin.close(targetDir) }
        guard matches(try inspect(sourceDir), sourceParentID), matches(try inspect(targetDir), targetID) else { throw CopyFailure(detail: "Quell-/Zielordner geändert") }
        let name = source.lastPathComponent, targetName = destination.lastPathComponent
        let input = name.withCString { Darwin.openat(sourceDir, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK) }
        guard input >= 0 else { throw posix(errno, source.path) }
        defer { _ = Darwin.close(input) }
        let before = try inspect(input)
        guard matches(before, sourceID), (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw CopyFailure(detail: "NAS unterstützt kein exklusives Ordner-Verschieben. Quelle bleibt erhalten; mit ⌥ kopieren.")
        }
        let fm = FileManager.default
        let marker = directCopyMarker(destination)
        try fm.createDirectory(at: copyJournalFolder(), withIntermediateDirectories: true)
        try Data(UUID().uuidString.utf8).write(to: marker, options: .withoutOverwriting)
        var created = false
        var completed = false
        var removalAttempted = false
        defer { if !created || completed { try? fm.removeItem(at: marker) } }
        let markerHandle = try FileHandle(forWritingTo: marker)
        do { try markerHandle.synchronize(); try markerHandle.close() } catch { try? markerHandle.close(); throw error }
        let output = targetName.withCString { Darwin.openat(targetDir, $0, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600)) }
        guard output >= 0 else { throw posix(errno, destination.path) }
        created = true
        defer { _ = Darwin.close(output) }
        do {
            let initialTarget = try inspect(output)
            let destinationID = CreatedCopyDirectory(path: destination.path, device: Int64(initialTarget.st_dev), inode: UInt64(initialTarget.st_ino))
            guard destinationID.inode != 0, destinationID.device == targetID.device else { throw CopyFailure(detail: "Zielidentität nicht verfügbar") }
            // Preserve data, extended attributes, resource forks, permissions and timestamps.
            // A server refusing metadata or fsync cannot trigger deletion of the source.
            guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else { throw posix(errno, destination.path) }
            guard Darwin.fsync(output) == 0 else { throw posix(errno, destination.path) }
            let sourceHash = try digest(input), targetHash = try digest(output)
            let after = try inspect(input), verified = try inspect(output)
            guard sourceHash == targetHash, sameSnapshot(before, after), verified.st_size == before.st_size,
                  matches(verified, destinationID), (verified.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  before.st_mtimespec.tv_sec == verified.st_mtimespec.tv_sec,
                  before.st_mtimespec.tv_nsec == verified.st_mtimespec.tv_nsec,
                  mountIdentity(source.path) == mount, mountIdentity(targetParent.path) == mount,
                  sameCopyIdentity(sourceParentID, copyIdentity(sourceParent.path)), sameCopyIdentity(targetID, copyIdentity(targetParent.path)),
                  sameSnapshot(after, try lookup(sourceDir, name)), sameSnapshot(verified, try lookup(targetDir, targetName)),
                  sameCopyIdentity(destinationID, copyIdentity(destination.path)) else {
                throw CopyFailure(detail: "SHA-256, Zeitstempel oder Dateiidentität nicht verifiziert")
            }
            removalAttempted = true
            guard name.withCString({ Darwin.unlinkat(sourceDir, $0, 0) }) == 0 else { throw posix(errno, source.path) }
            completed = true
            return destinationID
        } catch {
            // Never delete a partially published destination or the source as cleanup.
            throw CopyFailure(detail: (removalAttempted ? "NAS-Verschieben gestoppt; Quellstatus nach Löschversuch unklar. Quelle und Ziel prüfen: " : "NAS-Verschieben gestoppt; Quelle nicht gelöscht. Ziel/Teilkopie bitte manuell prüfen: ") + destination.path + " · " + error.localizedDescription)
        }
    }
}
