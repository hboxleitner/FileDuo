import Foundation
import Darwin
import CryptoKit

@main struct NativeSafetyTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("FolderCopy-test-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        setenv("FOLDERCOPY_TEST_JOURNAL", root.appendingPathComponent("journals").path, 1)
        func require(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
            guard try condition() else { throw CopyFailure(detail: "FAIL: " + label) }; print("PASS: " + label)
        }
        func dir(_ name: String) throws -> URL { let u = root.appendingPathComponent(name); try fm.createDirectory(at: u, withIntermediateDirectories: false); return u }
        func bytes(_ u: URL) throws -> Data { try Data(contentsOf: u) }
        func job(_ source: URL, _ target: URL) throws -> Job {
            guard let sm = mountIdentity(source.path), let dm = mountIdentity(target.path) else { throw CopyFailure(detail: "Test mount missing") }
            var j = Job(); j.sources = [source.path]; j.target = target.path; j.sourceMounts = [source.path: sm]; j.nasIdentity = dm; j.explorerRoots = true; j.cleanupVersion = 1; return j
        }
        func engine(_ j: Job, _ recovering: Bool = false, control: Control = Control()) -> CopyEngine { CopyEngine(j, control, recovering: recovering, report: { _ in }, log: { print($0) }) }
        let input = try dir("Input"), output = try dir("Output")
        let srcNew = input.appendingPathComponent("new.txt"), srcExisting = input.appendingPathComponent("existing.txt")
        let original = Data(repeating: 0x5a, count: 2_500_000), sentinel = Data("DO NOT OVERWRITE".utf8)
        try original.write(to: srcNew); try Data("other source content".utf8).write(to: srcExisting)
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: srcNew.path)
        let destRoot = output.appendingPathComponent("Input"); try fm.createDirectory(at: destRoot, withIntermediateDirectories: false)
        let dstExisting = destRoot.appendingPathComponent("existing.txt"), dstNew = destRoot.appendingPathComponent("new.txt")
        try sentinel.write(to: dstExisting)
        let j = try job(input, output); let e = engine(j); _ = try e.run()
        try require(try SHA256.hash(data: bytes(srcNew)) == SHA256.hash(data: bytes(dstNew)), "Real shared copy engine: copied file SHA-256 matches")
        try require(try bytes(dstExisting) == sentinel, "Existing mismatched target is not overwritten")
        try require(try bytes(srcNew) == original, "Source unchanged")
        try require(e.p.verifiedBytes == Int64(original.count), "New byte count excludes skipped sentinel")
        let actualTime = try dstNew.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try require(actualTime.map { abs($0.timeIntervalSince(timestamp)) < 1 } == true, "Local file modification timestamp retained")
        let journal = try String(contentsOf: copyFileJournal(j), encoding: .utf8)
        let records = try journal.split(separator: "\n").map { try JSONDecoder().decode(CompletedCopyFile.self, from: Data($0.utf8)) }
        try require(records.count == 1 && records[0].file.path == dstNew.path, "Only newly copied file is in cleanup journal")
        var conflict = false
        do { _ = try engine(j, true).run() } catch { conflict = error is CopyConflict }
        try require(conflict, "Recovery stops on differing existing target")
        try require(try bytes(dstExisting) == sentinel, "Recovery conflict preserves sentinel")
        let cancelTarget = try dir("Cancelled"), cancelled = Control(); cancelled.cancel()
        var stopped = false
        do { _ = try engine(job(input, cancelTarget), control: cancelled).run() } catch { stopped = true }
        try require(stopped && (try fm.contentsOfDirectory(atPath: cancelTarget.path)).isEmpty, "Cancelled job creates no output")
        let wrongTarget = try dir("WrongMount"); var wrong = try job(input, wrongTarget); wrong.nasIdentity = "smbfs://wrong/share"
        var refused = false
        do { _ = try engine(wrong).run() } catch { refused = true }
        try require(refused && (try fm.contentsOfDirectory(atPath: wrongTarget.path)).isEmpty, "Wrong mount identity refuses all output")
        let forecastTarget = try dir("Preview"); let forecastJob = try job(input, forecastTarget)
        let plan = try engine(forecastJob).previewClassic()
        try require(plan.contains("2 voraussichtlich neu") && (try fm.contentsOfDirectory(atPath: forecastTarget.path)).isEmpty, "Read-only forecast does not write target")
        let from = root.appendingPathComponent("rename-from"), to = root.appendingPathComponent("rename-to")
        try original.write(to: from); try sentinel.write(to: to)
        let renameResult = from.path.withCString { a in to.path.withCString { b in Darwin.renamex_np(a, b, UInt32(RENAME_EXCL)) } }
        try require(renameResult != 0 && (try bytes(from)) == original && (try bytes(to)) == sentinel, "Exclusive rename primitive refuses existing destination")
        let fd = to.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600)) }; if fd >= 0 { Darwin.close(fd) }
        try require(fd < 0 && (try bytes(to)) == sentinel, "Exclusive creation primitive preserves existing file")
        let nonempty = try dir("Nonempty"); try sentinel.write(to: nonempty.appendingPathComponent("keep"))
        try require(nonempty.path.withCString { Darwin.rmdir($0) } != 0 && fm.fileExists(atPath: nonempty.appendingPathComponent("keep").path), "rmdir primitive preserves nonempty directory")
        print("Native engine and primitive tests finished. Actual NAS and GUI cleanup still require manual tests.")
    }
}
