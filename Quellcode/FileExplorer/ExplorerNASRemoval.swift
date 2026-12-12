import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Descriptor-relative, no-follow removal. Only called for an explicitly selected SMB entry
// after the native Trash operation reported that it was unsupported.
struct ExplorerRemovalIdentity: Equatable {
    let device: Int64
    let inode: UInt64
    init(_ info: stat) { device = Int64(info.st_dev); inode = UInt64(info.st_ino) }
    init(device: Int64, inode: UInt64) { self.device = device; self.inode = inode }
}

enum ExplorerNASRemoval {
    private static func failure(_ code: Int32, _ name: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: name])
    }
    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }
    static func remove(parent: String, name: String, expectedParent: ExplorerRemovalIdentity, expectedEntry: ExplorerRemovalIdentity) throws {
        guard validName(name), expectedParent.inode != 0, expectedEntry.inode != 0,
              expectedParent.device == expectedEntry.device else { throw failure(EINVAL, name) }
        let fd = parent.withCString { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else { throw failure(errno, parent) }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, ExplorerRemovalIdentity(info) == expectedParent else { throw failure(ESTALE, parent) }
        try removeEntry(parent: fd, name: name, expected: expectedEntry, rootDevice: expectedEntry.device, depth: 0)
    }
    private static func lookup(_ parent: Int32, _ name: String) throws -> stat {
        var info = stat()
        guard name.withCString({ fstatat(parent, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0 else { throw failure(errno, name) }
        return info
    }
    private static func removeEntry(parent: Int32, name: String, expected: ExplorerRemovalIdentity, rootDevice: Int64, depth: Int) throws {
        guard validName(name), depth < 128, expected.inode != 0 else { throw failure(EINVAL, name) }
        let before = try lookup(parent, name)
        guard ExplorerRemovalIdentity(before) == expected, expected.device == rootDevice else { throw failure(ESTALE, name) }
        let kind = before.st_mode & mode_t(S_IFMT)
        if kind == mode_t(S_IFDIR) {
            let fd = name.withCString { openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            guard fd >= 0 else { throw failure(errno, name) }
            defer { _ = close(fd) }
            var actual = stat()
            guard fstat(fd, &actual) == 0, ExplorerRemovalIdentity(actual) == expected else { throw failure(ESTALE, name) }
            // Collect identities before deleting from this directory; readdir offsets may change
            // when entries are removed. A new or changed entry is never silently removed.
            let scanFD = dup(fd)
            guard scanFD >= 0 else { throw failure(errno, name) }
            guard let stream = fdopendir(scanFD) else { let code = errno; _ = close(scanFD); throw failure(code, name) }
            var children: [(String, ExplorerRemovalIdentity)] = []
            do {
                defer { _ = closedir(stream) }
                while true {
                    errno = 0
                    guard let entry = readdir(stream) else { if errno != 0 { throw failure(errno, name) }; break }
                    let child = withUnsafeBytes(of: entry.pointee.d_name) { String(bytes: $0.prefix(while: { $0 != 0 }), encoding: .utf8) }
                    guard let child else { throw failure(EINVAL, name) }
                    if child == "." || child == ".." { continue }
                    guard validName(child) else { throw failure(EINVAL, name) }
                    let childInfo = try lookup(fd, child)
                    let childID = ExplorerRemovalIdentity(childInfo)
                    guard childID.device == rootDevice, childID.inode != 0 else { throw failure(EXDEV, child) }
                    children.append((child, childID))
                }
            }
            for (child, id) in children {
                // Recheck directory identity before each mutation. Open descriptors prevent
                // a replaced pathname or symlink from redirecting traversal.
                guard ExplorerRemovalIdentity(try lookup(parent, name)) == expected else { throw failure(ESTALE, name) }
                try removeEntry(parent: fd, name: child, expected: id, rootDevice: rootDevice, depth: depth + 1)
            }
            guard ExplorerRemovalIdentity(try lookup(parent, name)) == expected else { throw failure(ESTALE, name) }
            guard name.withCString({ unlinkat(parent, $0, AT_REMOVEDIR) }) == 0 else { throw failure(errno, name) }
        } else {
            guard kind == mode_t(S_IFREG) || kind == mode_t(S_IFLNK) else { throw failure(ENOTSUP, name) }
            guard ExplorerRemovalIdentity(try lookup(parent, name)) == expected else { throw failure(ESTALE, name) }
            // unlinkat never follows a symbolic link. No recursive traversal via links.
            guard name.withCString({ unlinkat(parent, $0, 0) }) == 0 else { throw failure(errno, name) }
        }
    }
}
