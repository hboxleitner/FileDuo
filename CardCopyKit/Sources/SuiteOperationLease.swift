import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// One local, per-user advisory lock shared by both B4 applications.
// Never unlink the lock file: doing so would split the lock into two inodes.
// Lifetime extends through worker completion and checkpoint/report finalization.
public final class SuiteOperationLease: @unchecked Sendable {
    private let fd: Int32
    private init(_ fd: Int32) { self.fd = fd }
    deinit { _ = flock(fd, LOCK_UN); _ = close(fd) }
    public static func acquire() -> SuiteOperationLease? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return acquire(in: support.appendingPathComponent("FileDuoSuite", isDirectory: true))
    }
    static func acquire(in directory: URL) -> SuiteOperationLease? {
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return nil }
        var dirInfo = stat()
        guard lstat(directory.path, &dirInfo) == 0, (dirInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR), dirInfo.st_uid == geteuid(), dirInfo.st_mode & 0o022 == 0 else { return nil }
        let path = directory.appendingPathComponent("operation.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_uid == geteuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { _ = close(fd); return nil }
        return SuiteOperationLease(fd)
    }
}
