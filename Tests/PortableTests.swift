import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct PortableTests {
    static func main() throws {
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--hold-suite-lock" {
            guard let lease = SuiteOperationLease.acquire(in: URL(fileURLWithPath: CommandLine.arguments[2])) else { exit(2) }
            FileHandle.standardOutput.write(Data([1]))
            withExtendedLifetime(lease) { Thread.sleep(forTimeInterval: 60) }
            return
        }
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            precondition(condition(), label); checks += 1; print("PASS: " + label)
        }
        var policy = NASPublicationPolicy()
        check(policy.method == .rename, "New job begins with exclusive rename")
        policy.unsupported(.rename)
        check(policy.method == .hardlink, "Only explicit unsupported rename advances to hardlink")
        policy.unsupported(.rename)
        check(policy.method == .hardlink, "Duplicate failure does not bypass hardlink")
        policy.unsupported(.hardlink)
        check(policy.method == .direct, "Unsupported hardlink advances to exclusive creation")
        policy.unsupported(.direct)
        check(policy.method == .direct, "No unsafe fourth publication method")
        check(NASPublicationPolicy().method == .rename, "Reconnect/new worker resets cache")
        check(NASAddress.fromMountIdentity("smbfs://user:secret@nas.local/share") == "smb://nas.local/share", "SMB URL drops credentials")
        check(NASAddress.fromMountIdentity("smbfs://user@nas.local/share%20name") == "smb://nas.local/share%20name", "SMB URL preserves escaped share name")
        check(NASAddress.fromMountIdentity("apfs:/dev/disk1") == nil, "Local volumes are not SMB addresses")
        check(NASAddress.fromMountIdentity("smbfs://nas.local/") == nil, "No ambiguous server-only reconnect URL")
        let defaults = UserDefaults.standard, key = "FolderCopy.test." + UUID().uuidString, legacy = key + ".legacy"
        defer { defaults.removeObject(forKey: key); defaults.removeObject(forKey: legacy) }
        defaults.set(["/Downloads", "/Pictures"], forKey: legacy)
        let migrated = ExplorerTab.restore(key: key, legacyKey: legacy)
        check(migrated.count == 2 && migrated[0].history == ["/Downloads"], "Legacy path tabs migrate")
        var first = migrated[0]; first.path = "/Downloads/Sub"; first.history = ["/Downloads", first.path]; first.index = 1
        let second = migrated[1]
        defaults.set(try JSONEncoder().encode([first, second]), forKey: key)
        let restored = ExplorerTab.restore(key: key, legacyKey: legacy)
        check(restored == [first, second], "Stable tab identities and independent history round trip")
        first.index = 500
        defaults.set(try JSONEncoder().encode([first]), forKey: key)
        let repaired = ExplorerTab.restore(key: key, legacyKey: legacy)
        check(repaired.first?.index == 0 && repaired.first?.history == [first.path], "Invalid stored history is reset safely")
        let old = ExplorerEntry(url: URL(fileURLWithPath: "/old"), isDirectory: false, size: 12, modified: nil, added: Date(timeIntervalSince1970: 10))
        let new = ExplorerEntry(url: URL(fileURLWithPath: "/new-folder"), isDirectory: true, size: nil, modified: nil, added: Date(timeIntervalSince1970: 20))
        let unknown = ExplorerEntry(url: URL(fileURLWithPath: "/unknown"), isDirectory: false, size: 5, modified: nil, added: nil)
        var sort = ExplorerSort()
        check([old, unknown, new].sorted(by: sort.ordered).map(\.id) == [new.id, old.id, unknown.id], "Default date added descending, unknown last, folders mixed")
        sort.select(.added)
        check([old, unknown, new].sorted(by: sort.ordered).map(\.id) == [old.id, new.id, unknown.id], "Ascending also keeps unknown dates last")
        let indexed = IndexedExplorerEntries([old, new, unknown])
        check(indexed.count == 3 && indexed[1].offset == 1 && indexed[1].element == new, "Indexed row collection preserves identities without extra tuple array")
        check(PilotLanguage.text("Darstellung", english: true) == "Appearance", "English toolbar label")
        check(PilotLanguage.text("Darstellung", english: false) == "Darstellung", "German toolbar label")
        check(PilotLanguage.text("Aktuellen Verzeichnispfad kopieren", english: true) == "Copy current directory path", "English tooltip")
        check(PilotLanguage.text("Aufräumen und Auftrag verwerfen", english: true) == "Clean up and discard job", "English safety dialog")
        check(PilotLanguage.text("/Volumes/Ordner/Kopieren", english: true) == "/Volumes/Ordner/Kopieren", "Paths stay unchanged")
        check(PilotLanguage.text("Quelle nicht verbunden: /Volumes/Dunkel", english: true) == "Source not connected: /Volumes/Dunkel", "Diagnostic prefix preserves path")
        check(PilotLanguage.text("42 kopiert, 3 übersprungen, 1 Fehler", english: true) == "42 copied, 3 skipped, 1 error", "Copy summary translation")
        check(PilotLanguage.text("4,37 TB frei · 3,4 TB belegt", english: true) == "4,37 TB free · 3,4 TB used", "Space summary translation")
        check(PilotLanguage.text("3 Treffer · Limit erreicht (2.000) · 1 Lesefehler · abgebrochen", english: true) == "3 results · limit reached (2,000) · 1 read error · cancelled", "Search summary translation")
        check(PilotLanguage.text("2 Ordner berechnet · Momentaufnahme", english: true) == "2 folders calculated · snapshot", "Folder size summary translation")
        check(PilotLanguage.text("Unrecognized system message", english: true) == "Unrecognized system message", "Unknown system diagnostics stay verbatim")
        let embedded = CardCopyHostConfiguration(bundleIdentifier: "local.foldercopy.light")
        let standalone = CardCopyHostConfiguration(bundleIdentifier: "local.cardcopy.app")
        let testHost = CardCopyHostConfiguration(bundleIdentifier: nil)
        check(embedded.embedded && !standalone.embedded && !testHost.embedded, "CardCopy host detection uses exact bundle identifier")
        check(standalone.supportName == "CardCopy" && standalone.preferencesSuite == nil && standalone.preferenceKey("sources") == "sources", "Standalone CardCopy retains original storage")
        check(embedded.supportName == "FileDuo/CardCopy" && embedded.preferencesSuite == "local.foldercopy.light.CardCopy" && embedded.preferenceKey("sources") == "CardCopyKit.sources", "Embedded CardCopy uses separate storage and namespaced keys")
        check(embedded.german(hostLanguage: nil, systemLanguage: "en-US"), "Embedded CardCopy defaults to German")
        check(!embedded.german(hostLanguage: "en", systemLanguage: "de-DE") && embedded.german(hostLanguage: "de", systemLanguage: "en-US"), "Embedded CardCopy follows FileDuo language")
        check(standalone.german(hostLanguage: "en", systemLanguage: "de-DE") && !standalone.german(hostLanguage: "de", systemLanguage: "en-US"), "Standalone CardCopy continues following system language")
        for mask in 0..<16 {
            let activity = HostActivity(transferRunning: mask & 1 != 0, transferPreview: mask & 2 != 0, explorerBusy: mask & 4 != 0, cardCopyBusy: mask & 8 != 0)
            check(activity.canSwitch, "B4 navigation stays enabled: active-state mask \(mask)")
            check(activity.canStartNewWork == (mask == 0), "B4 new-work policy: active-state mask \(mask)")
        }
        let lockDir = FileManager.default.temporaryDirectory.appendingPathComponent("fileduo-lock-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: lockDir) }
        var lease = SuiteOperationLease.acquire(in: lockDir)
        check(lease != nil, "Operation lease can be acquired")
        check(SuiteOperationLease.acquire(in: lockDir) == nil, "Independent descriptor cannot acquire a held lease")
        lease = nil
        check(SuiteOperationLease.acquire(in: lockDir) != nil, "Lease released after owner lifetime ends")
        let child = Process(), signal = Pipe()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        child.arguments = ["--hold-suite-lock", lockDir.path]; child.standardOutput = signal
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        check(signal.fileHandleForReading.readData(ofLength: 1) == Data([1]), "Independent process acquired shared lease")
        check(SuiteOperationLease.acquire(in: lockDir) == nil, "Second process is excluded while lease is held")
        child.terminate(); child.waitUntilExit()
        check(SuiteOperationLease.acquire(in: lockDir) != nil, "OS releases lock when owner process terminates")
        let lockFile = lockDir.appendingPathComponent("operation.lock")
        try FileManager.default.removeItem(at: lockFile)
        let victim = lockDir.appendingPathComponent("unrelated")
        try Data("keep".utf8).write(to: victim)
        try FileManager.default.createSymbolicLink(at: lockFile, withDestinationURL: victim)
        check(SuiteOperationLease.acquire(in: lockDir) == nil, "Symlink lock is rejected")
        let victimData = try Data(contentsOf: victim)
        check(victimData == Data("keep".utf8), "Rejected symlink does not change unrelated file")
        check(ExplorerTrashShortcut.matches(keyCode: 51, characters: nil, commandOnly: true), "Command physical Backspace recognized")
        check(ExplorerTrashShortcut.matches(keyCode: 0, characters: "\u{7f}", commandOnly: true), "Command DEL character recognized")
        check(ExplorerTrashShortcut.matches(keyCode: 0, characters: "\u{8}", commandOnly: true), "Command BS character recognized")
        check(!ExplorerTrashShortcut.matches(keyCode: 51, characters: nil, commandOnly: false), "Plain or modified Backspace rejected")
        check(!ExplorerTrashShortcut.matches(keyCode: 117, characters: "\u{7f}", commandOnly: true), "Forward delete rejected")
        check(!ExplorerTrashShortcut.matches(keyCode: 48, characters: "\t", commandOnly: true), "Command Tab untouched")
        for mask in 0..<32 {
            check(ExplorerTrashShortcut.permits(textEditing: mask & 1 != 0, modal: mask & 2 != 0, preview: mask & 4 != 0, repeated: mask & 8 != 0, hasSelection: mask & 16 == 0) == (mask == 0), "Trash safety gate mask \(mask)")
        }
        check(ExplorerNASDropPolicy.trashUnsupported(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTSUP))), "NAS unsupported operation eligible")
        check(ExplorerNASDropPolicy.trashUnsupported(NSError(domain: NSCocoaErrorDomain, code: 3328)), "Cocoa unsupported feature eligible")
        check(ExplorerNASDropPolicy.trashUnsupported(NSError(domain: NSCocoaErrorDomain, code: 512, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EXDEV))])), "Nested unsupported operation eligible")
        check(!ExplorerNASDropPolicy.trashUnsupported(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))), "Permission denial is not eligible")
        check(!ExplorerNASDropPolicy.trashUnsupported(NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))), "I/O failure is not eligible")
        check(!ExplorerNASDropPolicy.trashUnsupported(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))), "Missing file is not eligible")
        check(!ExplorerNASDropPolicy.trashUnsupported(NSError(domain: NSPOSIXErrorDomain, code: Int(EEXIST))), "Conflict is not eligible")
        check(ExplorerNASDropPolicy.insideRecycle("/Volumes/QNAP/@Recycle/a", root: "/Volumes/QNAP"), "QNAP recycle descendants protected")
        check(ExplorerNASDropPolicy.insideRecycle("/Volumes/Synology/#recycle", root: "/Volumes/Synology"), "Synology recycle root protected")
        check(!ExplorerNASDropPolicy.insideRecycle("/Volumes/QNAP/@Recycle-old/a", root: "/Volumes/QNAP"), "Sibling folder is not recycle directory")
        check(ExplorerNASDropPolicy.safeFolderDrop(["/a/x", "/a/y"], target: "/a/folder"), "Multiple siblings may be dropped onto folder")
        check(!ExplorerNASDropPolicy.safeFolderDrop(["/a/folder"], target: "/a/folder"), "Self drop rejected")
        check(!ExplorerNASDropPolicy.safeFolderDrop(["/a/folder"], target: "/a/folder/child"), "Descendant drop rejected")
        check(!ExplorerNASDropPolicy.safeFolderDrop(["/a/folder", "/a/folder/file"], target: "/b"), "Overlapping source entries rejected")
        check(!ExplorerNASDropPolicy.safeFolderDrop(["/a/x", "/a/x"], target: "/b"), "Duplicate source entries rejected")
        check(!ExplorerNASDropPolicy.safeFolderDrop([], target: "/b"), "Empty drag rejected")
        check(CopyTraversalPath.relative("/source/a/b.txt", to: "/source") == "a/b.txt", "Nested relative path preserves all components")
        check(CopyTraversalPath.relative("/source2/a", to: "/source") == nil, "Sibling prefix rejected")
        check(CopyTraversalPath.relative("/source/../outside", to: "/source") == nil, "Traversal rejected")
        check(CopyTraversalPath.relative("/source", to: "/source") == nil, "Root itself rejected")
        let traversalFixture = FileManager.default.temporaryDirectory.appendingPathComponent("duo-path-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: traversalFixture, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: traversalFixture) }
        let physicalRoot = traversalFixture.appendingPathComponent("physical")
        let aliasRoot = traversalFixture.appendingPathComponent("alias")
        let nested = physicalRoot.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: aliasRoot, withDestinationURL: physicalRoot)
        let leaf = nested.appendingPathComponent("file.txt")
        try Data("test".utf8).write(to: leaf)
        check(CopyTraversalPath.relativeEntry(leaf, root: aliasRoot) == "nested/file.txt", "Physical enumeration under aliased root")
        check(CopyTraversalPath.relativeEntry(aliasRoot.appendingPathComponent("nested/file.txt"), root: physicalRoot) == "nested/file.txt", "Aliased enumeration under physical root")
        let outside = traversalFixture.appendingPathComponent("outside.txt")
        try Data("outside".utf8).write(to: outside)
        let link = nested.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        check(CopyTraversalPath.relativeEntry(link, root: aliasRoot) == "nested/link", "Leaf symlink not resolved")
        check(CopyTraversalPath.relativeEntry(outside, root: aliasRoot) == nil, "Unrelated physical entry rejected")
        let remoteEntry = ExplorerEntry(url: old.url, isDirectory: old.isDirectory, size: old.size, modified: old.modified, added: old.added, remote: true)
        check(remoteEntry != old, "Remote icon metadata is part of row identity")
        let readTicket = ExplorerReadTicket()
        check(!readTicket.isCancelled, "New directory read is live")
        readTicket.cancel()
        check(readTicket.isCancelled, "Superseded directory read is cancelled")
        check((1...4).filter { ExplorerRefreshPolicy.shouldRefresh(visible: true, active: true, busy: false, loaded: true, watched: false, tick: $0) } == [2, 4], "Unwatched/NAS panes refresh twice per minute")
        check((1...4).filter { ExplorerRefreshPolicy.shouldRefresh(visible: true, active: true, busy: false, loaded: true, watched: true, tick: $0) } == [4], "Local watched pane retains minute fallback")
        check(!(1...4).contains { ExplorerRefreshPolicy.shouldRefresh(visible: false, active: true, busy: false, loaded: true, watched: false, tick: $0) }, "Hidden explorer does not poll directories")
        check(!ExplorerRefreshPolicy.shouldRefresh(visible: true, active: false, busy: false, loaded: true, watched: false, tick: 4), "Inactive app does not poll directories")
        check(!ExplorerRefreshPolicy.shouldRefresh(visible: true, active: true, busy: true, loaded: true, watched: false, tick: 4), "Busy explorer does not poll directories")
        check((1...4).filter { ExplorerRefreshPolicy.shouldRefreshDrives(visible: true, active: true, busy: false, tick: $0) } == [4], "Drive enumeration once per minute")
        let missingTrash = NSError(domain: NSCocoaErrorDomain, code: 3328, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -120)])
        check(ExplorerNASDropPolicy.volumeTrashMissing(missingTrash), "Exact QNAP no-Trash error may be cached")
        check(!ExplorerNASDropPolicy.volumeTrashMissing(NSError(domain: NSCocoaErrorDomain, code: 3328)), "Generic unsupported item error not cached volume-wide")
        let manyPaths = (0..<10_000).map { "/Volumes/NAS/Source/file-\($0)" }
        let policyStart = ProcessInfo.processInfo.systemUptime
        check(ExplorerNASDropPolicy.safeFolderDrop(manyPaths, target: "/Volumes/NAS/Target"), "10,000 sibling drop paths accepted without pairwise comparison")
        print(String(format: "MEASURE: 10,000-path pure drop policy %.3f s (not an SMB benchmark)", ProcessInfo.processInfo.systemUptime - policyStart))
        check(!ExplorerNASDropPolicy.safeFolderDrop(manyPaths + ["/Volumes/NAS/Source"], target: "/Volumes/NAS/Target"), "Selected ancestor rejects large overlapping drop")
        // Exercise the real descriptor-relative deletion implementation on temporary fixtures.
        let removalRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("duo-remove-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: removalRoot, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: removalRoot) }
        let rmFolder = removalRoot.appendingPathComponent("selected"), rmChild = rmFolder.appendingPathComponent("nested")
        let rmOutside = removalRoot.appendingPathComponent("keep.txt")
        try FileManager.default.createDirectory(at: rmChild, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: rmOutside)
        try Data("delete".utf8).write(to: rmChild.appendingPathComponent("file.txt"))
        try FileManager.default.createSymbolicLink(at: rmChild.appendingPathComponent("link"), withDestinationURL: rmOutside)
        func removalID(_ u: URL) throws -> ExplorerRemovalIdentity {
            var st = stat()
            guard u.path.withCString({ lstat($0, &st) }) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            return ExplorerRemovalIdentity(st)
        }
        let rootID = try removalID(removalRoot), folderID = try removalID(rmFolder), outsideID = try removalID(rmOutside)
        var denied = false
        do { try ExplorerNASRemoval.remove(parent: removalRoot.path, name: "selected", expectedParent: rootID, expectedEntry: outsideID) } catch { denied = true }
        check(denied && FileManager.default.fileExists(atPath: rmChild.path), "Changed top-level entry refuses recursive removal")
        denied = false
        do { try ExplorerNASRemoval.remove(parent: removalRoot.path, name: "../keep.txt", expectedParent: rootID, expectedEntry: outsideID) } catch { denied = true }
        check(denied && FileManager.default.fileExists(atPath: rmOutside.path), "Traversal name refused")
        denied = false
        do { try ExplorerNASRemoval.remove(parent: removalRoot.path, name: "selected", expectedParent: folderID, expectedEntry: folderID) } catch { denied = true }
        check(denied && FileManager.default.fileExists(atPath: rmChild.path), "Changed parent refuses recursive removal")
        try ExplorerNASRemoval.remove(parent: removalRoot.path, name: "selected", expectedParent: rootID, expectedEntry: folderID)
        check(!FileManager.default.fileExists(atPath: rmFolder.path), "Selected nonempty folder removed by descriptor-relative traversal")
        let outsideBytes = try Data(contentsOf: rmOutside)
        check(outsideBytes == Data("keep".utf8), "Symlink target outside selected folder preserved")
        let fileToRemove = removalRoot.appendingPathComponent("remove.txt")
        try Data("test".utf8).write(to: fileToRemove)
        try ExplorerNASRemoval.remove(parent: removalRoot.path, name: "remove.txt", expectedParent: rootID, expectedEntry: removalID(fileToRemove))
        check(!FileManager.default.fileExists(atPath: fileToRemove.path), "Selected regular file removed")
        // B10: mouse/keyboard selection has an independent anchor and lead.
        let interactionEntries = (0..<8).map { i in
            ExplorerEntry(url: URL(fileURLWithPath: "/test/row-\(i)"), isDirectory: false, size: Int64(i), modified: nil, added: nil)
        }
        let rowIDs = interactionEntries.map(\.id)
        func click(_ current: Set<String>, _ row: Int, anchor: String?, command: Bool = false, shift: Bool = false) -> ExplorerSelectionResult {
            ExplorerSelectionPolicy.select(current, clicked: rowIDs[row], ordered: interactionEntries, anchor: anchor, command: command, shift: shift)
        }
        let single = click([], 2, anchor: nil)
        check(single.paths == [rowIDs[2]] && single.anchor == rowIDs[2] && single.lead == rowIDs[2], "B10 single mouse selection records exact anchor and lead")
        let down = click(single.paths, 6, anchor: single.anchor, shift: true)
        check(down.paths == Set(rowIDs[2...6]) && down.lead == rowIDs[6] && down.anchor == rowIDs[2], "B10 Shift-click range ends on clicked row")
        let shrink = click(down.paths, 4, anchor: down.anchor, shift: true)
        check(shrink.paths == Set(rowIDs[2...4]) && shrink.lead == rowIDs[4], "B10 repeated Shift-click shrinks range at original anchor")
        let up = click(down.paths, 0, anchor: down.anchor, shift: true)
        check(up.paths == Set(rowIDs[0...2]) && up.lead == rowIDs[0], "B10 upward Shift-click uses visible order")
        let add = click(single.paths, 7, anchor: single.anchor, command: true)
        check(add.paths == [rowIDs[2], rowIDs[7]] && add.anchor == rowIDs[7], "B10 Command-click adds one row without losing previous selection")
        let remove = click(add.paths, 7, anchor: add.anchor, command: true)
        check(remove.paths == [rowIDs[2]] && remove.anchor == nil, "B10 Command-click removes selected row and stale anchor")
        let union = click([rowIDs[0], rowIDs[2]], 4, anchor: rowIDs[2], command: true, shift: true)
        check(union.paths == [rowIDs[0], rowIDs[2], rowIDs[3], rowIDs[4]], "B10 Command-Shift-click retains unrelated selections")
        let noAnchor = click([], 3, anchor: "/not-visible", shift: true)
        check(noAnchor.paths == [rowIDs[3]], "B10 stale anchor is ignored safely")
        let newSingle = click(down.paths, 7, anchor: down.anchor)
        check(newSingle.paths == [rowIDs[7]], "B10 plain click replaces old range")
        check(ExplorerSelectionPolicy.next(interactionEntries, current: down.paths, lead: down.lead, step: -1) == rowIDs[5], "B10 keyboard follows range lead instead of jumping to anchor")
        check(ExplorerSelectionPolicy.next(interactionEntries, current: up.paths, lead: up.lead, step: -1) == rowIDs[0], "B10 keyboard movement is bounded")
        check(ExplorerSelectionPolicy.next([], current: [], lead: nil, step: 1) == nil, "B10 empty list has no keyboard selection")
        check(ExplorerSelectionPolicy.next(interactionEntries, current: [], lead: nil, step: 1) == rowIDs[0], "B10 keyboard selects first entry from empty selection")
        let interactionIndex = ExplorerEntryIndex(interactionEntries)
        check(interactionIndex.selected([rowIDs[6], rowIDs[1], "/not-present"], in: interactionEntries).map(\.id) == [rowIDs[1], rowIDs[6]], "B10 indexed selection preserves directory entry order and ignores missing paths")
        check(interactionIndex.selected([], in: interactionEntries).isEmpty, "B10 empty indexed selection")
        let largeSelectionEntries = (0..<30_000).map { i in ExplorerEntry(url: URL(fileURLWithPath: "/test/large-\(i)"), isDirectory: false, size: 1, modified: nil, added: nil) }
        let largeIndex = ExplorerEntryIndex(largeSelectionEntries)
        let twoPaths = Set([largeSelectionEntries[101].id, largeSelectionEntries[29_999].id])
        let startSelectionTime = ProcessInfo.processInfo.systemUptime
        var lookupCount = 0
        for _ in 0..<1_000 { lookupCount += largeIndex.selected(twoPaths, in: largeSelectionEntries).count }
        check(lookupCount == 2_000, "B10 sparse selection remains correct in 30,000-entry directory")
        print(String(format: "MEASURE: 1,000 indexed 2-row lookups in 30,000 entries %.3f s (not a GUI/SMB benchmark)", ProcessInfo.processInfo.systemUptime - startSelectionTime))
        check(ExplorerNASDropPolicy.paneContainsDropTarget(pane: "/a", target: "/a"), "B11 loaded pane is a valid destination")
        check(ExplorerNASDropPolicy.paneContainsDropTarget(pane: "/a", target: "/a/sub"), "B11 direct child remains a valid destination")
        check(!ExplorerNASDropPolicy.paneContainsDropTarget(pane: "/a", target: "/a/sub/deep"), "B11 stale nested destination rejected")
        check(!ExplorerNASDropPolicy.paneContainsDropTarget(pane: "/a", target: "/b"), "B11 unrelated destination rejected")
        check(ExplorerNASDropPolicy.safePaneDrop(["/a/x", "/a/y"], target: "/b"), "B11 open directory accepts multiple sibling sources")
        check(!ExplorerNASDropPolicy.safePaneDrop(["/a/x"], target: "/a"), "B11 dropping into original directory rejected")
        check(!ExplorerNASDropPolicy.safePaneDrop(["/a"], target: "/a/sub"), "B11 descendant rejected")
        check(ExplorerNASDropPolicy.blankDropHeight(viewport: 500, itemCount: 0) == 500, "B11 empty pane fills viewport")
        check(ExplorerNASDropPolicy.blankDropHeight(viewport: 500, itemCount: 3) == 398, "B11 list blank area fills viewport")
        check(ExplorerNASDropPolicy.blankDropHeight(viewport: 500, itemCount: 10000) == 34, "B11 long list has bounded footer")
        check(ExplorerNASDropPolicy.blankDropHeight(viewport: 500, itemCount: 5, columns: 3, rowHeight: 108, spacing: 8) == 276, "B11 grid footer accounts for rows and spacing")
        print("\(checks) portable tests passed.")
    }
}
