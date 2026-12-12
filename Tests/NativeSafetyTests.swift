import Foundation
import Darwin
import CryptoKit

@main struct NativeSafetyTests {
    static func main() {
        do { try runTests() }
        catch {
            FileHandle.standardError.write(Data(("Native Sicherheitstests fehlgeschlagen: " + error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
    static func runTests() throws {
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
        let j = try job(input, output); let e = engine(j)
        var observed = Set<String>()
        try e.walk(input) { _, relative, _ in observed.insert(relative) }
        try require(observed == Set(["new.txt", "existing.txt"]), "Directory enumeration yields exact relative file names")
        _ = try e.run()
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
        let nestedInput = try dir("NestedInput"), nestedOutput = try dir("NestedOutput")
        let child = nestedInput.appendingPathComponent("a/b")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        try original.write(to: child.appendingPathComponent("nested.txt"))
        _ = try engine(job(nestedInput, nestedOutput)).run()
        let nestedResult = nestedOutput.appendingPathComponent("NestedInput/a/b/nested.txt")
        try require(try bytes(nestedResult) == original, "Nested directory copied to exact intended destination")
        let moveInput = try dir("MoveInput"), moveTarget = try dir("MoveTarget")
        let moveSource = moveInput.appendingPathComponent("move.txt"), moveDestination = moveTarget.appendingPathComponent("move.txt")
        try original.write(to: moveSource)
        try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: moveSource.path)
        guard let moveMount = mountIdentity(moveInput.path), let sourceID = copyIdentity(moveSource.path), let targetID = copyIdentity(moveTarget.path) else { throw CopyFailure(detail: "Move fixture identity missing") }
        // Conflict test of the actual regular-file fallback: source and sentinel must remain intact.
        try sentinel.write(to: moveDestination)
        var moveConflict = false
        do { _ = try ExplorerMoveWorker.verifiedFileMove(moveSource, moveDestination, mount: moveMount, sourceID: sourceID, targetID: targetID) } catch { moveConflict = true }
        try require(moveConflict && (try bytes(moveSource)) == original && (try bytes(moveDestination)) == sentinel, "Verified move refuses existing destination without touching either file")
        try fm.removeItem(at: moveDestination)
        let receipt = try ExplorerMoveWorker.verifiedFileMove(moveSource, moveDestination, mount: moveMount, sourceID: sourceID, targetID: targetID)
        try require(!fm.fileExists(atPath: moveSource.path) && (try bytes(moveDestination)) == original, "Verified file fallback removes source only after a successful copy")
        try require(sameCopyIdentity(receipt, copyIdentity(moveDestination.path)), "Move receipt matches destination identity")
        try require(!fm.fileExists(atPath: directCopyMarker(moveDestination).path), "Completed move retires pending marker")
        let folderToMove = moveInput.appendingPathComponent("folder")
        try fm.createDirectory(at: folderToMove, withIntermediateDirectories: false)
        try sentinel.write(to: folderToMove.appendingPathComponent("keep.txt"))
        guard let folderID = copyIdentity(folderToMove.path) else { throw CopyFailure(detail: "Folder identity missing") }
        let folderDestination = moveTarget.appendingPathComponent("folder")
        var refusedFolderFallback = false
        do { _ = try ExplorerMoveWorker.verifiedFileMove(folderToMove, folderDestination, mount: moveMount, sourceID: folderID, targetID: targetID) } catch { refusedFolderFallback = true }
        try require(refusedFolderFallback && fm.fileExists(atPath: folderToMove.appendingPathComponent("keep.txt").path) && !fm.fileExists(atPath: folderDestination.path), "Verified fallback refuses directories without deleting them")
        _ = try ExplorerMoveWorker.move(folderToMove, folderDestination, mount: moveMount, sourceID: folderID, targetID: targetID)
        try require(!fm.fileExists(atPath: folderToMove.path) && (try bytes(folderDestination.appendingPathComponent("keep.txt"))) == sentinel, "Native exclusive folder move succeeds")
        print("Native engine and primitive tests finished. Actual NAS and GUI cleanup still require manual tests.")
    }
}
