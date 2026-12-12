import CardCopyKit
import SwiftUI
import QuickLook
import Quartz
import Darwin
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import UserNotifications

struct ExplorerResizeHandle: View {
    @Binding var width: Double
    var maximum: Double
    @State private var initial: Double?
    var body: some View {
        Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 1, height: 17)
            .frame(width: 10, height: 26).contentShape(Rectangle())
            .offset(x: -5)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if initial == nil { initial = width }
                    width = min(maximum, max(48, (initial ?? width) - Double(value.translation.width)))
                }.onEnded { _ in initial = nil })
            .help(L("Spaltengrenze ziehen"))
    }
}

@MainActor final class ExplorerStore: ObservableObject {
    var canStartMutation: () -> Bool = { false }
    private func acquireMutation() -> SuiteOperationLease? {
        guard canStartMutation() else { status = EN("Anderer Auftrag aktiv.", "Another job is active."); return nil }
        guard let lease = SuiteOperationLease.acquire() else { status = EN("Anderer Auftrag aktiv oder Auftragssperre nicht verfügbar.", "Another job is active or the operation lock is unavailable."); return nil }
        return lease
    }
    @Published var leftPath: String = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path
    @Published var rightPath: String = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path
    private var leftViewRevision = 0
    private var rightViewRevision = 0
    private struct VisibleKey: Equatable { let revision: Int; let query: String; let sort: ExplorerSort }
    private var leftVisibleCache: (key: VisibleKey, entries: [ExplorerEntry])?
    private var rightVisibleCache: (key: VisibleKey, entries: [ExplorerEntry])?
    private struct SelectedCache { let revision: Int; let selection: Set<String>; let entries: [ExplorerEntry] }
    private var leftSelectedCache: SelectedCache?, rightSelectedCache: SelectedCache?
    private var leftEntryIndex = ExplorerEntryIndex(), rightEntryIndex = ExplorerEntryIndex()
    func selectedEntries(left: Bool) -> [ExplorerEntry] {
        let selected = left ? leftSelection : rightSelection
        guard !selected.isEmpty else { return [] }
        let revision = left ? leftViewRevision : rightViewRevision
        if let cache = left ? leftSelectedCache : rightSelectedCache, cache.revision == revision, cache.selection == selected { return cache.entries }
        let result = (left ? leftEntryIndex : rightEntryIndex).selected(selected, in: left ? leftEntries : rightEntries)
        let cache = SelectedCache(revision: revision, selection: selected, entries: result)
        if left { leftSelectedCache = cache } else { rightSelectedCache = cache }
        return result
    }
    @Published var leftEntries: [ExplorerEntry] = [] { didSet { leftEntryIndex = ExplorerEntryIndex(leftEntries); leftViewRevision &+= 1; leftVisibleCache = nil; leftSelectedCache = nil } }
    @Published var rightEntries: [ExplorerEntry] = [] { didSet { rightEntryIndex = ExplorerEntryIndex(rightEntries); rightViewRevision &+= 1; rightVisibleCache = nil; rightSelectedCache = nil } }
    func visibleEntries(left: Bool, query: String, sort: ExplorerSort) -> [ExplorerEntry] {
        let key = VisibleKey(revision: left ? leftViewRevision : rightViewRevision, query: query, sort: sort)
        if let cache = left ? leftVisibleCache : rightVisibleCache, cache.key == key { return cache.entries }
        let source = left ? leftEntries : rightEntries
        let sizes = left ? leftMeasured : rightMeasured
        var result = query.isEmpty ? source : source.filter { $0.name.localizedCaseInsensitiveContains(query) }
        if !sizes.isEmpty { result = result.map { e in sizes[e.url.path].map { ExplorerEntry(url: e.url, isDirectory: e.isDirectory, size: $0, modified: e.modified, added: e.added, remote: e.remote) } ?? e } }
        result.sort { sort.ordered($0, $1) }
        if left { leftVisibleCache = (key, result) } else { rightVisibleCache = (key, result) }
        return result
    }
    @Published var leftSelection = Set<String>()
    @Published var rightSelection = Set<String>()
    @Published var status = "Bereit"
    @Published var info = "Dateien und Ordner können in beide Richtungen kopiert werden."
    @Published var busy = false
    @Published var failed = false
    @Published var skippedCount = 0
    @Published var leftLoaded: String?
    @Published var rightLoaded: String?
    @Published var progress: Double = 0
    @Published var currentItem = ""
    @Published var copyBytes: Int64 = 0
    @Published var copyVerifiedBytes: Int64 = 0
    @Published var copyTotal: Int64 = 0
    @Published var copyRate: Double = 0
    @Published var copyDuration: Double = 0
    var onCopyRecord: ((Record) -> Void)?
    @Published var copiedCount = 0
    @Published var remainingCount = 0
    @Published private(set) var leftTabs = ExplorerTab.restore(key: "explorerTabsLeftV2", legacyKey: "explorerTabsLeft")
    @Published private(set) var rightTabs = ExplorerTab.restore(key: "explorerTabsRightV2", legacyKey: "explorerTabsRight")
    @Published private(set) var leftActiveTab: UUID?
    @Published private(set) var rightActiveTab: UUID?
    private func persistTabs(left: Bool) {
        let tabs = left ? leftTabs : rightTabs
        if let data = try? JSONEncoder().encode(tabs) { UserDefaults.standard.set(data, forKey: left ? "explorerTabsLeftV2" : "explorerTabsRightV2") }
        UserDefaults.standard.set((left ? leftActiveTab : rightActiveTab)?.uuidString, forKey: left ? "explorerActiveTabLeft" : "explorerActiveTabRight")
    }
    private func syncActiveTab(left: Bool, path: String) {
        guard let id = left ? leftActiveTab : rightActiveTab else { return }
        var tabs = left ? leftTabs : rightTabs
        guard let slot = tabs.firstIndex(where: { $0.id == id }) else { return }
        let history = left ? leftHistory : rightHistory
        let index = left ? leftIndex : rightIndex
        guard history.indices.contains(index), history[index] == path else { return }
        var updated = tabs[slot]; updated.path = path; updated.history = history; updated.index = index
        guard updated != tabs[slot] else { return }
        tabs[slot] = updated
        if left { leftTabs = tabs } else { rightTabs = tabs }
        persistTabs(left: left)
    }
    private func restoreActiveTab(left: Bool) {
        guard rememberPaths else { return }
        let path = left ? leftPath : rightPath
        let tabs = left ? leftTabs : rightTabs
        let id = UserDefaults.standard.string(forKey: left ? "explorerActiveTabLeft" : "explorerActiveTabRight").flatMap { UUID(uuidString: $0) }
        guard let tab = tabs.first(where: { $0.id == id && $0.path == path }) else { return }
        if left { leftActiveTab = tab.id; leftHistory = tab.history; leftIndex = tab.index }
        else { rightActiveTab = tab.id; rightHistory = tab.history; rightIndex = tab.index }
    }
    func activateTab(_ id: UUID, left: Bool) {
        guard !busy, let tab = (left ? leftTabs : rightTabs).first(where: { $0.id == id }) else { return }
        if left { leftActiveTab = id; leftHistory = tab.history; leftIndex = tab.index; leftPath = tab.path }
        else { rightActiveTab = id; rightHistory = tab.history; rightIndex = tab.index; rightPath = tab.path }
        persistTabs(left: left)
        refresh(sideLeft: left, recordHistory: false, historyIndex: tab.index)
    }
    func addTab(path: String, left: Bool) {
        guard !busy else { return }
        var tabs = left ? leftTabs : rightTabs
        if let existing = tabs.first(where: { $0.path == path }) { activateTab(existing.id, left: left); return }
        guard tabs.count < 20 else { return }
        let tab = ExplorerTab(path: path); tabs.append(tab)
        if left { leftTabs = tabs } else { rightTabs = tabs }
        activateTab(tab.id, left: left)
    }
    func closeTab(_ id: UUID, left: Bool) {
        guard !busy else { return }
        var tabs = left ? leftTabs : rightTabs
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: index)
        if left { leftTabs = tabs } else { rightTabs = tabs }
        if (left ? leftActiveTab : rightActiveTab) == id {
            if !tabs.isEmpty { activateTab(tabs[min(index, tabs.count - 1)].id, left: left) }
            else { if left { leftActiveTab = nil } else { rightActiveTab = nil } }
        }
        persistTabs(left: left)
    }
    func reorderTab(_ source: UUID, before destination: UUID, left: Bool) {
        guard !busy, source != destination else { return }
        var tabs = left ? leftTabs : rightTabs
        guard let from = tabs.firstIndex(where: { $0.id == source }), let to = tabs.firstIndex(where: { $0.id == destination }) else { return }
        let tab = tabs.remove(at: from); tabs.insert(tab, at: to)
        if left { leftTabs = tabs } else { rightTabs = tabs }; persistTabs(left: left)
    }
    @Published private var leftHistory: [String] = []
    @Published private var rightHistory: [String] = []
    @Published private var leftIndex = -1
    @Published private var rightIndex = -1
    private let fm = FileManager.default
    @Published var favorites: [String] = UserDefaults.standard.stringArray(forKey: "explorerFavorites") ?? []
    @Published private(set) var favoriteMetadata: [String: FavoriteMetadata] = (try? JSONDecoder().decode([String: FavoriteMetadata].self, from: UserDefaults.standard.data(forKey: "explorerFavoriteMetadata") ?? Data())) ?? [:]
    func favoriteTitle(_ path: String) -> String {
        let title = favoriteMetadata[path]?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? path : title
    }
    func favoriteGroup(_ path: String) -> String {
        let group = favoriteMetadata[path]?.group.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return group.isEmpty ? "Favoriten" : group
    }
    var favoriteGroups: [String] { var seen = Set<String>(); return favorites.map { favoriteGroup($0) }.filter { seen.insert($0).inserted } }
    func editFavorite(_ path: String, title: String?, group: String?) {
        guard favorites.contains(path) else { return }
        var metadata = favoriteMetadata[path] ?? FavoriteMetadata()
        if let title { metadata.title = String(title.prefix(120)) }; if let group { metadata.group = String(group.prefix(80)) }
        favoriteMetadata[path] = metadata; persistFavorites()
    }
    func moveFavorite(_ path: String, offset: Int) {
        guard let index = favorites.firstIndex(of: path), favorites.indices.contains(index + offset) else { return }
        favorites.swapAt(index, index + offset); persistFavorites()
    }
    private func persistFavorites() {
        UserDefaults.standard.set(favorites, forKey: "explorerFavorites")
        if let data = try? JSONEncoder().encode(favoriteMetadata) { UserDefaults.standard.set(data, forKey: "explorerFavoriteMetadata") }
    }
    @Published var rememberPaths = UserDefaults.standard.bool(forKey: "explorerRemember") { didSet { UserDefaults.standard.set(rememberPaths, forKey: "explorerRemember") } }
    @Published var showHidden = false
    @Published var leftUsed: Double?
    @Published var rightUsed: Double?
    @Published var leftSpace = ""
    @Published var rightSpace = ""
    @Published var leftMeasured: [String: Int64] = [:] { didSet { leftViewRevision &+= 1; leftVisibleCache = nil; leftSelectedCache = nil } }
    @Published var rightMeasured: [String: Int64] = [:] { didSet { rightViewRevision &+= 1; rightVisibleCache = nil; rightSelectedCache = nil } }
    @Published var leftMeasure: Control?
    @Published var rightMeasure: Control?
    @Published var leftMeasureStatus = ""
    @Published var rightMeasureStatus = ""
    private var leftMeasureTicket = UUID()
    private var rightMeasureTicket = UUID()
    private let leftMeasureQueue = DispatchQueue(label: "explorer.measure.left", qos: .utility)
    private let rightMeasureQueue = DispatchQueue(label: "explorer.measure.right", qos: .utility)
    private var sizeCache: [String: (bytes: Int64, date: Date, modified: Date?)] = [:]
    private func invalidateSizes(relatedTo path: String) {
        let prefix = path == "/" ? "/" : path + "/"
        sizeCache = sizeCache.filter { key, _ in key != path && !key.hasPrefix(prefix) && !path.hasPrefix(key == "/" ? "/" : key + "/") }
    }
    func autoMeasure(left: Bool) {
        let ticket = UUID()
        let previous = left ? leftMeasure : rightMeasure
        previous?.cancel()
        if left { leftMeasureTicket = ticket; if previous != nil { leftMeasure = nil } }
        else { rightMeasureTicket = ticket; if previous != nil { rightMeasure = nil } }
        let path = left ? leftPath : rightPath
        guard workspaceVisible, !busy, (left ? leftLoaded : rightLoaded) == path else { return }
        let hasSelection = !(left ? leftSelection : rightSelection).isEmpty
        let status = ""
        if left { if leftMeasureStatus != status { leftMeasureStatus = status } }
        else { if rightMeasureStatus != status { rightMeasureStatus = status } }
        guard hasSelection else { return }
        // Mouse highlighting does not wait for folder metadata or recursive SMB work.
        // Superseded timers and workers must not publish old selection results.
        DispatchQueue.main.asyncAfter(deadline: .now() + ((left ? leftRemote : rightRemote) ? 0.9 : 0.35)) { [weak self] in
            guard let self, (left ? self.leftMeasureTicket : self.rightMeasureTicket) == ticket,
                  self.workspaceVisible, !self.busy, (left ? self.leftLoaded : self.rightLoaded) == path,
                  (left ? self.leftPath : self.rightPath) == path else { return }
            self.prepareMeasurement(left: left)
        }
    }
    private func prepareMeasurement(left: Bool) {
        let selectedFolders = selectedEntries(left: left).filter { $0.isDirectory }
        guard !selectedFolders.isEmpty else { return }
        let lifetime: TimeInterval = (left ? leftRemote : rightRemote) ? 60 : 30
        let now = Date()
        let cached = selectedFolders.compactMap { e -> (String, Int64)? in
            guard let c = sizeCache[e.id], now.timeIntervalSince(c.date) < lifetime, c.modified == e.modified else { return nil }
            return (e.id, c.bytes)
        }
        let known = Dictionary(uniqueKeysWithValues: cached)
        let items = selectedFolders.filter { known[$0.id] == nil }
        // Keep measured snapshots for other rows in this directory. Clicking a
        // different file no longer clears, remaps and re-sorts the entire list.
        var snapshot = left ? leftMeasured : rightMeasured
        for item in items { snapshot.removeValue(forKey: item.id) }
        snapshot.merge(known) { _, value in value }
        if snapshot.count > 512 {
            let selected = left ? leftSelection : rightSelection
            snapshot = snapshot.filter { selected.contains($0.key) }
        }
        if left { if leftMeasured != snapshot { leftMeasured = snapshot } }
        else { if rightMeasured != snapshot { rightMeasured = snapshot } }
        if !cached.isEmpty { if left { leftMeasureStatus = "Zwischengespeicherte Momentaufnahme" } else { rightMeasureStatus = "Zwischengespeicherte Momentaufnahme" } }
        guard !items.isEmpty else { return }
        measure(items, left: left)
    }
    func stopMeasurement(left: Bool) {
        if left { leftMeasureTicket = UUID() } else { rightMeasureTicket = UUID() }
        guard let control = left ? leftMeasure : rightMeasure else { return }
        control.cancel()
        if left { leftMeasureStatus = "Breche Berechnung ab …" } else { rightMeasureStatus = "Breche Berechnung ab …" }
    }
    func measure(_ entries: [ExplorerEntry], left: Bool) {
        guard !entries.isEmpty, (left ? leftMeasure : rightMeasure) == nil else { return }
        let control = Control()
        let path = left ? leftPath : rightPath
        if left { leftMeasure = control; leftMeasureStatus = "Berechne Ordnergrößen …" } else { rightMeasure = control; rightMeasureStatus = "Berechne Ordnergrößen …" }
        (left ? leftMeasureQueue : rightMeasureQueue).async { [weak self] in
            var results: [String: Int64] = [:]
            var failures = 0
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
            for entry in entries {
                if control.stopped { break }
                var incomplete = false
                var bytes: Int64 = 0
                do {
                    let root = try entry.url.resourceValues(forKeys: keys)
                    guard root.isDirectory == true, root.isSymbolicLink != true else { failures += 1; continue }
                    guard let iterator = FileManager.default.enumerator(at: entry.url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in incomplete = true; return !control.stopped }) else { failures += 1; continue }
                    while !control.stopped, let item = iterator.nextObject() as? URL {
                        autoreleasepool {
                            do {
                                let values = try item.resourceValues(forKeys: keys)
                                if values.isSymbolicLink == true { iterator.skipDescendants(); return }
                                if values.isRegularFile == true {
                                    if let size = values.fileSize { bytes += Int64(size) } else { incomplete = true }
                                }
                            } catch { incomplete = true }
                        }
                    }
                    if !control.stopped { if incomplete { failures += 1 } else { results[entry.url.path] = bytes } }
                } catch { failures += 1 }
            }
            DispatchQueue.main.async {
                guard let self, (left ? self.leftMeasure : self.rightMeasure) === control else { return }
                let same = (left ? self.leftPath : self.rightPath) == path
                if same && !control.stopped { for entry in entries { if let bytes = results[entry.url.path] { self.sizeCache[entry.url.path] = (bytes, Date(), entry.modified) } }; if self.sizeCache.count > 256 { self.sizeCache.removeAll() } }
                let status = control.stopped ? "Berechnung abgebrochen" : "\(results.count) Ordner berechnet" + (failures > 0 ? " · \(failures) nicht vollständig lesbar" : " · Momentaufnahme")
                if left { self.leftMeasure = nil; if same { self.leftMeasured.merge(results) { _, new in new }; self.leftMeasureStatus = status } }
                else { self.rightMeasure = nil; if same { self.rightMeasured.merge(results) { _, new in new }; self.rightMeasureStatus = status } }
            }
        }
    }
    private var leftGeneration = UUID(), rightGeneration = UUID()
    private var leftReadTicket = ExplorerReadTicket(), rightReadTicket = ExplorerReadTicket()
    private var workspaceVisible = true
    private(set) var leftMount: String?, rightMount: String?
    private var leftDirectoryID: CreatedCopyDirectory?, rightDirectoryID: CreatedCopyDirectory?
    private(set) var leftRemote = false, rightRemote = false
    func setWorkspaceVisible(_ visible: Bool) {
        guard workspaceVisible != visible else { return }
        workspaceVisible = visible
        if visible {
            refreshDrives()
            if !busy {
                if leftLoaded == leftPath { refresh(sideLeft: true, recordHistory: false, automatic: true) }
                else { refresh(sideLeft: true) }
                if rightLoaded == rightPath { refresh(sideLeft: false, recordHistory: false, automatic: true) }
                else { refresh(sideLeft: false) }
                if !leftSelection.isEmpty { autoMeasure(left: true) }
                if !rightSelection.isEmpty { autoMeasure(left: false) }
            }
        } else {
            stopMeasurement(left: true); stopMeasurement(left: false)
            leftReadTicket.cancel(); rightReadTicket.cancel()
            leftGeneration = UUID(); rightGeneration = UUID()
            leftReading = false; rightReading = false
        }
    }
    private var leftReading = false, rightReading = false
    private let leftQueue = DispatchQueue(label: "explorer.left", qos: .utility)
    private let rightQueue = DispatchQueue(label: "explorer.right", qos: .utility)
    private var timer: Timer?
    private var refreshTick = 0
    private var leftWatch: DispatchSourceFileSystemObject?, rightWatch: DispatchSourceFileSystemObject?
    private var leftWatchPath: String?, rightWatchPath: String?
    private var leftWatchPending = false, rightWatchPending = false
    private func stopWatch(left: Bool) {
        if left { leftWatch?.cancel(); leftWatch = nil; leftWatchPath = nil; leftWatchPending = false }
        else { rightWatch?.cancel(); rightWatch = nil; rightWatchPath = nil; rightWatchPending = false }
    }
    private func watchDirectory(_ path: String, left: Bool, local: Bool) {
        guard local else { stopWatch(left: left); return }
        guard (left ? leftWatchPath : rightWatchPath) != path else { return }
        stopWatch(left: left)
        let fd = path.withCString { Darwin.open($0, O_EVTONLY | O_CLOEXEC) }
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete, .revoke], queue: .main)
        source.setCancelHandler { _ = Darwin.close(fd) }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, (left ? self.leftWatchPath : self.rightWatchPath) == path, !(left ? self.leftWatchPending : self.rightWatchPending) else { return }
                if left { self.leftWatchPending = true } else { self.rightWatchPending = true }
                self.finishWatchRefresh(path, left: left)
            }
        }
        if left { leftWatch = source; leftWatchPath = path } else { rightWatch = source; rightWatchPath = path }
        source.resume()
    }
    private func finishWatchRefresh(_ path: String, left: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, (left ? self.leftWatchPath : self.rightWatchPath) == path else { return }
            guard self.workspaceVisible, !self.busy, (left ? self.leftPath : self.rightPath) == path else {
                if left { self.leftWatchPending = false } else { self.rightWatchPending = false }; return
            }
            if left ? self.leftReading : self.rightReading { self.finishWatchRefresh(path, left: left); return }
            if left { self.leftWatchPending = false } else { self.rightWatchPending = false }
            guard (left ? self.leftLoaded : self.rightLoaded) == path else { return }
            self.refresh(sideLeft: left, recordHistory: false, automatic: true)
        }
    }
    init() {
        if let data = try? Data(contentsOf: copyCheckpoint) { pendingCopy = try? JSONDecoder().decode(Job.self, from: data) }
        if let job = pendingCopy, fm.fileExists(atPath: cleanupIntentURL.path) {
            let intent = (try? Data(contentsOf: cleanupIntentURL)).flatMap { try? JSONDecoder().decode(CleanupIntent.self, from: $0) }
            // A malformed intent is conservatively treated as pending.
            if intent == nil || intent?.jobID == job.id { cleanupPending = true; failed = true; status = "Aufräumen unterbrochen"; info = "Bitte Aufräumen erneut ausführen, bevor der Auftrag fortgesetzt wird." }
        }
        if rememberPaths { leftPath = UserDefaults.standard.string(forKey: "explorerLeft") ?? leftPath; rightPath = UserDefaults.standard.string(forKey: "explorerRight") ?? rightPath }
        restoreActiveTab(left: true); restoreActiveTab(left: false)
        refreshBoth(); refreshDrives()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }
                self.refreshTick = (self.refreshTick + 1) % 4
                let active = NSApp.isActive
                if ExplorerRefreshPolicy.shouldRefreshDrives(visible: self.workspaceVisible, active: active, busy: self.busy, tick: self.refreshTick) { self.refreshDrives() }
                if ExplorerRefreshPolicy.shouldRefresh(visible: self.workspaceVisible, active: active, busy: self.busy, loaded: self.leftLoaded == self.leftPath, watched: self.leftWatch != nil, tick: self.refreshTick) { self.refresh(sideLeft: true, recordHistory: false, automatic: true) }
                if ExplorerRefreshPolicy.shouldRefresh(visible: self.workspaceVisible, active: active, busy: self.busy, loaded: self.rightLoaded == self.rightPath, watched: self.rightWatch != nil, tick: self.refreshTick) { self.refresh(sideLeft: false, recordHistory: false, automatic: true) } }
        }
    }
    func navigate(_ path: String, left: Bool) { guard !busy else { return }; if left { leftPath = path } else { rightPath = path }; refresh(sideLeft: left) }
    func home(left: Bool) { navigate(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory() + "/Downloads", left: left) }
    func favorite(_ path: String) { if favorites.contains(path) { favorites.removeAll { $0 == path }; favoriteMetadata.removeValue(forKey: path) } else { favorites.append(path) }; persistFavorites() }
    func trash(_ paths: Set<String>, left: Bool, confirm: Bool = true) {
        guard let lease = acquireMutation() else { return }
        guard canStartMutation() else { return }
        guard !busy, pendingCopy == nil, let loaded = left ? leftLoaded : rightLoaded,
              loaded == (left ? leftPath : rightPath), !paths.isEmpty else { return }
        let items = (left ? leftEntries : rightEntries).filter { paths.contains($0.url.path) && $0.url.deletingLastPathComponent().path == loaded }
        guard !items.isEmpty else { return }
        let directNAS = !confirm // Explicitly requested Finder-style keyboard action.
        if confirm {
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = EN("\(items.count) Einträge in den Papierkorb verschieben?", "Move \(items.count) items to Trash?")
        alert.informativeText = loaded + "\n" + items.prefix(8).map { $0.name }.joined(separator: "\n") + (items.count > 8 ? "\n…" : "") + EN("\nOhne Papierkorb kann die Löschung auf einem NAS endgültig sein. Dateien und Ordner sind betroffen.", "\nIf Trash is unavailable, deletion on a NAS may be permanent. Files and folders are affected.")
        alert.addButton(withTitle: L("Papierkorb")); alert.addButton(withTitle: L("Abbrechen"))
        alert.buttons[0].keyEquivalent = ""; alert.buttons[1].keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        guard let expectedMount = left ? leftMount : rightMount,
              let expectedParent = left ? leftDirectoryID : rightDirectoryID else { status = "Laufwerk nicht verfügbar"; return }
        stopMeasurement(left: true); stopMeasurement(left: false)
        busy = true; failed = false; status = "Verschiebe in Papierkorb …"
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fm = FileManager.default
            let volume = try? URL(fileURLWithPath: loaded).resourceValues(forKeys: [.volumeURLKey])
            var count = 0; var errors: [String] = []; var notes: [String] = []
            // The selected top-level entries are revalidated before descriptor-relative removal.
            var serverRemoval: [(url: URL, identity: CreatedCopyDirectory)] = []
            let logURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FolderCopyLight").appendingPathComponent("trash-" + UUID().uuidString + ".log")
            func describe(_ error: Error) -> String {
                let e = error as NSError
                let underlying = (e.userInfo[NSUnderlyingErrorKey] as? NSError).map { " [\($0.domain) \($0.code): \($0.localizedDescription)]" } ?? ""
                return "\(e.domain) \(e.code): \(e.localizedDescription)" + underlying
            }
            func removableEntry(_ path: String) -> Bool {
                var st = stat()
                guard path.withCString({ Darwin.lstat($0, &st) }) == 0 else { return false }
                let kind = st.st_mode & mode_t(S_IFMT)
                return kind == mode_t(S_IFREG) || kind == mode_t(S_IFDIR)
            }
            let parentIdentity = sameCopyIdentity(expectedParent, copyIdentity(loaded)) ? expectedParent : nil
            var cachedMissingTrash: NSError?
            var recycleCandidates: [URL]?
            for item in items {
                var original: CreatedCopyDirectory?
                do {
                    guard let parentIdentity, sameCopyIdentity(parentIdentity, copyIdentity(loaded)), mountIdentity(loaded) == expectedMount, mountIdentity(item.url.path) == expectedMount, !(loaded.hasPrefix("/Volumes/") && volume?.volume?.path == "/") else { throw CopyFailure(detail: "Laufwerk nicht verfügbar") }
                    guard let before = copyIdentity(item.url.path), before.inode != 0 else { throw CopyFailure(detail: "Eintrag nicht verfügbar") }
                    original = before
                    // Never move the recycle directory itself or items already inside it.
                    if expectedMount.hasPrefix("smbfs:"), let root = volume?.volume,
                       ExplorerNASDropPolicy.insideRecycle(item.url.path, root: root.path) { throw CopyFailure(detail: "Netzwerkpapierkorb ist geschützt") }
                    do {
                        if let cachedMissingTrash { throw cachedMissingTrash }
                        try fm.trashItem(at: item.url, resultingItemURL: nil)
                        notes.append("Native Trash: " + item.url.path)
                    } catch {
                        notes.append("Native Trash unavailable: " + item.url.path + " · " + describe(error))
                        if expectedMount.hasPrefix("smbfs:"), ExplorerNASDropPolicy.volumeTrashMissing(error as NSError) { cachedMissingTrash = error as NSError }
                        guard expectedMount.hasPrefix("smbfs:"), ExplorerNASDropPolicy.trashUnsupported(error as NSError), let root = volume?.volume,
                              let current = copyIdentity(item.url.path), current.device == before.device, current.inode == before.inode,
                              mountIdentity(item.url.path) == expectedMount,
                              item.url.standardizedFileURL.resolvingSymlinksInPath().path == item.url.standardizedFileURL.path else { throw error }
                        // Only an existing, unambiguous NAS recycle directory at the mounted share root.
                        // Never create a recycle directory, never delete a source, never overwrite.
                        if recycleCandidates == nil {
                            recycleCandidates = ["@Recycle", "#recycle"].map { root.appendingPathComponent($0, isDirectory: true) }.filter { candidate in
                                guard let v = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), v.isDirectory == true, v.isSymbolicLink == false else { return false }
                                return candidate.standardizedFileURL.resolvingSymlinksInPath().path == candidate.standardizedFileURL.path && mountIdentity(candidate.path) == expectedMount
                            }
                        }
                        let candidates = recycleCandidates ?? []
                        guard candidates.count == 1, let recycle = candidates.first,
                              !item.url.path.hasPrefix(recycle.path + "/"), item.url.path != recycle.path,
                              !recycle.path.hasPrefix(item.url.path + "/"),
                              mountIdentity(loaded) == expectedMount else { throw error }
                        let destination = recycle.appendingPathComponent(item.name)
                        guard recycle.standardizedFileURL.resolvingSymlinksInPath().path == recycle.standardizedFileURL.path,
                              (try? recycle.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map({ $0.isDirectory == true && $0.isSymbolicLink == false }) == true,
                              mountIdentity(recycle.path) == expectedMount, mountIdentity(item.url.path) == expectedMount,
                              let latest = copyIdentity(item.url.path), latest.device == before.device, latest.inode == before.inode else { throw error }
                        let result = item.url.path.withCString { a in destination.path.withCString { b in Darwin.renamex_np(a, b, UInt32(RENAME_EXCL)) } }
                        guard result == 0 else { let code = errno; throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path]) }
                        notes.append("NAS recycle: " + item.url.path + " → " + destination.path)
                    }
                    count += 1
                } catch {
                    let detail = describe(error)
                    notes.append("FAILED: " + item.url.path + " · " + detail)
                    if expectedMount.hasPrefix("smbfs:"), ExplorerNASDropPolicy.trashUnsupported(error as NSError),
                       let root = volume?.volume, !ExplorerNASDropPolicy.insideRecycle(item.url.path, root: root.path),
                       let before = original, let now = copyIdentity(item.url.path), now.device == before.device, now.inode == before.inode,
                       mountIdentity(loaded) == expectedMount, mountIdentity(item.url.path) == expectedMount,
                       item.url.standardizedFileURL.resolvingSymlinksInPath().path == item.url.standardizedFileURL.path,
                       removableEntry(item.url.path) {
                        serverRemoval.append((item.url, before))
                    } else { errors.append(item.name + ": " + detail) }
                }
            }
            var removedOnServer = 0
            if !serverRemoval.isEmpty {
                // The user explicitly chose direct NAS deletion for Command-Backspace.
                // The ordinary button/menu confirmation, if used, already warned of permanence.
                for entry in serverRemoval {
                    guard let parentIdentity, sameCopyIdentity(parentIdentity, copyIdentity(loaded)),
                          mountIdentity(loaded) == expectedMount, mountIdentity(entry.url.path) == expectedMount,
                          sameCopyIdentity(entry.identity, copyIdentity(entry.url.path)),
                          entry.url.deletingLastPathComponent().path == loaded,
                          entry.url.standardizedFileURL.resolvingSymlinksInPath().path == entry.url.standardizedFileURL.path,
                          removableEntry(entry.url.path) else { errors.append(entry.url.lastPathComponent + ": Eintrag oder Laufwerk geändert"); notes.append("Server delete refused: " + entry.url.path); continue }
                    do {
                        try ExplorerNASRemoval.remove(parent: loaded, name: entry.url.lastPathComponent,
                            expectedParent: ExplorerRemovalIdentity(device: parentIdentity.device, inode: parentIdentity.inode),
                            expectedEntry: ExplorerRemovalIdentity(device: entry.identity.device, inode: entry.identity.inode))
                        removedOnServer += 1
                        notes.append((directNAS ? "Keyboard server deletion" : "Confirmed server deletion") + " (recovery not guaranteed): " + entry.url.path)
                    } catch {
                        let detail = describe(error)
                        errors.append(entry.url.lastPathComponent + ": " + detail)
                        notes.append("Server delete failed or partial: " + entry.url.path + " · " + detail)
                    }
                }
            }
            let result = "\(count) verschoben · \(removedOnServer) auf NAS gelöscht · \(errors.count) Fehler" + (errors.first.map { " · " + $0 } ?? "")
            let hasErrors = !errors.isEmpty
            let savedLog: URL? = (try? fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)).flatMap { _ in
                (try? notes.joined(separator: "\n").write(to: logURL, atomically: true, encoding: .utf8)).map { _ in logURL }
            }
            DispatchQueue.main.async { defer { withExtendedLifetime(lease) {} }; guard let self else { return }; self.busy = false; self.failed = hasErrors; self.status = hasErrors ? "Papierkorb: nicht alle Einträge verschoben" : (removedOnServer > 0 ? EN("NAS-Löschung abgeschlossen", "NAS deletion completed") : "In Papierkorb verschoben"); self.info = result; self.copyLog = savedLog; self.refreshBoth()
                if hasErrors && expectedMount.hasPrefix("smbfs:") {
                    let alert = NSAlert(); alert.alertStyle = .warning
                    alert.messageText = EN("NAS-Papierkorb nicht für alle Einträge verfügbar", "NAS Trash unavailable for some items")
                    alert.informativeText = result + EN("\nBei einem Abbruch können Ordner teilweise gelöscht worden sein. Weitere Details im Protokoll.", "\nIf removal fails, folders may have been partly deleted. See the log for details.")
                    alert.addButton(withTitle: "OK"); alert.runModal()
                }
            }
        }
    }
    func rename(_ entry: ExplorerEntry, left: Bool, name: String, expectedIdentity: String) -> Bool {
        guard let lease = acquireMutation() else { return false }; defer { withExtendedLifetime(lease) {} }
        guard canStartMutation() else { return false }
        let parent = entry.url.deletingLastPathComponent()
        let path = parent.path
        guard !busy, (left ? leftLoaded : rightLoaded) == path, (left ? leftPath : rightPath) == path else { return false }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.utf8.contains(0) else {
            failed = true; status = "Ungültiger Name"; info = "Bitte einen gültigen Datei- oder Ordnernamen eingeben."; return false
        }
        if name == entry.name { return true }
        let dest = parent.appendingPathComponent(name)
        do {
            guard mountIdentity(path) == expectedIdentity, let volume = try? parent.resourceValues(forKeys: [.volumeURLKey]), !(path.hasPrefix("/Volumes/") && volume.volume?.path == "/") else { throw CopyFailure(detail: "Laufwerk geändert oder getrennt") }
            // Atomic exclusive rename: never replace an existing destination.
            let result = entry.url.path.withCString { source in dest.path.withCString { target in Darwin.renamex_np(source, target, UInt32(RENAME_EXCL)) } }
            guard result == 0 else { let code = errno; throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: dest.path]) }
            if let id = objectID(dest) { undoMoves = [UndoMove(original: entry.url, current: dest, mount: expectedIdentity, object: id)] } else { undoMoves = [] }
            failed = false; status = "Umbenannt"; info = dest.path
            refresh(sideLeft: left, selectPath: dest.path)
            if (left ? rightPath : leftPath) == path { refresh(sideLeft: !left) }
            return true
        } catch { failed = true; status = "Umbenennen fehlgeschlagen"; info = entry.url.path + ": " + error.localizedDescription; return false }
    }
    func canBack(left: Bool) -> Bool { (left ? leftIndex : rightIndex) > 0 }
    func canForward(left: Bool) -> Bool {
        left ? leftIndex + 1 < leftHistory.count : rightIndex + 1 < rightHistory.count
    }
    private func remember(_ path: String, left: Bool) {
        var history = left ? leftHistory : rightHistory
        var index = left ? leftIndex : rightIndex
        if index >= 0 && history[index] == path { return }
        history = Array(history.prefix(index + 1)); history.append(path)
        if history.count > 200 { history.removeFirst(history.count - 200) }
        index = history.count - 1
        if left { leftHistory = history; leftIndex = index } else { rightHistory = history; rightIndex = index }
    }
    func navigateHistory(left: Bool, forward: Bool) {
        guard !busy, forward ? canForward(left: left) : canBack(left: left) else { return }
        let history = left ? leftHistory : rightHistory
        let index = (left ? leftIndex : rightIndex) + (forward ? 1 : -1)
        let previous = left ? leftPath : rightPath
        let destination = history[index]
        if left { leftPath = destination } else { rightPath = destination }
        let child = URL(fileURLWithPath: previous).deletingLastPathComponent().path == destination ? previous : nil
        refresh(sideLeft: left, recordHistory: false, historyIndex: index, selectPath: child)
    }
    struct DriveItem: Identifiable, Equatable { let path: String; let name: String; let local: Bool; let readable: Bool; var id: String { path } }
    @Published var drives: [DriveItem] = []
    private var readingDrives = false
    func refreshDrives() {
        guard !readingDrives else { return }; readingDrives = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsLocalKey]
            let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
            let items = urls.compactMap { u -> DriveItem? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)), let local = v.volumeIsLocal, mountIdentity(u.path) != nil else { return nil }
                return DriveItem(path: u.path, name: v.volumeName ?? u.lastPathComponent, local: local, readable: local || u.path.withCString { Darwin.access($0, R_OK | X_OK) } == 0)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async { guard let self else { return }; self.readingDrives = false; if self.drives != items { self.drives = items } }
        }
    }
    func reconnectPendingNAS() {
        guard let job = pendingCopy, !busy else { return }
        // Explicit user action only; do not resume or redirect the old job to a new mount path.
        guard let address = NASAddress.fromMountIdentity(job.nasIdentity), let url = smbURL(address) else { connectNAS(); return }
        if NSWorkspace.shared.open(url) { status = "NAS-Verbindung angefordert"; info = "Ursprüngliche Freigabe und Einhängepfad verbinden, dann Aufräumen oder Fortsetzen wählen." }
        else { failed = true; status = "NAS-Verbindung nicht möglich"; info = "Bitte Freigabe im Finder verbinden." }
    }
    func connectNAS() {
        let alert = NSAlert()
        alert.messageText = L("Mit NAS verbinden")
        alert.informativeText = L("SMB-Adresse eingeben. macOS öffnet die Freigabe im Finder. Danach das eingebundene Laufwerk über Laufwerke auswählen.")
        let field = NSTextField(string: "smb://")
        field.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: L("Verbinden")); alert.addButton(withTitle: L("Abbrechen"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let url = URL(string: field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.lowercased() == "smb", let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            failed = true; status = "Ungültige SMB-Adresse"; info = "Beispiel: smb://nas.example/Public"; return
        }
        if !NSWorkspace.shared.open(url) { failed = true; status = "NAS-Verbindung konnte nicht geöffnet werden"; info = "Bitte die Freigabe im Finder verbinden." }
    }
    func choose(left: Bool) {
        let panelLease = SuiteOperationLease.acquire(); defer { withExtendedLifetime(panelLease) {} }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false; panel.canCreateDirectories = panelLease != nil
        if panel.runModal() == .OK, let url = panel.url {
            if left { leftPath = url.path } else { rightPath = url.path }
            refresh(sideLeft: left)
        }
    }
    func createFolder(left: Bool, name: String, expectedPath: String) {
        guard let lease = acquireMutation() else { return  }; defer { withExtendedLifetime(lease) {} }
        guard canStartMutation() else { return }
        let path = left ? leftPath : rightPath
        guard !busy, path == expectedPath, (left ? leftLoaded : rightLoaded) == path else { return }
        let root = URL(fileURLWithPath: path)
        guard let identity = mountIdentity(path), let volume = try? root.resourceValues(forKeys: [.volumeURLKey, .isDirectoryKey]), volume.isDirectory == true, !(path.hasPrefix("/Volumes/") && volume.volume?.path == "/") else {
            failed = true; status = "Ordner nicht verfügbar"; info = path; return
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.contains("\u{0}") else {
            failed = true; status = "Ungültiger Ordnername"; info = "Bitte einen einzelnen gültigen Ordnernamen eingeben."; return
        }
        do {
            guard mountIdentity(path) == identity else { throw CopyFailure(detail: "Ziellaufwerk wurde geändert oder getrennt.") }
            let dest = root.appendingPathComponent(name, isDirectory: true)
            guard dest.path.withCString({ Darwin.mkdir($0, 0o777) }) == 0 else {
                let code = errno
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: dest.path])
            }
            refresh(sideLeft: left, selectPath: dest.path)
            failed = false; status = "Ordner erstellt"; info = dest.path
        } catch { failed = true; status = "Ordner konnte nicht erstellt werden"; info = error.localizedDescription }
    }
    func refreshBoth() { guard workspaceVisible else { return }; refresh(sideLeft: true); refresh(sideLeft: false) }
    func refresh(sideLeft: Bool, recordHistory: Bool = true, automatic: Bool = false, historyIndex: Int? = nil, selectPath: String? = nil) {
        let path = sideLeft ? leftPath : rightPath
        if (sideLeft ? leftWatchPath : rightWatchPath) != path { stopWatch(left: sideLeft) }
        if automatic && (sideLeft ? leftReading : rightReading) { return }
        if !automatic {
            if (sideLeft ? leftLoaded : rightLoaded) == path { invalidateSizes(relatedTo: path) }
            stopMeasurement(left: sideLeft)
            if sideLeft { leftMeasured = [:]; leftMeasureStatus = ""; leftMeasure = nil }
            else { rightMeasured = [:]; rightMeasureStatus = ""; rightMeasure = nil }
        }
        if sideLeft { leftReading = true } else { rightReading = true }
        let generation = UUID(), hidden = showHidden, ticket = ExplorerReadTicket()
        if sideLeft { leftReadTicket.cancel(); leftReadTicket = ticket; leftGeneration = generation; if !automatic { leftLoaded = nil; leftMount = nil; leftDirectoryID = nil; leftSelection.removeAll() } }
        else { rightReadTicket.cancel(); rightReadTicket = ticket; rightGeneration = generation; if !automatic { rightLoaded = nil; rightMount = nil; rightDirectoryID = nil; rightSelection.removeAll() } }
        let started = ProcessInfo.processInfo.systemUptime
        (sideLeft ? leftQueue : rightQueue).async { [weak self] in
            guard !ticket.isCancelled else { return }
            do {
                guard path.hasPrefix("/") else { throw CopyFailure(detail: "Bitte absoluten Ordnerpfad eingeben.") }
                let root = URL(fileURLWithPath: path)
                let mount = mountIdentity(path), directoryID = copyIdentity(path)
                let volumeInfo = try? root.resourceValues(forKeys: [.volumeIsLocalKey])
                let remote = volumeInfo?.volumeIsLocal == false || mount?.hasPrefix("smbfs:") == true
                let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .addedToDirectoryDateKey]
                let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: hidden ? [] : [.skipsHiddenFiles])
                let items = urls.compactMap { url -> ExplorerEntry? in autoreleasepool {
                    guard !ticket.isCancelled, let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
                    // Preserve the loaded parent spelling (e.g. /var vs /private/var).
                    // Metadata comes from the actual enumerated child; no extra per-row stat.
                    let child = root.appendingPathComponent(url.lastPathComponent, isDirectory: v.isDirectory == true)
                    return ExplorerEntry(url: child, isDirectory: v.isDirectory == true, size: v.isDirectory == true ? nil : v.fileSize.map(Int64.init), modified: v.contentModificationDate, added: v.addedToDirectoryDate, remote: remote)
                } }.sorted { $0.url.path < $1.url.path }
                guard !ticket.isCancelled else { return }
                let v = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey, .volumeIsLocalKey])
                let space: String
                let used: Double? = { guard let free = v?.volumeAvailableCapacity, let total = v?.volumeTotalCapacity, total > 0 else { return nil }; return max(0,min(1,Double(total-free)/Double(total))) }()
                if let free = v?.volumeAvailableCapacity, let total = v?.volumeTotalCapacity { space = ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file) + " frei · " + ByteCountFormatter.string(fromByteCount: Int64(max(0,total-free)), countStyle: .file) + " belegt" } else { space = "Speicherplatz unbekannt" }
                DispatchQueue.main.async { guard let self, (sideLeft ? self.leftGeneration : self.rightGeneration) == generation, (sideLeft ? self.leftPath : self.rightPath) == path else { return }
                    if sideLeft { self.leftReading = false; self.leftMount = mount; self.leftDirectoryID = directoryID; self.leftRemote = remote }
                    else { self.rightReading = false; self.rightMount = mount; self.rightDirectoryID = directoryID; self.rightRemote = remote }
                    if ProcessInfo.processInfo.environment["FILEDUO_PERF"] == "1" {
                        NSLog("FileDuo B10 directory pane=%@ automatic=%@ remote=%@ entries=%d elapsed=%.3fs", sideLeft ? "left" : "right", automatic ? "yes" : "no", remote ? "yes" : "no", items.count, ProcessInfo.processInfo.systemUptime - started)
                    }
                    let directoryChanged = (sideLeft ? self.leftEntries : self.rightEntries) != items
                    if automatic && directoryChanged {
                        self.invalidateSizes(relatedTo: path)
                        self.stopMeasurement(left: sideLeft)
                        if sideLeft { self.leftMeasure = nil; if !self.leftMeasured.isEmpty { self.leftMeasured = [:] } }
                        else { self.rightMeasure = nil; if !self.rightMeasured.isEmpty { self.rightMeasured = [:] } }
                    }
                    if sideLeft { if self.leftEntries != items { self.leftEntries = items }; if self.leftUsed != used { self.leftUsed = used }; if self.leftLoaded != path { self.leftLoaded = path }; if self.leftSpace != space { self.leftSpace = space }; let selection = self.leftSelection.intersection(items.map { $0.url.path }); if selection != self.leftSelection { self.leftSelection = selection } } else { if self.rightEntries != items { self.rightEntries = items }; if self.rightUsed != used { self.rightUsed = used }; if self.rightLoaded != path { self.rightLoaded = path }; if self.rightSpace != space { self.rightSpace = space }; let selection = self.rightSelection.intersection(items.map { $0.url.path }); if selection != self.rightSelection { self.rightSelection = selection } }
                    if let selectPath, items.contains(where: { $0.url.path == selectPath }) {
                        if sideLeft { self.leftSelection = [selectPath] } else { self.rightSelection = [selectPath] }
                    }
                    if automatic && directoryChanged { self.autoMeasure(left: sideLeft) }
                    self.watchDirectory(path, left: sideLeft, local: !remote && v?.volumeIsLocal == true)
                    if recordHistory { self.remember(path, left: sideLeft) }; if let historyIndex { if sideLeft { self.leftIndex = historyIndex } else { self.rightIndex = historyIndex } }
                    if !automatic {
                        self.syncActiveTab(left: sideLeft, path: path)
                        let key = sideLeft ? "explorerLeft" : "explorerRight"
                        if UserDefaults.standard.string(forKey: key) != path { UserDefaults.standard.set(path, forKey: key) }
                    }
                }
            } catch { let message = error.localizedDescription; DispatchQueue.main.async { guard let self, (sideLeft ? self.leftGeneration : self.rightGeneration) == generation else { return }; if sideLeft { self.leftReading = false } else { self.rightReading = false }; self.stopWatch(left: sideLeft); self.invalidateSizes(relatedTo: path); self.status = "Ordner nicht lesbar"; self.info = message; if path.hasPrefix("/Volumes/") { self.info = message + " · SMB-Freigabe im Finder verbinden und über Laufwerke auswählen (nicht nur den Servernamen)." }; if sideLeft { self.leftEntries = []; self.leftLoaded = nil; self.leftSelection.removeAll(); self.leftUsed = nil; self.leftSpace = "Speicherplatz unbekannt" } else { self.rightEntries = []; self.rightLoaded = nil; self.rightSelection.removeAll(); self.rightUsed = nil; self.rightSpace = "Speicherplatz unbekannt" } } }
        }
    }
    func goUp(left: Bool) {
        guard !busy, let loaded = left ? leftLoaded : rightLoaded, loaded != "/" else { return }
        var path = loaded
        let url = URL(fileURLWithPath: path).deletingLastPathComponent()
        path = url.path.isEmpty ? "/" : url.path
        let previous = left ? leftPath : rightPath
        if left { leftPath = path } else { rightPath = path }
        refresh(sideLeft: left, selectPath: previous == path ? nil : previous)
    }
    func open(_ entry: ExplorerEntry, left: Bool) {
        guard entry.isDirectory else {
            NSWorkspace.shared.open(entry.url)
            if entry.url.pathExtension.lowercased() == "zip" {
                let parent = entry.url.deletingLastPathComponent().path
                for delay in [1.0, 2.5, 5.0, 10.0, 20.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard let self, !self.busy else { return }
                        if self.leftLoaded == parent && self.leftPath == parent { self.refresh(sideLeft: true, recordHistory: false, automatic: true) }
                        if self.rightLoaded == parent && self.rightPath == parent { self.refresh(sideLeft: false, recordHistory: false, automatic: true) }
                    }
                }
            }
            return
        }
        if left { leftPath = entry.url.path } else { rightPath = entry.url.path }
        refresh(sideLeft: left)
    }
    func pastePath(left: Bool) {
        if let text = NSPasteboard.general.string(forType: .string) {
            let path = (text.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                if left { leftPath = path } else { rightPath = path }
                refresh(sideLeft: left)
                status = "Pfad eingefügt"
                info = path
            } else {
                status = "Ungültiger Pfad"
                info = "Bitte einen vorhandenen Ordnerpfad aus der Zwischenablage einfügen."
            }
        }
    }
    @Published var pendingCopy: Job?
    @Published private(set) var cleanupPending = false
    @Published var copyLog: URL?
    var copyRunning: Bool { copyControl != nil }
    private var copyControl: Control?
    @Published private(set) var stoppingCopy = false
    private var copyTimer: Timer?
    private var copyFolder: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FolderCopyLight") }
    private var copyCheckpoint: URL { copyFolder.appendingPathComponent("explorer-recovery.json") }
    private var cleanupIntentURL: URL { copyFolder.appendingPathComponent("explorer-cleanup-intent.json") }
    private struct CleanupIntent: Codable { let jobID: UUID; let discard: Bool }
    func cancelCopy() {
        guard let control = copyControl, !stoppingCopy else { return }
        stoppingCopy = true
        control.cancel(); status = "Halte Auftrag an …"
    }
    func discardCopy() {
        guard let lease = acquireMutation() else { return  }; defer { withExtendedLifetime(lease) {} }
        guard !busy, !cleanupPending else { return }
        do { try fm.removeItem(at: copyCheckpoint); pendingCopy = nil; status = "Auftrag verworfen; Teilkopien bleiben erhalten" }
        catch { info = error.localizedDescription }
    }
    func cleanInterruptedCopy() {
        guard let lease = acquireMutation() else { return }
        guard canStartMutation() else { return }
        guard !busy, let job = pendingCopy, let identity = job.nasIdentity else { return }
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = L("Kopierauftrag aufräumen?")
        alert.informativeText = job.cleanupVersion == 1 ? L("Alle eindeutig zugeordneten, unveränderten Auftragsdateien, Teilkopien und neu erstellten leeren Ordner werden entfernt. Vorhandene Dateien und Quellen bleiben erhalten. Bitte währenddessen keine anderen Programme im Ziel arbeiten lassen.") : L("Dieser ältere oder besondere Auftrag besitzt keinen vollständigen Eigentumsnachweis. Ein vollständiges automatisches Aufräumen ist nicht möglich. Nur sicher zuordenbare Teilkopien und leere Ordner werden entfernt; der Auftrag bleibt zur manuellen Prüfung erhalten.")
        alert.addButton(withTitle: L("Aufräumen und Auftrag behalten"))
        alert.addButton(withTitle: L("Aufräumen und Auftrag verwerfen"))
        alert.addButton(withTitle: L("Abbrechen"))
        for b in alert.buttons { b.keyEquivalent = "" }; alert.buttons.last?.keyEquivalent = "\r"
        let answer = alert.runModal()
        guard answer == .alertFirstButtonReturn || answer == .alertSecondButtonReturn else { return }
        let discardAfterCleanup = answer == .alertSecondButtonReturn
        let rollback = true
        do { try fm.createDirectory(at: copyFolder, withIntermediateDirectories: true); try JSONEncoder().encode(CleanupIntent(jobID: job.id, discard: discardAfterCleanup)).write(to: cleanupIntentURL, options: .atomic) }
        catch { failed = true; status = "Aufräumen nicht gestartet"; info = error.localizedDescription; return }
        cleanupPending = true
        busy = true; failed = false; status = "Räume Auftrag auf …"
        let logURL = copyFolder.appendingPathComponent(job.id.uuidString + ".explorer.log")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fm = FileManager.default, root = URL(fileURLWithPath: job.target).standardizedFileURL
            var removed = 0, removedVisible = 0, removedDirs = 0, issues = 0, retained = 0
            let prefix = ".foldercopy-light-" + job.id.uuidString + "-"
            let keys: Set<URLResourceKey> = [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey]
            let logHandle = try? FileHandle(forWritingTo: logURL); _ = try? logHandle?.seekToEnd()
            defer { try? logHandle?.close() }
            func note(_ text: String) { try? logHandle?.write(contentsOf: Data(("Aufräumen: " + text + "\n").utf8)) }
            func problem(_ text: String) { issues += 1; note(text) }
            func safe(_ u: URL) -> Bool {
                let path = u.standardizedFileURL.path
                return (path == root.path || path.hasPrefix(root.path == "/" ? "/" : root.path + "/")) && u.resolvingSymlinksInPath().path == path && mountIdentity(path) == identity && mountIdentity(root.path) == identity
            }
            func regular(_ u: URL) -> URLResourceValues? {
                guard safe(u), let v = try? URL(fileURLWithPath: u.path).resourceValues(forKeys: keys), v.isRegularFile == true, v.isSymbolicLink != true else { return nil }; return v
            }
            func digest(_ u: URL) throws -> String {
                let h = try FileHandle(forReadingFrom: u); defer { try? h.close() }; var sha = SHA256()
                while true { let chunk = try h.read(upToCount: 1024*1024) ?? Data(); if chunk.isEmpty { break }; sha.update(data: chunk) }
                return copyDigestString(sha.finalize())
            }
            func matchesPrefix(_ u: URL, _ temp: URL, size: Int) throws -> Bool {
                let a = try FileHandle(forReadingFrom: u); defer { try? a.close() }
                let b = try FileHandle(forReadingFrom: temp); defer { try? b.close() }
                var remaining = size
                while remaining > 0 { let n = min(1024*1024, remaining); let x = try a.read(upToCount: n) ?? Data(); let y = try b.read(upToCount: n) ?? Data(); guard x.count == n, x == y else { return false }; remaining -= n }
                return (try a.read(upToCount: 1) ?? Data()).isEmpty
            }
            func unlinkFile(_ u: URL) throws {
                guard regular(u) != nil else { throw CopyFailure(detail: "Unsicherer Dateipfad: " + u.path) }
                guard u.path.withCString({ Darwin.unlink($0) }) == 0 else { let code = errno; throw CopyFailure(detail: "unlink errno \(code): \(u.path)") }
            }
            func removePartial(_ u: URL) {
                let n = u.lastPathComponent
                guard n.hasPrefix(prefix), n.hasSuffix(".tmp") else { return }
                let key = n.dropFirst(prefix.count).dropLast(4)
                guard key.count == 64, key.allSatisfy({ "0123456789abcdef".contains($0) }) else { problem("Sonder-Teilkopie bleibt erhalten: " + u.path); return }
                do {
                    let marker = copyJournalFolder().appendingPathComponent(String(key) + ".direct-pending")
                    if fm.fileExists(atPath: marker.path) {
                        guard (try? String(contentsOf: marker, encoding: .utf8)) == job.id.uuidString,
                              let data = try? Data(contentsOf: directOwnerURL(marker)), let owner = try? JSONDecoder().decode(DirectCopyOwner.self, from: data), owner.jobID == job.id, owner.temporary.path == u.path, sameCopyIdentity(owner.temporary, copyIdentity(u.path)) else { problem("Ältere oder nicht eindeutig zuordenbare NAS-Direktkopie bleibt erhalten: " + u.path); return }
                        let dst = URL(fileURLWithPath: owner.file.path)
                        guard dst.deletingLastPathComponent().path == u.deletingLastPathComponent().path, directCopyMarker(dst).path == marker.path, safe(dst.deletingLastPathComponent()) else { problem("Unsicherer Zielpfad: " + dst.path); return }
                        var st = stat()
                        if dst.path.withCString({ Darwin.lstat($0, &st) }) != 0, errno == ENOENT {
                            try fm.removeItem(at: marker); try? fm.removeItem(at: directOwnerURL(marker)); try unlinkFile(u); removed += 1; note("Teilkopie entfernt; sichtbares Ziel bereits nicht vorhanden: " + u.path); return
                        }
                        guard let tv = regular(u), let dv = regular(dst), let count = dv.fileSize, let total = tv.fileSize, count <= total, sameCopyIdentity(owner.file, copyIdentity(dst.path)), try matchesPrefix(dst,u,size:count), let fresh = regular(dst), fresh.fileSize == count, fresh.contentModificationDate == dv.contentModificationDate, sameCopyIdentity(owner.file, copyIdentity(dst.path)), sameCopyIdentity(owner.temporary, copyIdentity(u.path)) else { problem("Sichtbare NAS-Direktkopie nicht eindeutig unverändert: " + dst.path); return }
                        if count == total && !rollback {
                            // A complete visible file may be kept; retain its marker until resume verifies the source.
                            retained += 1; problem("Sichtbare Direktkopie entspricht temporärer Datei; bleibt bis zur Quellenprüfung erhalten: " + dst.path); return
                        }
                        try unlinkFile(dst); removedVisible += 1; note("Sichtbare auftragseigene Direktkopie entfernt: " + dst.path)
                        try fm.removeItem(at: marker); try? fm.removeItem(at: directOwnerURL(marker))
                    }
                    try unlinkFile(u); removed += 1; note("Teilkopie entfernt: " + u.path)
                } catch { problem(error.localizedDescription) }
            }
            if !safe(root) || (job.target.hasPrefix("/Volumes/") && identity == mountIdentity("/")) { problem("Ziellaufwerk nicht verfügbar oder geändert") }
            else {
                do { for u in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) { removePartial(u) } } catch { problem(error.localizedDescription) }
                for path in job.sources {
                    let name = job.destinationNames?[path] ?? URL(fileURLWithPath: path).lastPathComponent
                    guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { problem("Ungültiger Zielname"); continue }
                    let dir = root.appendingPathComponent(name)
                    guard let v = try? dir.resourceValues(forKeys: keys), v.isDirectory == true, v.isSymbolicLink != true else { continue }
                    guard safe(dir), let en = fm.enumerator(at: dir, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _,e in problem(e.localizedDescription); return true }) else { problem("Nicht lesbar: " + dir.path); continue }
                    for case let u as URL in en {
                        if mountIdentity(root.path) != identity { problem("Ziellaufwerk getrennt"); break }
                        if let v = try? u.resourceValues(forKeys: keys) {
                            if v.isSymbolicLink == true { en.skipDescendants(); continue }
                            if v.isDirectory == true && mountIdentity(u.path) != identity { en.skipDescendants(); problem("Anderes Laufwerk: " + u.path); continue }
                        }
                        if u.lastPathComponent.hasPrefix(".foldercopy-light-") && u.lastPathComponent.hasSuffix(".tmp") { en.skipDescendants() }
                        removePartial(u)
                    }
                }
            }
            if job.cleanupVersion != 1 { problem("Älterer oder besonderer Auftrag: vollständiger Eigentumsnachweis fehlt; Auftrag bleibt erhalten.") }
            for journal in [copyFileJournal(job), copyDirectoryJournal(job)] where fm.fileExists(atPath: journal.path) {
                do { _ = try Data(contentsOf: journal) } catch { problem("Journal nicht lesbar: " + journal.path + ": " + error.localizedDescription) }
            }
            if rollback, safe(root), let data = try? Data(contentsOf: copyFileJournal(job)) {
                for line in data.split(separator: 10).reversed() {
                    guard let entry = try? JSONDecoder().decode(CompletedCopyFile.self, from: Data(line)) else { problem("Ungültiger Journaleintrag"); continue }
                    let u = URL(fileURLWithPath: entry.file.path)
                    var st = stat()
                    if safe(u.deletingLastPathComponent()), u.path.withCString({ Darwin.lstat($0, &st) }) != 0, errno == ENOENT { continue }
                    do {
                        guard let v = regular(u), Int64(v.fileSize ?? -1) == entry.size, v.contentModificationDate == entry.modified, sameCopyIdentity(entry.file, copyIdentity(u.path)), try digest(u) == entry.digest, let fresh = regular(u), fresh.fileSize == v.fileSize, fresh.contentModificationDate == v.contentModificationDate, sameCopyIdentity(entry.file, copyIdentity(u.path)) else { problem("Datei verändert oder nicht eindeutig zuordenbar: " + u.path); continue }
                        try unlinkFile(u); removedVisible += 1; note("Verifizierte neue Datei rückgängig gemacht: " + u.path)
                    } catch { problem(error.localizedDescription) }
                }
            }
            // Recover markers left behind when the temporary file was already removed.
            // Never infer ownership of an existing visible destination from a marker alone.
            if safe(root), fm.fileExists(atPath: copyJournalFolder().path) {
                do {
                    for ownerURL in try fm.contentsOfDirectory(at: copyJournalFolder(), includingPropertiesForKeys: nil) where ownerURL.lastPathComponent.hasSuffix(".direct-pending.owner") {
                        guard let data = try? Data(contentsOf: ownerURL), let owner = try? JSONDecoder().decode(DirectCopyOwner.self, from: data), owner.jobID == job.id else { continue }
                        let dst = URL(fileURLWithPath: owner.file.path), temp = URL(fileURLWithPath: owner.temporary.path)
                        let marker = directCopyMarker(dst)
                        guard directOwnerURL(marker).path == ownerURL.path, dst.deletingLastPathComponent().path == temp.deletingLastPathComponent().path, safe(dst.deletingLastPathComponent()), temp.lastPathComponent.hasPrefix(prefix), temp.lastPathComponent.hasSuffix(".tmp") else { problem("Offener NAS-Nachweis nicht sicher zuordenbar: " + owner.file.path); continue }
                        var ts = stat(); let tr = temp.path.withCString { Darwin.lstat($0, &ts) }; let te = errno
                        if tr == 0 { continue } // Normal cleanup above owns this case.
                        var ds = stat(); let dr = dst.path.withCString { Darwin.lstat($0, &ds) }; let de = errno
                        guard te == ENOENT, dr != 0, de == ENOENT, safe(dst.deletingLastPathComponent()) else { problem("NAS-Nachweis ohne Teilkopie: sichtbares Ziel oder Status unklar: " + dst.path); continue }
                        if fm.fileExists(atPath: marker.path) {
                            guard (try? String(contentsOf: marker, encoding: .utf8)) == job.id.uuidString else { problem("NAS-Markierung gehört anderem Auftrag: " + dst.path); continue }
                            try fm.removeItem(at: marker)
                        }
                        try fm.removeItem(at: ownerURL)
                        note("Verwaister lokaler NAS-Nachweis entfernt: " + dst.path)
                    }
                } catch { problem("NAS-Nachweise nicht vollständig prüfbar: " + error.localizedDescription) }
            }
            if safe(root), let data = try? Data(contentsOf: copyDirectoryJournal(job)) {
                for line in data.split(separator: 10).reversed() {
                    guard let entry = try? JSONDecoder().decode(CreatedCopyDirectory.self, from: Data(line)) else { problem("Ungültiger Ordnerjournaleintrag"); continue }
                    let u = URL(fileURLWithPath: entry.path)
                    var st = stat()
                    if safe(u.deletingLastPathComponent()), u.path.withCString({ Darwin.lstat($0, &st) }) != 0, errno == ENOENT { continue }
                    guard u.path != root.path, safe(u), sameCopyIdentity(entry, copyIdentity(u.path)), let v = try? u.resourceValues(forKeys: keys), v.isDirectory == true, v.isSymbolicLink != true else { problem("Ordneridentität nicht eindeutig: " + u.path); continue }
                    if u.path.withCString({ Darwin.rmdir($0) }) == 0 { removedDirs += 1; note("Leerer neuer Ordner entfernt: " + u.path) }
                    else { let code = errno; if code == ENOTEMPTY || code == EEXIST { retained += 1; note("Nicht leerer Ordner bleibt erhalten: " + u.path); if rollback { issues += 1 } } else if code != ENOENT { problem("rmdir errno \(code): \(u.path)") } }
                }
            }
            // Retire old ownership records before a new attempt can recreate the same paths.
            if issues == 0 {
                for journal in [copyFileJournal(job), copyDirectoryJournal(job)] where fm.fileExists(atPath: journal.path) {
                    do { try fm.removeItem(at: journal) } catch { problem("Journal konnte nicht zurückgesetzt werden: " + error.localizedDescription) }
                }
            }
            let message = "\(removed) temporäre Dateien · \(removedVisible) sichtbare Auftragsdateien · \(removedDirs) leere neue Ordner entfernt · \(retained) bewusst erhalten · \(issues) Probleme. Details im Protokoll."
            note(message)
            DispatchQueue.main.async { defer { withExtendedLifetime(lease) {} }; guard let self else { return }; self.busy = false; self.failed = issues != 0
                self.status = issues == 0 ? "Aufräumen abgeschlossen" : "Aufräumen nicht vollständig"
                self.info = message
                if issues == 0 {
                    self.progress = 0; self.copiedCount = 0; self.skippedCount = 0; self.remainingCount = 0; self.currentItem = ""; self.copyBytes = 0; self.copyVerifiedBytes = 0; self.copyTotal = 0; self.copyRate = 0; self.copyDuration = 0
                    do {
                        // The intent remains if any target cleanup or journal retirement failed.
                        if self.fm.fileExists(atPath: self.cleanupIntentURL.path) { try self.fm.removeItem(at: self.cleanupIntentURL) }
                        self.cleanupPending = false
                        if discardAfterCleanup {
                            try self.fm.removeItem(at: self.copyCheckpoint); self.pendingCopy = nil; self.status = "Aufgeräumt · Auftrag verworfen"
                        } else { self.status = "Aufgeräumt · Auftrag gespeichert"; self.info += " · Fortsetzen startet den Auftrag erneut." }
                    } catch { self.failed = true; self.status = "Aufgeräumt · Auftragsstatus nicht bereinigt"; self.info += " · " + error.localizedDescription }
                } else { self.info += " · Auftrag bleibt gespeichert." }
                self.copyLog = logURL; self.refreshBoth()
            }
        }
    }
    // Legacy rename/clipboard moves use exclusive rename. Folder drops have a separate
    // background worker with a verified regular-file SMB fallback.
    private struct UndoMove {
        let original: URL; let current: URL; let mount: String; let object: NSObject?
        let statID: CreatedCopyDirectory?
        let originalParentID: CreatedCopyDirectory?
        init(original: URL, current: URL, mount: String, object: NSObject? = nil, statID: CreatedCopyDirectory? = nil, originalParentID: CreatedCopyDirectory? = nil) {
            self.original = original; self.current = current; self.mount = mount; self.object = object; self.statID = statID; self.originalParentID = originalParentID
        }
    }
    private var undoMoves: [UndoMove] = []
    private func objectID(_ url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }
    private func exclusiveMove(_ source: URL, _ destination: URL, identity: String) throws {
        let parent = destination.deletingLastPathComponent()
        guard mountIdentity(source.path) == identity, mountIdentity(parent.path) == identity,
              source.standardizedFileURL.resolvingSymlinksInPath().path == source.standardizedFileURL.path,
              parent.standardizedFileURL.resolvingSymlinksInPath().path == parent.standardizedFileURL.path,
              !parent.path.hasPrefix(source.path + "/"), source.path != destination.path else { throw CopyFailure(detail: "Unsicherer Pfad oder anderes Laufwerk") }
        guard source.path.withCString({ a in destination.path.withCString { b in Darwin.renamex_np(a, b, UInt32(RENAME_EXCL)) } }) == 0 else { let code = errno; throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path]) }
    }
    func moveDropped(paths: [String], destination: URL, left: Bool, expectedMount: String, sourceIDs: [String: CreatedCopyDirectory], targetID: CreatedCopyDirectory) {
        let pane = left ? leftPath : rightPath
        guard !busy, pendingCopy == nil, (left ? leftLoaded : rightLoaded) == pane,
              ExplorerNASDropPolicy.paneContainsDropTarget(pane: pane, target: destination.path),
              ExplorerNASDropPolicy.safePaneDrop(paths, target: destination.path), let lease = acquireMutation() else { return }
        let unique = paths.sorted().map { URL(fileURLWithPath: $0).standardizedFileURL }
        stopMeasurement(left: true); stopMeasurement(left: false)
        busy = true; failed = false; status = EN("Verschiebe …", "Moving …"); info = EN("Quelle und Ziel werden geprüft.", "Checking source and destination.")
        undoMoves = []
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var completed: [UndoMove] = []; var problem: String?
            do {
                // Preflight every entry before the first move; the exclusive filesystem
                // primitive remains authoritative even if another program races us.
                for source in unique {
                    guard let id = sourceIDs[source.path] else { throw CopyFailure(detail: "Quellidentität fehlt: " + source.path) }
                    try ExplorerMoveWorker.validate(source, destination.appendingPathComponent(source.lastPathComponent), mount: expectedMount, sourceID: id, targetID: targetID)
                }
                for source in unique {
                    guard let id = sourceIDs[source.path], let origin = copyIdentity(source.deletingLastPathComponent().path) else { throw CopyFailure(detail: "Quellidentität fehlt") }
                    let dest = destination.appendingPathComponent(source.lastPathComponent)
                    let receipt = try ExplorerMoveWorker.move(source, dest, mount: expectedMount, sourceID: id, targetID: targetID)
                    completed.append(UndoMove(original: source, current: dest, mount: expectedMount, statID: receipt, originalParentID: origin))
                }
            } catch { problem = error.localizedDescription }
            let moves = completed, error = problem
            DispatchQueue.main.async {
                defer { withExtendedLifetime(lease) {} }
                guard let self else { return }
                self.undoMoves = moves; self.busy = false; self.failed = error != nil
                self.status = error == nil ? "Verschoben" : "Verschieben unterbrochen"
                self.info = "\(moves.count) Einträge verschoben" + (error.map { " · " + $0 } ?? " · ⌘Z möglich")
                self.refreshBoth()
            }
        }
    }
    func moveClipboard(left: Bool) {
        guard let lease = acquireMutation() else { return  }; defer { withExtendedLifetime(lease) {} }
        guard canStartMutation() else { return }
        guard !busy, pendingCopy == nil, let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return }
        let target = left ? leftPath : rightPath
        guard (left ? leftLoaded : rightLoaded) == target, let identity = mountIdentity(target), !target.hasPrefix("/Volumes/") || identity != mountIdentity("/") else { return }
        let unique = Array(Set(urls.map { $0.standardizedFileURL }))
        guard unique.allSatisfy({ u in mountIdentity(u.path) == identity && objectID(u) != nil && !unique.contains(where: { $0 != u && u.path.hasPrefix($0.path + "/") }) }) else { status = "Verschieben nur auf demselben Laufwerk möglich"; return }
        let identities = Dictionary(uniqueKeysWithValues: unique.compactMap { u in objectID(u).map { (u, $0) } })
        guard identities.count == unique.count else { return }
        let alert = NSAlert(); alert.messageText = EN("\(unique.count) Einträge verschieben?", "Move \(unique.count) items?"); alert.informativeText = EN("Ziel: ", "Destination: ") + target + "\n" + unique.prefix(6).map { $0.path }.joined(separator: "\n")
        alert.addButton(withTitle: L("Verschieben")); alert.addButton(withTitle: L("Abbrechen")); alert.buttons[0].keyEquivalent = ""; alert.buttons[1].keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        undoMoves = []
        for source in unique {
            let dest = URL(fileURLWithPath: target).appendingPathComponent(source.lastPathComponent)
            do { guard let id = identities[source], objectID(source)?.isEqual(id) == true else { throw CopyFailure(detail: "Datei wurde ersetzt oder ist nicht verfügbar") }; try exclusiveMove(source, dest, identity: identity); undoMoves.append(UndoMove(original: source, current: dest, mount: identity, object: id)) }
            catch { failed = true; status = "Verschieben unterbrochen"; info = source.path + ": " + error.localizedDescription; refreshBoth(); return }
        }
        failed = false; status = "Verschoben"; info = "\(undoMoves.count) Einträge · ⌘Z möglich"; refreshBoth()
    }
    func undoLastMove() {
        guard !busy, pendingCopy == nil, !undoMoves.isEmpty, let lease = acquireMutation() else { return }
        if undoMoves.allSatisfy({ $0.statID != nil }) {
            let actions = undoMoves
            busy = true; failed = false; status = EN("Mache Verschieben rückgängig …", "Undoing move …")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var remaining = actions; var problem: String?
                while let action = remaining.last {
                    do {
                        guard let id = action.statID, let parent = action.originalParentID,
                              sameCopyIdentity(parent, copyIdentity(action.original.deletingLastPathComponent().path)) else { throw CopyFailure(detail: "Ursprünglicher Ordner nicht verfügbar") }
                        _ = try ExplorerMoveWorker.move(action.current, action.original, mount: action.mount, sourceID: id, targetID: parent)
                        remaining.removeLast()
                    } catch { problem = error.localizedDescription; break }
                }
                let left = remaining, error = problem
                DispatchQueue.main.async {
                    defer { withExtendedLifetime(lease) {} }; guard let self else { return }
                    self.undoMoves = left; self.busy = false; self.failed = error != nil
                    self.status = error == nil ? "Aktion rückgängig" : "Rückgängig nicht vollständig möglich"
                    self.info = error ?? EN("Verschieben rückgängig gemacht.", "Move undone."); self.refreshBoth()
                }
            }
            return
        }
        defer { withExtendedLifetime(lease) {} }
        while let action = undoMoves.last {
            do { guard let object = action.object, objectID(action.current)?.isEqual(object) == true else { throw CopyFailure(detail: "Datei wurde ersetzt oder ist nicht verfügbar") }; try exclusiveMove(action.current, action.original, identity: action.mount); undoMoves.removeLast() }
            catch { failed = true; status = "Rückgängig nicht vollständig möglich"; info = error.localizedDescription; refreshBoth(); return }
        }
        failed = false; status = "Aktion rückgängig"; refreshBoth()
    }
    func batchRename(left: Bool) {
        guard let lease = acquireMutation() else { return  }; defer { withExtendedLifetime(lease) {} }
        guard canStartMutation() else { return }
        let path = left ? leftPath : rightPath
        let chosen = left ? leftSelection : rightSelection
        let entries = (left ? leftEntries : rightEntries).filter { chosen.contains($0.url.path) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !busy, pendingCopy == nil, entries.count > 1, (left ? leftLoaded : rightLoaded) == path, let identity = mountIdentity(path), !path.hasPrefix("/Volumes/") || identity != mountIdentity("/") else { return }
        let alert = NSAlert(); alert.messageText = EN("\(entries.count) Einträge umbenennen", "Rename \(entries.count) items")
        alert.informativeText = L("Text ersetzen: Suchtext und Ersatz eingeben. Nummerieren: Präfix und Startnummer eingeben. Dateiendungen bleiben erhalten.")
        let box = NSStackView(); box.orientation = .vertical; box.alignment = .leading; box.spacing = 8; box.frame = NSRect(x: 0, y: 0, width: 310, height: 90)
        let a = NSTextField(string: ""); a.placeholderString = L("Suchtext oder Präfix"); a.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let b = NSTextField(string: ""); b.placeholderString = L("Ersatz oder Startnummer"); b.widthAnchor.constraint(equalToConstant: 300).isActive = true
        box.addArrangedSubview(a); box.addArrangedSubview(b); alert.accessoryView = box
        alert.addButton(withTitle: L("Text ersetzen")); alert.addButton(withTitle: L("Nummerieren")); alert.addButton(withTitle: L("Abbrechen")); alert.buttons[0].keyEquivalent = ""; alert.buttons[1].keyEquivalent = ""; alert.buttons[2].keyEquivalent = "\r"
        let response = alert.runModal(); guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn, !a.stringValue.isEmpty else { return }
        let start = Int(b.stringValue) ?? 1; guard response != .alertSecondButtonReturn || (start >= 0 && start <= 999999) else { return }
        var plan: [(URL, URL, NSObject)] = []; var names = Set<String>()
        do {
            for (i,e) in entries.enumerated() {
                let ext = e.isDirectory ? "" : e.url.pathExtension
                let stem = ext.isEmpty ? e.name : e.url.deletingPathExtension().lastPathComponent
                let newStem = response == .alertFirstButtonReturn ? stem.replacingOccurrences(of: a.stringValue, with: b.stringValue) : a.stringValue + String(format: "%03d", start+i)
                let name = newStem + (ext.isEmpty ? "" : "." + ext)
                if name == e.name { continue }
                guard !newStem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.utf8.contains(0), names.insert(name.lowercased()).inserted, let id = objectID(e.url) else { throw CopyFailure(detail: "Ungültiger oder mehrfacher Name: " + name) }
                let dest = URL(fileURLWithPath: path).appendingPathComponent(name)
                guard !fm.fileExists(atPath: dest.path) else { throw CopyFailure(detail: "Ziel bereits vorhanden: " + name) }
                plan.append((e.url,dest,id))
            }
            guard !plan.isEmpty else { return }
            let confirm = NSAlert(); confirm.messageText = EN("\(plan.count) Namen ändern?", "Rename \(plan.count) items?"); confirm.informativeText = plan.prefix(12).map { $0.0.lastPathComponent + " → " + $0.1.lastPathComponent }.joined(separator: "\n") + (plan.count > 12 ? "\n…" : "")
            confirm.addButton(withTitle: L("Umbenennen")); confirm.addButton(withTitle: L("Abbrechen")); confirm.buttons[0].keyEquivalent = ""; confirm.buttons[1].keyEquivalent = "\r"
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
            undoMoves = []
            for (src,dst,id) in plan { guard objectID(src)?.isEqual(id) == true else { throw CopyFailure(detail: "Datei wurde ersetzt: " + src.path) }; try exclusiveMove(src,dst,identity: identity); undoMoves.append(UndoMove(original: src,current: dst,mount: identity,object: id)) }
            failed = false; status = "Mehrfach-Umbenennung abgeschlossen"; info = "\(undoMoves.count) Einträge · ⌘Z möglich"; refreshBoth()
        } catch { failed = true; status = "Umbenennen nicht vollständig möglich"; info = error.localizedDescription; refreshBoth() }
    }
    func duplicate(left: Bool) {
        let selected = left ? leftSelection : rightSelection
        let entries = (left ? leftEntries : rightEntries).filter { selected.contains($0.url.path) }
        let path = left ? leftPath : rightPath
        guard !busy, pendingCopy == nil, (left ? leftLoaded : rightLoaded) == path else { return }
        var names: [String: String] = [:]; var used = Set((left ? leftEntries : rightEntries).map { $0.name.lowercased() })
        for entry in entries {
            let ext = entry.isDirectory ? "" : entry.url.pathExtension
            let base = ext.isEmpty ? entry.name : entry.url.deletingPathExtension().lastPathComponent
            var n = 1; var name = ""
            repeat { name = base + (n == 1 ? " Kopie" : " Kopie \(n)") + (ext.isEmpty ? "" : "." + ext); n += 1 } while used.contains(name.lowercased()) || fm.fileExists(atPath: URL(fileURLWithPath: path).appendingPathComponent(name).path)
            used.insert(name.lowercased()); names[entry.url.path] = name
        }
        startCopy(paths: entries.map { $0.url.path }, destinationLeft: left, names: names)
    }
    func pasteFiles(left: Bool) {
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return }
        startCopy(paths: urls.map { $0.path }, destinationLeft: left)
    }
    func copySelected(fromLeft: Bool) {
        guard leftLoaded == leftPath, rightLoaded == rightPath else { return }
        let chosen = fromLeft ? leftSelection : rightSelection
        startCopy(paths: (fromLeft ? leftEntries : rightEntries).filter { chosen.contains($0.url.path) }.map { $0.url.path }, destinationLeft: !fromLeft)
    }
    func startCopy(paths: [String], destinationLeft: Bool, names: [String: String]? = nil, folder: URL? = nil) {
        guard canStartMutation() else { return }
        guard !busy, pendingCopy == nil, !paths.isEmpty else { status = "Zuerst gespeicherten Auftrag fortsetzen oder aufräumen"; return }
        let pane = destinationLeft ? leftPath : rightPath
        let target = folder?.path ?? pane
        guard (destinationLeft ? leftLoaded : rightLoaded) == pane,
              folder == nil || folder?.deletingLastPathComponent().path == pane,
              let identity = mountIdentity(target), !target.hasPrefix("/Volumes/") || identity != mountIdentity("/") else { status = "Ziel nicht verbunden"; return }
        var job = Job(); job.name = "Explorer"; job.sources = Array(Set(paths)).sorted(); job.target = target; job.nasIdentity = identity; job.explorerRoots = true; job.verify = true; job.mode = "Ergänzen"
        var mounts: [String: String] = [:]
        for path in job.sources { guard let id = mountIdentity(path), !path.hasPrefix("/Volumes/") || id != mountIdentity("/") else { status = "Quelle nicht verbunden: " + path; return }; mounts[path] = id }
        job.sourceMounts = mounts; job.destinationNames = names
        if names == nil && !paths.contains(where: { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path == URL(fileURLWithPath: target).standardizedFileURL.resolvingSymlinksInPath().path }) { job.cleanupVersion = 1 }
        // Reject impossible jobs before writing a recovery checkpoint. Sibling folders are allowed.
        let root = URL(fileURLWithPath: target).standardizedFileURL.resolvingSymlinksInPath()
        func contains(_ child: URL, _ parent: URL) -> Bool {
            child.path == parent.path || child.path.hasPrefix(parent.path == "/" ? "/" : parent.path + "/")
        }
        let sources = job.sources.map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath() }
        for (index, source) in sources.enumerated() {
            let destination = root.appendingPathComponent(names?[job.sources[index]] ?? source.lastPathComponent).standardizedFileURL.resolvingSymlinksInPath()
            if explorerSelfCopy(source, root, count: sources.count, customNames: names != nil) {
                var isDirectory: ObjCBool = false
                if fm.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue, !fm.fileExists(atPath: destination.path) { continue }
            }
            if sources.contains(where: { contains(destination, $0) || contains($0, destination) || contains(root, $0) }) {
                failed = true; status = "Kopieren nicht möglich"; info = "Quelle und tatsächliches Ziel überschneiden sich: \(source.path) → \(destination.path). Bitte einen anderen Zielordner wählen."; return
            }
        }
        guard let lease = acquireMutation() else { return }
        do { try fm.createDirectory(at: copyFolder, withIntermediateDirectories: true); try JSONEncoder().encode(job).write(to: copyCheckpoint, options: .atomic) }
        catch { status = "Auftrag nicht speicherbar"; info = error.localizedDescription; return }
        pendingCopy = job; runCopy(job, recovering: false, lease: lease)
    }
    func resumeCopy() { if let job = pendingCopy, !busy, !cleanupPending { runCopy(job, recovering: true) } }
    private func runCopy(_ job: Job, recovering: Bool, lease existingLease: SuiteOperationLease? = nil) {
        guard canStartMutation() else { return }
        guard !busy, let lease = existingLease ?? acquireMutation() else { return }
        stopMeasurement(left: true); stopMeasurement(left: false)
        busy = true; failed = false; progress = 0; copiedCount = 0; skippedCount = 0; remainingCount = 0; copyBytes = 0; copyVerifiedBytes = 0; copyTotal = 0; copyRate = 0; copyDuration = 0; status = "Analysiere …"
        let started = Date()
        let control = Control(); copyControl = control
        let mailbox = ProgressMailbox(), url = copyFolder.appendingPathComponent(job.id.uuidString + ".explorer.log")
        copyLog = url
        copyTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { guard let self, self.copyControl === control, let p = mailbox.take() else { return }; self.progress = p.total > 0 ? min(1, Double(p.bytes)/Double(p.total)) : 0; self.currentItem = p.current; self.copyBytes = p.bytes; self.copyVerifiedBytes = p.verifiedBytes; self.copyTotal = p.total; self.copyRate = p.speed; self.copyDuration = Date().timeIntervalSince(started); self.copiedCount = max(0, p.done - p.skipped); self.skippedCount = p.skipped; self.remainingCount = max(0,p.count-p.done); if !self.stoppingCopy { self.status = p.message } }
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var assertion: IOPMAssertionID = 0
            let awake = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "FileDuo Explorer" as CFString, &assertion) == kIOReturnSuccess
            defer { if awake { IOPMAssertionRelease(assertion) } }
            if !FileManager.default.fileExists(atPath: url.path) { _ = FileManager.default.createFile(atPath: url.path, contents: nil) }
            let handle = try? FileHandle(forWritingTo: url); _ = try? handle?.seekToEnd()
            let writer: (String) -> Void = { text in try? handle?.write(contentsOf: Data((text + "\n").utf8)) }
            let engine = CopyEngine(job, control, recovering: recovering, report: { mailbox.put($0) }, log: writer)
            let result: String, success: Bool
            do { result = try engine.run(); success = true } catch { result = error.localizedDescription; success = false }
            writer(result); try? handle?.close()
            let copied = engine.p.done-engine.skipped, skipped = engine.skipped
            let finalBytes = engine.p.bytes, finalTotal = engine.p.total, written = engine.p.verifiedBytes, duration = Date().timeIntervalSince(started)
            DispatchQueue.main.async { defer { withExtendedLifetime(lease) {} }; guard let self else { return }; self.copyBytes = finalBytes; self.copyVerifiedBytes = written; self.copyTotal = finalTotal; self.copyRate = 0; self.copyDuration = duration; self.stoppingCopy = false; self.copyTimer?.invalidate(); self.copyTimer = nil; self.copyControl = nil; self.busy = false; self.failed = !success; self.copiedCount = copied; self.skippedCount = skipped; self.status = success ? "Kopiervorgang abgeschlossen" : "Auftrag unterbrochen"; self.info = result; if success { self.progress = 1; self.remainingCount = 0; do { try self.fm.removeItem(at: self.copyCheckpoint); self.pendingCopy = nil } catch { self.info += " · Wiederaufnahmedatei konnte nicht entfernt werden"; self.failed = true; self.status = "Kopie beendet · Auftragsstatus nicht bereinigt" } }; self.onCopyRecord?(Record(name: "File Explorer", result: result, log: url.path, written: written, duration: duration, succeeded: success && self.pendingCopy == nil)); self.refreshBoth() }
        }
    }

}
