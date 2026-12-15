import Foundation

@main struct SelfTest {
    static func main() {
        do { try run() }
        catch { fputs("CardCopy self-test failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("CardCopyTest-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        func dir(_ name: String) throws -> URL { let u = root.appendingPathComponent(name); try fm.createDirectory(at: u, withIntermediateDirectories: false); return u }
        let a = try dir("a"), b = try dir("b"), d = try dir("d"), e = try dir("e"), store = try dir("store")
        do {
        func check(_ condition: Bool, _ label: String) throws { guard condition else { throw CopyFailure("FAIL: " + label) }; print("PASS: " + label) }
        let same = Data("same".utf8), other = Data("different".utf8)
        for i in 0..<3001 { try Data("fixture \(i)".utf8).write(to: a.appendingPathComponent("file\(i).nef")) }
        try same.write(to: a.appendingPathComponent("same.nef")); try same.write(to: b.appendingPathComponent("same.nef"))
        try other.write(to: b.appendingPathComponent("file0.nef"))
        try same.write(to: b.appendingPathComponent("new.nef"))
        try same.write(to: e.appendingPathComponent("same.nef"))
        let f = StopFlag(); let w = Worker(flag: f, update: { s in if s.sourceLabel == L("Quelle 2 von 2: b", "Source 2 of 2: b") && s.verified >= 3001 { f.stop() } }, pick: { e }, testStore: store)
        let canonicalA = try w.canonical(a)
        let scanned = try w.scan(canonicalA, source: canonicalA)
        try check(scanned.count == 3002 && scanned.allSatisfy { $0.url.path == canonicalA.appendingPathComponent($0.relative).path && $0.url.resolvingSymlinksInPath().path == $0.url.path }, "enumerated paths retain canonical source spelling")
        w.run(sources: [a,b], target: d, alternative: e, resume: false)
        print("Cancellation test: verified=\(w.s.verified), errors=\(w.s.errors), fraction=\(w.s.fraction), source=\(w.s.sourceLabel), status=\(w.s.status)")
        try check(w.s.verified == 3001 && w.s.errors == 0 && w.s.fraction < 1 && w.s.status == L("Abgebrochen. Bereits geprüfte Dateien bleiben erhalten.", "Cancelled. Verified files are retained."), "3001 files then cancellation")
        do { try f.check(); throw CopyFailure("FAIL: cancellation flag was not set") } catch is CancellationError { print("PASS: cancellation flag was set") }
        // A missing output is retried rather than treated as complete.
        try fm.removeItem(at: d.appendingPathComponent("file1.nef"))
        let w2 = Worker(flag: StopFlag(), update: { _ in }, pick: { e }, testStore: store)
        w2.run(sources: [a,b], target: d, alternative: e, resume: true)
        try check(w2.s.fraction == 1 && w2.s.errors == 0 && w2.s.resumed == 3000 && w2.s.verified == 3003 && w2.s.existingI == 0 && w2.s.existingII == 2, "resume, missing output, 3005 files")
        try check(try Data(contentsOf: d.appendingPathComponent("file0.nef")) == Data("fixture 0".utf8), "primary not overwritten")
        try check(try Data(contentsOf: e.appendingPathComponent("file0.nef")) == other, "different collision routed to destination II")
        try check(try Data(contentsOf: e.appendingPathComponent("same.nef")) == same, "identical collision skipped")
        try check(try Data(contentsOf: d.appendingPathComponent("new.nef")) == same, "new file copied")
        let w3 = Worker(flag: StopFlag(), update: { _ in }, pick: { e }, testStore: store)
        w3.run(sources: [a,b], target: d, alternative: e, resume: true)
        try check(w3.s.errors > 0, "completed job cannot be resumed")
        let w4 = Worker(flag: StopFlag(), update: { _ in }, pick: { e }, testStore: store)
        w4.run(sources: [a], target: a, alternative: e, resume: false)
        try check(w4.s.errors > 0, "overlap rejected")
        let auto = try dir("Fotos")
        let small = try dir("small")
        try same.write(to: small.appendingPathComponent("photo.nef"))
        let autoII = automaticAlternative(auto)
        let w5 = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        w5.run(sources: [small], target: auto, alternative: nil, resume: false)
        try check(w5.s.errors == 0 && !fm.fileExists(atPath: autoII.path), "no conflict, no automatic folder")
        let repeated = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        repeated.run(sources: [small], target: auto, alternative: nil, resume: false)
        try check(repeated.s.errors == 0 && repeated.s.primary == 0 && repeated.s.alternate == 0 && repeated.s.existingI == 1 && repeated.s.completionNotice != nil && !fm.fileExists(atPath: autoII.path), "repeat does not create destination II")
        try other.write(to: small.appendingPathComponent("photo.nef"))
        let conflict = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        conflict.run(sources: [small], target: auto, alternative: nil, resume: false)
        try check(conflict.s.errors == 0 && conflict.s.alternate == 1, "different content creates destination II")
        let repeatedII = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        repeatedII.run(sources: [small], target: auto, alternative: nil, resume: false)
        try check(repeatedII.s.errors == 0 && repeatedII.s.alternate == 0 && repeatedII.s.existingII == 1, "repeat conflict skipped in destination II")
        try check(try Data(contentsOf: autoII.appendingPathComponent("photo.nef")) == other, "automatic folder contents")
        try check(try Data(contentsOf: auto.appendingPathComponent("photo.nef")) == same, "primary unchanged")
        try check(!fm.fileExists(atPath: autoII.appendingPathComponent("photo_1.nef").path), "no third identical copy")
        try fm.removeItem(at: auto.appendingPathComponent("photo.nef"))
        let onlyII = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        onlyII.run(sources: [small], target: auto, alternative: nil, resume: false)
        try check(onlyII.s.errors == 0 && onlyII.s.primary == 0 && onlyII.s.existingII == 1, "match in II even when I missing")
        try check(fm.fileExists(atPath: store.appendingPathComponent("SHA256-index.json").path), "persistent hash hints")
        try check(repeated.committedBytes == 0 && repeated.s.analysis.contains("0"), "analysis and zero copied bytes")
        let csv = try String(contentsOf: repeated.csvURL!, encoding: .utf8)
        try check(csv.contains("Timestamp;Event") && csv.contains("BEREITS IN ZIEL I"), "CSV report")
        let pause = StopFlag(); pause.pause(true); pause.stop()
        do { try pause.check(); throw CopyFailure("FAIL: paused cancellation") } catch is CancellationError { print("PASS: paused cancellation") }
        // A stale cache must never cause a false skip, even for equal-length contents.
        try Data("xxxx".utf8).write(to: small.appendingPathComponent("photo.nef"))
        let changed = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        changed.run(sources: [small], target: auto, alternative: nil, resume: false)
        try check(changed.s.errors == 0 && changed.s.primary == 1, "changed source not skipped by index")
        // Three sources: same name, two distinct contents, duplicate of each.
        let x = try dir("crossA"), y = try dir("crossB"), z = try dir("crossC"), cross = try dir("crossTarget")
        try same.write(to: x.appendingPathComponent("a.nef"))
        try same.write(to: y.appendingPathComponent("a.nef"))
        try other.write(to: x.appendingPathComponent("b.nef"))
        try same.write(to: y.appendingPathComponent("b.nef"))
        try same.write(to: z.appendingPathComponent("b.nef"))
        let crossWorker = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        crossWorker.run(sources: [x,y,z], target: cross, alternative: nil, resume: false)
        try check(crossWorker.s.errors == 0 && crossWorker.s.fraction == 1 && crossWorker.s.primary == 2 && crossWorker.s.alternate == 1 && crossWorker.s.plannedDuplicateI == 1 && crossWorker.s.plannedDuplicateII == 1 && crossWorker.s.existingI == 1 && crossWorker.s.existingII == 1, "cross-source plan and actual counts agree")
        try check(crossWorker.committedBytes == Int64(same.count * 2 + other.count), "cross-source bytes only count unique planned copies")
        let crossII = automaticAlternative(cross)
        try check(try Data(contentsOf: crossII.appendingPathComponent("b.nef")) == same, "cross-source conflict creates automatic II")
        try check(!fm.fileExists(atPath: crossII.appendingPathComponent("b_1.nef").path), "cross-source duplicate in II not numbered again")
        let again = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        again.run(sources: [x,y,z], target: cross, alternative: nil, resume: false)
        try check(again.s.errors == 0 && again.committedBytes == 0 && again.s.existingI + again.s.existingII == 5, "repeat across sources copies nothing")
        let noConflict = try dir("noConflict")
        let onlyA = try dir("onlyA"), onlyB = try dir("onlyB")
        try same.write(to: onlyA.appendingPathComponent("same.nef")); try same.write(to: onlyB.appendingPathComponent("same.nef"))
        let noII = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        noII.run(sources: [onlyA,onlyB], target: noConflict, alternative: nil, resume: false)
        try check(noII.s.errors == 0 && noII.s.primary == 1 && noII.s.plannedDuplicateI == 1 && !fm.fileExists(atPath: automaticAlternative(noConflict).path), "cross-source duplicate alone creates no II")
        let forced = try dir("alwaysII")
        let forcedWorker = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        forcedWorker.run(sources: [onlyA,onlyB], target: forced, alternative: nil, resume: false, alwaysCreateII: true)
        try check(forcedWorker.s.errors == 0 && forcedWorker.s.primary == 1 && forcedWorker.s.alternate == 0 && fm.fileExists(atPath: automaticAlternative(forced).path), "always create II without duplicate copy")
        let reportFolder = try dir("reportRetention")
        for i in 0..<7 {
            let base = reportFolder.appendingPathComponent("CardCopy-" + UUID().uuidString)
            for ext in ["txt", "csv"] {
                let file = base.appendingPathExtension(ext); try same.write(to: file)
                try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i+100))], ofItemAtPath: file.path)
            }
        }
        let unrelated = reportFolder.appendingPathComponent("unrelated.txt"); try same.write(to: unrelated)
        try ReportStore.trim(reportFolder)
        let remaining = try ReportStore.groups(reportFolder)
        try check(remaining.count == 5 && remaining.allSatisfy { $0.count == 2 }, "five paired reports retained")
        for group in remaining { try ReportStore.remove(group) }
        try check(try ReportStore.groups(reportFolder).isEmpty && fm.fileExists(atPath: unrelated.path), "delete reports only")
        let nikonSource = try dir("nikonSource"), nikonTarget = try dir("nikonTarget")
        try same.write(to: nikonSource.appendingPathComponent("NC_FLLST.DAT"))
        try same.write(to: nikonSource.appendingPathComponent("image.nef"))
        let nikon = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        nikon.forceUnsupportedRenameForTest = true
        nikon.forceUnsupportedLinkForTest = true
        nikon.run(sources: [nikonSource], target: nikonTarget, alternative: nil, resume: false)
        try check(nikon.s.errors == 0 && nikon.s.verified == 1 && nikon.s.systemSkipped == 1, "unsupported rename and link use verified direct copy; Nikon index skipped")
        try check(try Data(contentsOf: nikonTarget.appendingPathComponent("image.nef")) == same, "fallback image verified")
        try check(!fm.fileExists(atPath: nikonTarget.appendingPathComponent("NC_FLLST.DAT").path), "no Nikon index output")
        let directSource = try dir("directSource"), directTarget = try dir("directTarget")
        try same.write(to: directSource.appendingPathComponent("direct.nef"))
        let direct = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        direct.forceDirectPublicationForTest = true
        direct.run(sources: [directSource], target: directTarget, alternative: nil, resume: false)
        try check(direct.s.errors == 0 && direct.s.verified == 1 && direct.committedBytes == Int64(same.count), "forced exclusive direct publication")
        try check(try Data(contentsOf: directTarget.appendingPathComponent("direct.nef")) == same, "direct output verified")
        try other.write(to: directSource.appendingPathComponent("direct.nef"))
        let directConflict = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        directConflict.forceDirectPublicationForTest = true
        directConflict.run(sources: [directSource], target: directTarget, alternative: nil, resume: false)
        try check(directConflict.s.errors == 0 && directConflict.s.alternate == 1, "direct conflict routed to II")
        try check(try Data(contentsOf: directTarget.appendingPathComponent("direct.nef")) == same, "direct primary unchanged")
        let linkedSource = try dir("linkedSource"), linkedTarget = try dir("linkedTarget")
        try fm.createSymbolicLink(at: linkedSource.appendingPathComponent("linked.nef"), withDestinationURL: directSource.appendingPathComponent("direct.nef"))
        let symlinkWorker = Worker(flag: StopFlag(), update: { _ in }, pick: { nil }, testStore: store)
        symlinkWorker.run(sources: [linkedSource], target: linkedTarget, alternative: nil, resume: false)
        let linkedOutputs = try fm.contentsOfDirectory(atPath: linkedTarget.path)
        try check(symlinkWorker.s.errors > 0 && linkedOutputs.isEmpty, "source symlink still rejected after path normalization")
        print("ALL TESTS PASSED")
        } catch {
            let logs = store.appendingPathComponent("Protokolle", isDirectory: true)
            if let urls = try? fm.contentsOfDirectory(at: logs, includingPropertiesForKeys: [.contentModificationDateKey]) {
                let recent = urls.filter { $0.pathExtension == "txt" }.sorted {
                    ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                }.prefix(2)
                for url in recent {
                    if let handle = try? FileHandle(forReadingFrom: url) {
                        defer { try? handle.close() }
                        let size = (try? handle.seekToEnd()) ?? 0
                        try? handle.seek(toOffset: size > 32768 ? size - 32768 : 0)
                        let data = (try? handle.read(upToCount: 32768)) ?? Data()
                        let tail = String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(25).joined(separator: "\n")
                        fputs("\nCardCopy test log (last 25 lines): \(url.lastPathComponent)\n\(tail)\n", stderr)
                    }
                }
            }
            throw error
        }
    }
}
