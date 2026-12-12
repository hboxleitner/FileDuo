import SwiftUI
import QuickLook
import Quartz
import Darwin
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import UserNotifications

enum CopyOutcome {
    case success, cancelled, failed
    var title: String {
        switch self {
        case .success: return "Kopiervorgang erfolgreich abgeschlossen"
        case .cancelled: return "Kopiervorgang abgebrochen"
        case .failed: return "Kopiervorgang nicht erfolgreich abgeschlossen"
        }
    }
    var icon: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .cancelled: return "pause.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }
    var color: Color {
        switch self {
        case .success: return .green
        case .cancelled: return .orange
        case .failed: return .red
        }
    }
}

@MainActor final class LightStore: ObservableObject {
    @Published var sources: [String] = [] { didSet { UserDefaults.standard.set(sources, forKey: "lightSources") } }
    @Published var target = "" { didSet { UserDefaults.standard.set(target, forKey: "lightTarget") } }
    @Published var selection = Set<String>()
    @Published var progress = ProgressInfo()
    @Published var running = false
    @Published var status = "Bereit"
    @Published var outcome: CopyOutcome?
    @Published var completionDetail = ""
    @Published var showCompletion = false
    @Published var saved: Job?
    @Published var logURL: URL?
    @Published var paused = false
    @Published private(set) var notificationsEnabled = UserDefaults.standard.bool(forKey: "lightNotifications")
    private var notificationTicket = UUID()
    func setNotifications(_ enabled: Bool) {
        let ticket = UUID(); notificationTicket = ticket
        if !enabled { notificationsEnabled = false; UserDefaults.standard.set(false, forKey: "lightNotifications"); return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] allowed, _ in
            DispatchQueue.main.async {
                guard let self, self.notificationTicket == ticket else { return }
                self.notificationsEnabled = allowed; UserDefaults.standard.set(allowed, forKey: "lightNotifications")
                if !allowed { self.status = "Mitteilungen nicht erlaubt – Systemeinstellungen prüfen" }
            }
        }
    }
    private func notify(_ record: Record) {
        guard notificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = L(record.succeeded == true ? "FileDuo – Kopieren abgeschlossen" : "FileDuo – Auftrag unterbrochen")
        content.body = record.name + " · " + (L(record.succeeded == true ? "Erfolgreich" : "Details im Kopierprotokoll"))
        let request = UNNotificationRequest(identifier: record.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
    @Published var filters = UserDefaults.standard.string(forKey: "lightFilters") ?? "" { didSet { UserDefaults.standard.set(filters, forKey: "lightFilters") } }
    @Published var profiles: [LightProfile] = (try? JSONDecoder().decode([LightProfile].self, from: UserDefaults.standard.data(forKey: "lightProfiles") ?? Data())) ?? []
    @Published var history: [Record] = (try? JSONDecoder().decode([Record].self, from: UserDefaults.standard.data(forKey: "lightHistory") ?? Data())) ?? []
    func addHistory(_ record: Record) {
        history.insert(record, at: 0); if history.count > 100 { history = Array(history.prefix(100)) }
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: "lightHistory") }
        notify(record)
    }
    @Published private(set) var waiting: [QueuedCopy] = (try? JSONDecoder().decode([QueuedCopy].self, from: UserDefaults.standard.data(forKey: "lightQueue") ?? Data())) ?? []
    @Published private(set) var previewRunning = false
    @Published private(set) var previewText = ""
    @Published private(set) var previewURL: URL?
    private var previewControl: Control?
    private func persistWaiting() { if let data = try? JSONEncoder().encode(waiting) { UserDefaults.standard.set(data, forKey: "lightQueue") } }
    func queueNew() {
        guard waiting.count < 50 else { status = "Maximal 50 vorgemerkte Aufträge"; return }
        let source = NSOpenPanel(); source.canChooseDirectories = true; source.canChooseFiles = false; source.allowsMultipleSelection = true; source.prompt = L("Quellen übernehmen")
        guard source.runModal() == .OK, !source.urls.isEmpty else { return }
        let destination = NSOpenPanel(); destination.canChooseDirectories = true; destination.canChooseFiles = false; destination.prompt = L("Ziel übernehmen")
        guard destination.runModal() == .OK, let dest = destination.url, let identity = mountIdentity(dest.path), !dest.path.hasPrefix("/Volumes/") || identity != mountIdentity("/") else { return }
        var mounts: [String: String] = [:]
        for url in source.urls { guard let mount = mountIdentity(url.path), !url.path.hasPrefix("/Volumes/") || mount != mountIdentity("/") else { return }; mounts[url.path] = mount }
        waiting.append(QueuedCopy(sources: source.urls.map { $0.path }, target: dest.path, targetIdentity: identity, sourceMounts: mounts, filters: filters)); persistWaiting()
    }
    func removeWaiting(_ id: UUID) { waiting.removeAll { $0.id == id }; persistWaiting() }
    func loadWaiting(_ item: QueuedCopy) {
        guard !running, saved == nil, !previewRunning else { return }
        guard mountIdentity(item.target) == item.targetIdentity,
              item.sources.allSatisfy({ path in guard let expected = item.sourceMounts[path] else { return false }; return mountIdentity(path) == expected }) else { status = "Vorgemerktes Laufwerk nicht verbunden oder geändert"; return }
        sources = item.sources; target = item.target; identity = item.targetIdentity; filters = item.filters; selection.removeAll(); status = "Vorgemerkter Auftrag geladen. Copy startet den Auftrag."
    }
    func stopPreview() { previewControl?.cancel() }
    func previewJob() {
        guard !running, saved == nil, !previewRunning, !sources.isEmpty, !target.isEmpty else { return }
        guard let current = mountIdentity(target), identity == nil || current == identity else { previewText = "Ziel nicht verbunden oder geändert"; return }
        var mounts: [String: String] = [:]
        for path in sources { guard let m = mountIdentity(path), !path.hasPrefix("/Volumes/") || m != mountIdentity("/") else { previewText = "Quelle nicht verbunden: " + path; return }; mounts[path] = m }
        var job = Job(); job.sources = sources; job.target = target; job.nasIdentity = current; job.sourceMounts = mounts; job.filters = filters
        let snapshot = job, control = Control(), url = folder.appendingPathComponent(job.id.uuidString + ".preview.log")
        previewControl = control; previewRunning = true; previewText = "Kopiervorschau wird ermittelt …"; previewURL = nil
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var result: String
            do {
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CopyFailure(detail: "Vorschauprotokoll nicht erstellbar") }
                let handle = try FileHandle(forWritingTo: url); defer { try? handle.close() }
                var logFailure: Error?
                let engine = CopyEngine(snapshot, control, report: { _ in }, log: { line in
                    do { try handle.write(contentsOf: Data((line + "\n").utf8)) } catch { logFailure = error; control.cancel() }
                })
                result = try engine.previewClassic(); if let logFailure { throw logFailure }; try handle.write(contentsOf: Data((result + "\n").utf8))
            } catch { result = "Vorschau unvollständig: " + error.localizedDescription }
            DispatchQueue.main.async { guard let self, self.previewControl === control else { return }; self.previewControl = nil; self.previewRunning = false; self.previewText = result; if FileManager.default.fileExists(atPath: url.path) { self.previewURL = url } }
        }
    }
    private var startedAt: Date?
    func saveProfile() {
        guard !running, saved == nil, !sources.isEmpty, let identity, !target.isEmpty, mountIdentity(target) == identity else { return }
        let alert = NSAlert(); alert.messageText = L("Kopierprofil speichern")
        let field = NSTextField(string: L("Profil")); field.frame = NSRect(x: 0, y: 0, width: 260, height: 24); alert.accessoryView = field
        alert.addButton(withTitle: L("Speichern")); alert.addButton(withTitle: L("Abbrechen")); alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        profiles.append(LightProfile(name: name, sources: sources, target: target, identity: identity, filters: filters)); persistProfiles()
    }
    func persistProfiles() { if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: "lightProfiles") } }
    func loadProfile(_ profile: LightProfile) {
        guard !running, saved == nil else { return }
        guard mountIdentity(profile.target) == profile.identity else { status = "Profillaufwerk nicht verbunden oder geändert"; return }
        sources = profile.sources; target = profile.target; identity = profile.identity; filters = profile.filters; selection.removeAll(); status = "Profil geladen: " + profile.name
    }
    func removeProfile(_ id: UUID) { guard !running, saved == nil else { return }; profiles.removeAll { $0.id == id }; persistProfiles() }
    private var token: Control?
    private var progressTimer: Timer?
    private var identity: String? { didSet { UserDefaults.standard.set(identity, forKey: "lightIdentity") } }
    private var assertion: IOPMAssertionID = 0
    private var awake = false
    private let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FolderCopyLight")
    private var checkpoint: URL { folder.appendingPathComponent("recovery.json") }
    init() {
        sources = UserDefaults.standard.stringArray(forKey: "lightSources") ?? []; target = UserDefaults.standard.string(forKey: "lightTarget") ?? ""; identity = UserDefaults.standard.string(forKey: "lightIdentity")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: checkpoint.path) {
                let j = try JSONDecoder().decode(Job.self, from: Data(contentsOf: checkpoint))
                saved = j; sources = j.sources; target = j.target; identity = j.nasIdentity
                status = "Unterbrochener Auftrag gefunden."
            }
        } catch { status = "Auftragsstatus nicht lesbar: " + error.localizedDescription }
    }
    func pick(_ source: Bool) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = source
        if panel.runModal() == .OK {
            if source { for u in panel.urls where !sources.contains(u.path) { sources.append(u.path) } }
            else if let u = panel.url { target = u.path; identity = mountIdentity(u.path) }
        }
    }
    func pasteSources(asTarget: Bool = false) {
        guard !running, saved == nil else { return }
        let board = NSPasteboard.general
        let objects = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []
        var urls = objects.compactMap { ($0 as? NSURL).map { $0 as URL } }
        // Finder copies file URLs; copied text may instead contain one absolute path per line.
        if urls.isEmpty, let text = board.string(forType: .string) {
            for line in text.components(separatedBy: .newlines) where !line.isEmpty {
                let raw = line.trimmingCharacters(in: .whitespacesAndNewlines)
                let exact = (line as NSString).expandingTildeInPath
                let trimmed = (raw as NSString).expandingTildeInPath
                if exact.hasPrefix("/"), FileManager.default.fileExists(atPath: exact) {
                    urls.append(URL(fileURLWithPath: exact))
                } else if let url = URL(string: raw), url.isFileURL {
                    urls.append(url)
                } else if trimmed.hasPrefix("/") {
                    urls.append(URL(fileURLWithPath: trimmed))
                }
            }
        }
        if asTarget {
            guard urls.count == 1, let u = urls.first, u.isFileURL, let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), v.isDirectory == true, v.isSymbolicLink != true, let mount = mountIdentity(u.path) else { status = "Bitte genau einen verfügbaren Zielordner kopieren."; return }
            target = u.standardizedFileURL.path; identity = mount; status = "Zielordner eingefügt"; return
        }
        var known = Set(sources.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        var added = 0; var invalid = 0; var duplicate = 0
        for url in urls {
            guard url.isFileURL else { invalid += 1; continue }
            let u = url.standardizedFileURL
            guard u.path != "/", let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), v.isDirectory == true, v.isSymbolicLink != true else { invalid += 1; continue }
            guard known.insert(u.path).inserted else { duplicate += 1; continue }
            sources.append(u.path); added += 1
        }
        if urls.isEmpty { status = "Keine Ordner in der Zwischenablage. Im Finder Ordner kopieren oder absolute Pfade (je Zeile ein Pfad) kopieren." }
        else { status = "\(added) Ordner hinzugefügt · \(duplicate) bereits vorhanden · \(invalid) ungültig" }
    }
    func remove() { guard !running, saved == nil else { return }; sources.removeAll { selection.contains($0) }; selection.removeAll() }
    func clearTarget() { guard !running, saved == nil else { return }; target = ""; identity = nil; status = "Ziel aus Auftrag entfernt" }

    func discard() {
        do { if FileManager.default.fileExists(atPath: checkpoint.path) { try FileManager.default.removeItem(at: checkpoint) }; saved = nil; status = "Auftrag verworfen. Teilkopien bleiben erhalten." }
        catch { status = error.localizedDescription }
    }
    func start() {
        guard !running, !previewRunning, !sources.isEmpty, !target.isEmpty else { return }
        outcome = nil; completionDetail = ""; showCompletion = false
        let recovering = saved != nil
        var j = saved ?? Job(); j.sources = sources; j.target = target; j.mode = "Ergänzen"; j.verify = true; j.retries = 2; if !recovering { j.filters = filters }
        guard let current = mountIdentity(target), !target.hasPrefix("/Volumes/") || current != mountIdentity("/"), identity == nil || identity == current else { status = "Ziel nicht verbunden oder geändert. Bitte ursprüngliches Laufwerk verbinden."; return }
        j.nasIdentity = current; identity = current
        if !recovering {
            var mounts: [String: String] = [:]
            for path in j.sources { guard let m = mountIdentity(path), !path.hasPrefix("/Volumes/") || m != mountIdentity("/") else { status = "Quelle nicht verbunden: " + path; return }; mounts[path] = m }
            j.sourceMounts = mounts
        } else if let mounts = j.sourceMounts, !j.sources.allSatisfy({ mountIdentity($0) == mounts[$0] }) { status = "Ursprüngliches Quelllaufwerk verbinden"; return }
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); try JSONEncoder().encode(j).write(to: checkpoint, options: .atomic) }
        catch { status = "Auftrag nicht speicherbar: " + error.localizedDescription; return }
        let job = j; startedAt = Date(); saved = job; running = true; progress = ProgressInfo(); status = "Kopiervorgang läuft …"
        let control = Control(); token = control
        awake = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "FileDuo" as CFString, &assertion) == kIOReturnSuccess
        let url = folder.appendingPathComponent(job.id.uuidString + ".log"); logURL = url
        let mailbox = ProgressMailbox()
        progressTimer?.invalidate()
        // Main-run-loop timer consumes at most one snapshot; no per-file UI dispatch.
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self, self.running, self.token === control, let p = mailbox.take() else { return }
                self.progress = p
            }
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            if !FileManager.default.fileExists(atPath: url.path) { _ = FileManager.default.createFile(atPath: url.path, contents: nil) }
            let handle = try? FileHandle(forWritingTo: url); _ = try? handle?.seekToEnd()
            let writer: (String) -> Void = { text in autoreleasepool { try? handle?.write(contentsOf: Data((text + "\n").utf8)) } }
            let engine = CopyEngine(job, control, recovering: recovering, report: { p in mailbox.put(p) }, log: writer)
            let result: String; let success: Bool
            do { result = try engine.run(); success = engine.errors == 0 }
            catch { result = error.localizedDescription; success = false }
            writer(result); try? handle?.close()
            DispatchQueue.main.async { if let p = mailbox.take() { self?.progress = p }; self?.finish(result, success: success, cancelled: control.stopped) }
        }
    }
    func togglePause() { guard running else { return }; paused.toggle(); token?.pause(paused) }
    func cancel() { token?.cancel(); status = "Unterbreche …" }
    private func finish(_ result: String, success: Bool, cancelled: Bool) {
        progressTimer?.invalidate(); progressTimer = nil
        if awake { IOPMAssertionRelease(assertion); awake = false }; running = false; paused = false; token = nil; status = result
        if success {
            do { try FileManager.default.removeItem(at: checkpoint); saved = nil }
            catch { status += " – Auftragsstatus konnte nicht entfernt werden." }
        }
        if success && saved == nil {
            outcome = .success
            completionDetail = status + "\nNeu kopierte Dateien wurden per SHA-256 geprüft. Vorhandene Dateien wurden ggf. übersprungen und nicht verifiziert."
        } else if success {
            outcome = .failed
            completionDetail = "Dateikopie beendet, aber der Auftragsstatus konnte nicht bereinigt werden.\n" + status
        } else {
            outcome = cancelled ? .cancelled : .failed
            completionDetail = status + "\nDer gespeicherte Auftrag kann fortgesetzt werden. Details stehen im Protokoll."
        }
        let record = Record(name: "File Transfer", result: status, log: logURL?.path ?? "", written: progress.verifiedBytes, duration: startedAt.map { Date().timeIntervalSince($0) }, succeeded: success && saved == nil)
        addHistory(record)
        startedAt = nil
        showCompletion = true
    }
}


enum AppSection: String, CaseIterable, Identifiable {
    case light = "File Transfer"
    case explorer = "File Explorer"
    var id: String { rawValue }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system = "Automatisch"
    case light = "Hell"
    case dark = "Dunkel"
    var id: String { rawValue }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// Use the system Quick Look renderer in a window we can reliably toggle.
@MainActor final class ExplorerPreview: ObservableObject {
    private var window: NSPanel?
    private var renderer: QLPreviewView?
    private var urls: [URL] = []
    private var index = 0
    private(set) var sideLeft = true
    var visible: Bool { window?.isVisible == true }
    func step(_ delta: Int) -> URL? {
        let next = index + delta
        guard visible, urls.indices.contains(next) else { return nil }
        index = next
        let url = urls[index]
        window?.title = "\(index + 1)/\(urls.count) · " + url.lastPathComponent
        renderer?.previewItem = url as NSURL
        renderer?.refreshPreviewItem()
        return url
    }
    func openCurrent() { if urls.indices.contains(index) { NSWorkspace.shared.open(urls[index]) } }
    func toggleFullScreen() { window?.toggleFullScreen(nil) }
    func close() {
        window?.orderOut(nil)
        renderer?.previewItem = nil
        renderer = nil
        window?.contentView = nil
        window = nil
        urls = []
    }
    func open(_ url: URL, among ordered: [URL], left: Bool) {
        close()
        urls = ordered.contains(url) ? ordered : [url]
        index = urls.firstIndex(of: url) ?? 0
        sideLeft = left
        let frame = NSRect(x: 0, y: 0, width: 820, height: 600)
        guard let view = QLPreviewView(frame: frame, style: .normal) else { return }
        let panel = NSPanel(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior.insert(.fullScreenPrimary)
        panel.title = "\(index + 1)/\(urls.count) · " + url.lastPathComponent
        panel.minSize = NSSize(width: 320, height: 240)
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        renderer = view
        window = panel
        view.previewItem = url as NSURL
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        view.refreshPreviewItem()
    }
}
@MainActor final class ExplorerIcons {
    static let shared = ExplorerIcons()
    private let cache = NSCache<NSString, NSImage>()
    private init() { cache.countLimit = 512; cache.totalCostLimit = 16 * 1024 * 1024 }
    func icon(_ entry: ExplorerEntry) -> NSImage {
        let key = entry.url.path as NSString
        if let image = cache.object(forKey: key) { return image }
        let image = NSWorkspace.shared.icon(forFile: entry.url.path)
        cache.setObject(image, forKey: key, cost: 32768); return image
    }
}
struct WindowFrameSaver: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { let view = NSView(); DispatchQueue.main.async { view.window?.setFrameAutosaveName("FolderCopyLight.MainWindow") }; return view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
@MainActor struct ExplorerSearchSheet: View {
    let root: String
    let hidden: Bool
    let openParent: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var extensionFilter = ""
    @State private var recursive = true
    @State private var results: [URL] = []
    @State private var running = false
    @State private var message = "Suchbegriff oder Dateiendung eingeben."
    @State private var control: Control?
    private func start() {
        guard !running else { return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let types = Set(extensionFilter.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))) }.filter { !$0.isEmpty })
        guard !text.isEmpty || !types.isEmpty else { return }
        let token = Control(); control = token; running = true; results = []; message = "Suche …"
        let includeHidden = hidden, descend = recursive, base = root
        DispatchQueue.global(qos: .utility).async {
            var found: [URL] = []; var issues = 0; var limited = false
            let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
            let url = URL(fileURLWithPath: base)
            var options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
            if !descend { options.insert(.skipsSubdirectoryDescendants) }
            if let identity = mountIdentity(base), (!base.hasPrefix("/Volumes/") || identity != mountIdentity("/")), let iterator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: options, errorHandler: { _,_ in issues += 1; return !token.stopped }) {
                var visited = 0
                while !token.stopped, let item = iterator.nextObject() as? URL {
                    visited += 1
                    if visited.isMultiple(of: 256), mountIdentity(base) != identity { issues += 1; break }
                    autoreleasepool {
                        guard let v = try? item.resourceValues(forKeys: Set(keys)) else { issues += 1; iterator.skipDescendants(); return }
                        if v.isSymbolicLink == true { iterator.skipDescendants(); return }
                        if (text.isEmpty || item.lastPathComponent.localizedCaseInsensitiveContains(text)) && (types.isEmpty || (v.isDirectory != true && types.contains(item.pathExtension.lowercased()))) { found.append(item) }
                    }
                    if found.count >= 2000 { limited = true; break }
                }
            } else { issues += 1 }
            let final = found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            let summary = "\(final.count) Treffer" + (limited ? " · Limit erreicht (2.000)" : "") + (issues > 0 ? " · \(issues) Lesefehler" : "") + (token.stopped ? " · abgebrochen" : "")
            DispatchQueue.main.async { guard control === token else { return }; results = final; message = summary; running = false; control = nil }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Erweiterte Suche")).font(.title2.bold()); Text(root).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            HStack { TextField(L("Name enthält …"), text: $query).onSubmit { start() }; TextField(L("Endungen: jpg, pdf"), text: $extensionFilter).onSubmit { start() } }.textFieldStyle(.roundedBorder)
            HStack { Toggle(L("Unterordner durchsuchen"), isOn: $recursive); Spacer(); if running { Button(L("Abbrechen")) { control?.cancel() } } else { Button(L("Suchen")) { start() }.keyboardShortcut(.defaultAction) } }
            List(results, id: \.path) { url in
                HStack { VStack(alignment: .leading) { Text(url.lastPathComponent); Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1) }; Spacer(); Button(L("Ordner öffnen")) { control?.cancel(); openParent(url); dismiss() }.buttonStyle(.borderless) }
            }
            HStack { if running { ProgressView().controlSize(.small) }; Text(L(message)).font(.caption); Spacer(); Button(L("Schließen")) { control?.cancel(); dismiss() } }
        }.padding(20).frame(minWidth: 650, minHeight: 420).onDisappear { control?.cancel(); control = nil }
    }
}
// Local, non-activating tooltip: no global macOS preference changes.
@MainActor private final class ExplorerTooltip: ObservableObject {
    private var pending: Task<Void, Never>?
    private var panel: NSPanel?
    func hover(_ inside: Bool, text: String) {
        hide()
        guard inside else { return }
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            guard !Task.isCancelled, NSApp.isActive else { return }
            self?.show(text)
        }
    }
    private func show(_ text: String) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) else { return }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .labelColor
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 16, height: label.frame.height + 10)
        let bounds = screen.visibleFrame
        let x = max(bounds.minX, min(mouse.x + 12, bounds.maxX - size.width))
        let y = max(bounds.minY, min(mouse.y - size.height - 18, bounds.maxY - size.height))
        let window = NSPanel(contentRect: NSRect(origin: NSPoint(x: x, y: y), size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = true
        window.ignoresMouseEvents = true
        window.hasShadow = true
        window.backgroundColor = .windowBackgroundColor
        label.frame.origin = NSPoint(x: 8, y: 5)
        window.contentView?.addSubview(label)
        panel = window
        window.orderFrontRegardless()
    }
    func hide() {
        pending?.cancel(); pending = nil
        panel?.orderOut(nil); panel = nil
    }
}
@MainActor private struct ExplorerFastHelp: ViewModifier {
    let message: String
    @StateObject private var tooltip = ExplorerTooltip()
    func body(content: Content) -> some View {
        content.accessibilityHint(Text(message))
            .onHover { tooltip.hover($0, text: message) }
            .onDisappear { tooltip.hide() }
            .onChange(of: message) { _ in tooltip.hide() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in tooltip.hide() }
    }
}
private extension View {
    @MainActor func fastHelp(_ message: String) -> some View { modifier(ExplorerFastHelp(message: message)) }
}

@MainActor struct LightView: View {
    @State private var tabDragID: UUID?
    @State private var tabDragLeft = true
    private let tabDragType = "local.foldercopy.light.tab-reorder"
    @State private var favoritesShown = false
    @AppStorage("explorerThumbnailsLeft") private var leftThumbnails = false
    @AppStorage("explorerThumbnailsRight") private var rightThumbnails = false
    @State private var leftInlinePreview = false
    @State private var rightInlinePreview = false
    @State private var advancedSearchLeft: Bool? = nil
    @State private var advancedSearchShown = false
    @ObservedObject var store: LightStore
    @StateObject private var explorer = ExplorerStore()
    @AppStorage(PilotLanguage.key) private var language = "de"
    @AppStorage("FolderCopyLight.Appearance") private var appearanceRaw = AppAppearance.system.rawValue
    @State private var section: AppSection = .explorer
    @State private var details = true
    @State private var targetSelected = false
    @State private var pasteTarget = false
    @State private var pasteMonitor: Any? = nil
    @State private var leftCopiedPath: UUID? = nil
    @State private var rightCopiedPath: UUID? = nil
    @State private var leftSearch = ""
    @StateObject private var preview = ExplorerPreview()
    @State private var activeLeft = true
    @State private var dragTicket: String = ""
    @State private var dragPaths: [String] = []
    @State private var dragMounts: [String: String] = [:]
    @State private var dragLeft = true
    private let internalDragType = "local.foldercopy.light.internal-copy"
    private func dragProvider(_ entry: ExplorerEntry, left: Bool) -> NSItemProvider {
        let provider = NSItemProvider()
        guard !store.running, !explorer.busy, explorer.pendingCopy == nil,
              (left ? explorer.leftLoaded : explorer.rightLoaded) == (left ? explorer.leftPath : explorer.rightPath) else { return provider }
        let selected = left ? explorer.leftSelection : explorer.rightSelection
        let paths = selected.contains(entry.url.path) ? Array(selected).sorted() : [entry.url.path]
        var mounts: [String: String] = [:]
        for path in paths { guard let mount = mountIdentity(path), !path.hasPrefix("/Volumes/") || mount != mountIdentity("/") else { return provider }; mounts[path] = mount }
        let ticket = UUID().uuidString
        dragTicket = ticket; dragPaths = paths; dragMounts = mounts; dragLeft = left
        // Export the dragged file URL to other apps, without exposing the internal copy ticket.
        if !entry.isDirectory {
            provider.registerObject(entry.url as NSURL, visibility: .all)
        }
        provider.registerDataRepresentation(forTypeIdentifier: internalDragType, visibility: .ownProcess) { completion in
            completion(Data(ticket.utf8), nil); return nil
        }
        return provider
    }
    private func acceptDrag(_ providers: [NSItemProvider], left: Bool) -> Bool {
        guard !store.running, !explorer.busy, explorer.pendingCopy == nil, dragLeft != left,
              let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(internalDragType) }) else { return false }
        let destination = left ? explorer.leftPath : explorer.rightPath
        guard (left ? explorer.leftLoaded : explorer.rightLoaded) == destination, let destinationMount = mountIdentity(destination) else { return false }
        let ticket = dragTicket, paths = dragPaths, mounts = dragMounts
        _ = provider.loadDataRepresentation(forTypeIdentifier: internalDragType) { data, _ in
            guard let data, String(data: data, encoding: .utf8) == ticket else { return }
            DispatchQueue.main.async {
                guard dragTicket == ticket, !store.running, !explorer.busy, explorer.pendingCopy == nil,
                      (left ? explorer.leftPath : explorer.rightPath) == destination,
                      (left ? explorer.leftLoaded : explorer.rightLoaded) == destination,
                      mountIdentity(destination) == destinationMount,
                      paths.allSatisfy({ mountIdentity($0) == mounts[$0] }) else { return }
                dragTicket = ""; dragPaths = []; dragMounts = [:]
                explorer.startCopy(paths: paths, destinationLeft: left)
            }
        }
        return true
    }
    @State private var folderDraftPath: String? = nil
    @State private var folderDraftLeft = true
    @State private var folderDraftName = "Neuer Ordner"
    @FocusState private var folderDraftFocused: Bool
    @State private var renameEntry: ExplorerEntry? = nil
    @State private var renameLeft = true
    @State private var renameName = ""
    @State private var renameIdentity = ""
    @FocusState private var renameFocused: Bool
    private func cancelRename() { renameEntry = nil; renameFocused = false }
    private func beginRename(_ entry: ExplorerEntry, left: Bool) {
        let path = entry.url.deletingLastPathComponent().path
        guard !store.running, !explorer.busy, (left ? explorer.leftLoaded : explorer.rightLoaded) == path, (left ? explorer.leftPath : explorer.rightPath) == path, let identity = mountIdentity(path) else { return }
        folderDraftPath = nil
        activeLeft = left; renameLeft = left; renameName = entry.name; renameIdentity = identity; renameEntry = entry
        if left { explorer.leftSelection = [entry.url.path] } else { explorer.rightSelection = [entry.url.path] }
        DispatchQueue.main.async { renameFocused = true }
    }
    private func finishRename() {
        guard let entry = renameEntry, !store.running, !explorer.busy else { return }
        if explorer.rename(entry, left: renameLeft, name: renameName, expectedIdentity: renameIdentity) { cancelRename() }
    }
    private func isRenaming(_ entry: ExplorerEntry, left: Bool) -> Bool { renameLeft == left && renameEntry?.url.path == entry.url.path }
    private func renameField() -> some View {
        TextField("Name", text: $renameName)
            .textFieldStyle(.roundedBorder).focused($renameFocused)
            .onSubmit { finishRename() }
            .onExitCommand { cancelRename() }
    }
    private func beginFolder(left: Bool) {
        let path = left ? explorer.leftPath : explorer.rightPath
        guard !store.running, !explorer.busy, (left ? explorer.leftLoaded : explorer.rightLoaded) == path else { return }
        cancelRename()
        activeLeft = left
        folderDraftLeft = left
        folderDraftName = L("Neuer Ordner")
        folderDraftPath = path
        DispatchQueue.main.async { folderDraftFocused = true }
    }
    private func finishFolder() {
        guard let path = folderDraftPath else { return }
        let left = folderDraftLeft
        let name = folderDraftName
        folderDraftPath = nil
        if left { leftSearch = "" } else { rightSearch = "" }
        guard !store.running else { return }
        explorer.createFolder(left: left, name: name, expectedPath: path)
    }
    private func previewEntries(left: Bool) -> [ExplorerEntry] {
        explorer.visibleEntries(left: left, query: left ? leftSearch : rightSearch, sort: left ? leftSort : rightSort)
    }
    @AppStorage("Explorer.left.sizeWidth") private var leftSizeWidth: Double = 76
    @AppStorage("Explorer.left.addedWidth") private var leftAddedWidth: Double = 115
    @AppStorage("Explorer.left.modifiedWidth") private var leftModifiedWidth: Double = 115
    @AppStorage("Explorer.right.sizeWidth") private var rightSizeWidth: Double = 76
    @AppStorage("Explorer.right.addedWidth") private var rightAddedWidth: Double = 115
    @AppStorage("Explorer.right.modifiedWidth") private var rightModifiedWidth: Double = 115
    @State private var rightSearch = ""
    @State private var leftSort = ExplorerSort()
    @State private var rightSort = ExplorerSort()
    @State private var leftGrid = false
    @State private var rightGrid = false
    private var appearance: AppAppearance {
        get { AppAppearance(rawValue: appearanceRaw) ?? .system }
        nonmutating set { appearanceRaw = newValue.rawValue }
    }
    private var locked: Bool { store.running || store.saved != nil || store.previewRunning }
    private var analyzing: Bool { store.progress.message.hasPrefix("Analysiere") }
    private var fraction: Double { store.progress.total > 0 ? min(1, max(0, Double(store.progress.bytes) / Double(store.progress.total))) : 0 }
    private var color: Color { store.running ? .blue : (store.outcome?.color ?? (store.saved != nil ? .orange : .secondary)) }
    private var statusIcon: String { store.running ? "arrow.triangle.2.circlepath" : (store.outcome?.icon ?? (store.saved != nil ? "exclamationmark.triangle" : "circle")) }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if section == .light {
                lightArea
            } else {
                explorerArea
            }
        }
        .padding(22)
        .frame(minWidth: 1120, minHeight: 720)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.locale, Locale(identifier: language == "en" ? "en" : "de"))
        .background(WindowFrameSaver())
        .onChange(of: explorer.leftPath) { _ in if renameLeft { cancelRename() } }
        .onChange(of: explorer.rightPath) { _ in if !renameLeft { cancelRename() } }
        .onChange(of: section) { _ in cancelRename() }
        .onChange(of: explorer.showHidden) { _ in explorer.refreshBoth() }
        .onAppear {
            explorer.onCopyRecord = { [weak store] record in store?.addHistory(record) }
            if pasteMonitor == nil {
                pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    let consumed = MainActor.assumeIsolated { () -> Bool in
                        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                        let shortcutFlags = flags.intersection([.command, .control, .option, .shift])
                        if preview.visible, shortcutFlags == .command, event.charactersIgnoringModifiers?.lowercased() == "o" { preview.openCurrent(); return true }
                        if preview.visible, shortcutFlags == [.command, .control], event.charactersIgnoringModifiers?.lowercased() == "f" { preview.toggleFullScreen(); return true }
                        if preview.visible, shortcutFlags.isEmpty, (event.keyCode == 49 || event.keyCode == 53) {
                            if !event.isARepeat { preview.close() }
                            return true
                        }
                        if preview.visible, shortcutFlags.isEmpty, [123, 124, 125, 126].contains(event.keyCode) {
                            if let url = preview.step(event.keyCode == 123 || event.keyCode == 126 ? -1 : 1) {
                                if preview.sideLeft { explorer.leftSelection = [url.path] } else { explorer.rightSelection = [url.path] }
                            }
                            return true
                        }
                        if !advancedSearchShown, !favoritesShown, event.window?.isKeyWindow == true, section == .explorer, !explorer.busy, !store.running, !(event.window?.firstResponder is NSTextView), NSApp.modalWindow == nil {
                            let mods = flags.intersection([.command, .control, .option, .shift])
                            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
                            let selected = activeLeft ? explorer.leftSelection : explorer.rightSelection
                            let entries = activeLeft ? explorer.leftEntries : explorer.rightEntries
                            let search = activeLeft ? leftSearch : rightSearch
                            let items = entries.filter { selected.contains($0.url.path) }
                            if mods == .command || mods == .control {
                                if key == "a" {
                                    let all = Set(entries.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }.map { $0.url.path })
                                    if activeLeft { explorer.leftSelection = all } else { explorer.rightSelection = all }; return true
                                }
                            }
                            if mods == .command {
                                if event.keyCode == 51 { explorer.trash(selected, left: activeLeft, confirm: false); return true }
                                if key == "c", !items.isEmpty { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects(items.map { $0.url as NSURL }); return true }
                                if key == "v" { explorer.pasteFiles(left: activeLeft); return true }
                                if key == "d" { explorer.duplicate(left: activeLeft); return true }
                                if key == "z" { explorer.undoLastMove(); return true }
                                if key == "r" { explorer.refresh(sideLeft: activeLeft); return true }
                                if event.keyCode == 126 { explorer.goUp(left: activeLeft); return true }
                                if event.keyCode == 125, items.count == 1 { explorer.open(items[0], left: activeLeft); return true }
                                if key == "[" { explorer.navigateHistory(left: activeLeft, forward: false); return true }
                                if key == "]" { explorer.navigateHistory(left: activeLeft, forward: true); return true }
                            }
                            if mods == [.command, .option], key == "r" { explorer.batchRename(left: activeLeft); return true }
                            if mods == [.command, .option], key == "v" { explorer.moveClipboard(left: activeLeft); return true }
                            if mods == [.command, .shift], key == "n" { beginFolder(left: activeLeft); return true }
                            if mods == [.command, .shift], key == "." { explorer.showHidden.toggle(); return true }
                            if mods.isEmpty, event.keyCode == 49, let item = previewEntries(left: activeLeft).first(where: { selected.contains($0.url.path) }) { if !event.isARepeat { preview.open(item.url, among: previewEntries(left: activeLeft).map { $0.url }, left: activeLeft) }; return true }
                            if mods.isEmpty, [36, 76].contains(event.keyCode), items.count == 1 { if !event.isARepeat { beginRename(items[0], left: activeLeft) }; return true }
                            if (activeLeft ? leftGrid : rightGrid), (mods.isEmpty || mods == .shift), [123, 124, 125, 126].contains(event.keyCode) {
                                let ordered = previewEntries(left: activeLeft)
                                if !ordered.isEmpty {
                                    let previous = event.keyCode == 123 || event.keyCode == 126
                                    let current = previous ? ordered.firstIndex(where: { selected.contains($0.url.path) }) : ordered.lastIndex(where: { selected.contains($0.url.path) })
                                    let next = current.map { max(0, min(ordered.count - 1, $0 + (previous ? -1 : 1))) } ?? (previous ? ordered.count - 1 : 0)
                                    var result = mods == .shift ? selected : Set<String>()
                                    result.insert(ordered[next].url.path)
                                    if activeLeft { explorer.leftSelection = result } else { explorer.rightSelection = result }
                                }
                                return true
                            }
                            if mods.isEmpty, key.count == 1, let character = key.first, character.isLetter || character.isNumber {
                                let ordered = previewEntries(left: activeLeft)
                                let start = ordered.firstIndex { selected.contains($0.url.path) }.map { $0 + 1 } ?? 0
                                let match = ordered.dropFirst(start).first { $0.name.lowercased().hasPrefix(key) } ?? ordered.prefix(start).first { $0.name.lowercased().hasPrefix(key) }
                                if let match { if activeLeft { explorer.leftSelection = [match.url.path] } else { explorer.rightSelection = [match.url.path] }; return true }
                            }
                            if mods.isEmpty, event.keyCode == 53 { if activeLeft { explorer.leftSelection.removeAll() } else { explorer.rightSelection.removeAll() }; return true }
                        }
                        guard event.window?.isKeyWindow == true, section == .light, !locked, event.charactersIgnoringModifiers?.lowercased() == "v", flags.intersection([.command, .control, .option, .shift]) == .command || flags.intersection([.command, .control, .option, .shift]) == .control else { return false }
                        store.pasteSources(asTarget: pasteTarget)
                        return true
                    }
                    return consumed ? nil : event
                }
            }
        }
        .onDisappear { preview.close(); if let monitor = pasteMonitor { NSEvent.removeMonitor(monitor); pasteMonitor = nil } }
        .sheet(isPresented: $favoritesShown) { FavoriteManager(store: explorer) }
        .sheet(isPresented: $advancedSearchShown) {
            let left = advancedSearchLeft ?? true
            ExplorerSearchSheet(root: left ? explorer.leftPath : explorer.rightPath, hidden: explorer.showHidden) { url in
                if left { leftSearch = ""; explorer.leftPath = url.deletingLastPathComponent().path } else { rightSearch = ""; explorer.rightPath = url.deletingLastPathComponent().path }
                explorer.refresh(sideLeft: left, selectPath: url.path)
            }
        }
        .alert(L(store.outcome?.title ?? "Kopiervorgang beendet"), isPresented: $store.showCompletion) {
            Button("OK", role: .cancel) {}
            if let url = store.logURL { Button(L("Protokoll öffnen")) { NSWorkspace.shared.open(url) } }
        } message: { Text(L(store.completionDetail)) }
    }
    private var header: some View {
        ZStack {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("FileDuo").font(.title2.bold())
                    Text("File Management & Transfer · 2.0 RC3").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $language) {
                    Text("DE").tag("de"); Text("EN").tag("en")
                }.labelsHidden().pickerStyle(.segmented).frame(width: 92)
                    .fastHelp(EN("Sprache wechseln – Deutsch / Englisch", "Switch language – German / English"))
                    .accessibilityLabel(EN("Sprache", "Language"))
                Picker(L("Darstellung"), selection: Binding(get: { appearance }, set: { appearance = $0 })) {
                    ForEach(AppAppearance.allCases) { style in Text(L(style.rawValue)).tag(style) }
                }.pickerStyle(.menu).frame(width: 150)
            }
            Picker(L("Ansicht"), selection: $section) {
                ForEach(AppSection.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 320)
                .disabled(store.running || explorer.busy)
        }
    }
    private var lightArea: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        sourcesPanel
                        actions
                        targetPanel
                    }
                    HStack(spacing: 12) {
                        feature(L("Kein Überschreiben"), icon: "lock.shield", tint: .blue)
                        feature(L("SHA-256 für neue Dateien"), icon: "checkmark.shield", tint: .green)
                        feature(L("Wiederaufnahme"), icon: "arrow.clockwise", tint: .orange)
                    }
                    HStack {
                        Menu(L("Kopierprofile")) {
                            Button(L("Aktuelle Auswahl speichern …")) { store.saveProfile() }.disabled(locked || store.sources.isEmpty || store.target.isEmpty)
                            ForEach(store.profiles) { profile in
                                Menu(profile.name) { Button(L("Laden")) { store.loadProfile(profile) }; Button(L("Profil entfernen"), role: .destructive) { store.removeProfile(profile.id) } }
                            }
                        }.disabled(locked)
                        Menu(L("Warteliste")) {
                            Button(L("Auftrag vormerken …")) { store.queueNew() }
                            if store.waiting.isEmpty { Text(L("Keine vorgemerkten Aufträge")) }
                            ForEach(store.waiting) { item in
                                Menu(item.target) {
                                    Button(L("Laden (manueller Start)")) { store.loadWaiting(item) }.disabled(locked || explorer.busy)
                                    Button(L("Eintrag entfernen")) { store.removeWaiting(item.id) }
                                }
                            }
                        }
                        Button(L(store.previewRunning ? "Vorschau abbrechen" : "Kopiervorschau")) { if store.previewRunning { store.stopPreview() } else { store.previewJob() } }
                            .disabled(!store.previewRunning && (locked || explorer.busy || store.sources.isEmpty || store.target.isEmpty))
                        Menu(L("Kopierhistorie")) {
                            if store.history.isEmpty { Text(L("Keine Aufträge")) }
                            ForEach(store.history) { record in
                                Button(record.date.formatted(date: .numeric, time: .shortened) + " · " + record.name + " · " + (L(record.succeeded == true ? "Erfolgreich" : "Unterbrochen")) + " · " + String(Int(record.duration ?? 0)) + " s") {
                                    if !record.log.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: record.log)) }
                                }.disabled(record.log.isEmpty)
                            }
                        }
                        Toggle(L("Mitteilungen"), isOn: Binding(get: { store.notificationsEnabled }, set: { store.setNotifications($0) })).toggleStyle(.checkbox)
                        Spacer()
                    }
                    if !store.previewText.isEmpty {
                        HStack {
                            if store.previewRunning { ProgressView().controlSize(.small) }
                            Text(L(store.previewText)).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if let url = store.previewURL { Button(L("Vorschauprotokoll")) { NSWorkspace.shared.open(url) } }
                        }.padding(8)
                    }
                    if store.saved != nil && !store.running {
                        HStack(alignment: .top) {
                            Label(L("Gespeicherter Auftrag"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
                            Text(L("Ursprüngliches Ziellaufwerk verbinden und Auftrag fortsetzen. Beim Verwerfen bleiben Teilkopien erhalten.")).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button(L("Auftrag verwerfen")) { store.discard() }
                        }.padding(12).background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let outcome = store.outcome, !store.running {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: outcome.icon).font(.title).foregroundStyle(outcome.color)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(L(outcome.title)).font(.headline).foregroundStyle(outcome.color)
                                Text(L(store.completionDetail)).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(outcome.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    }
                }.padding(.bottom, 4)
            }
            progressDock
        }
    }
    private var explorerArea: some View {
        VStack(alignment: .leading, spacing: 14) {
            HSplitView {
                explorerPane(title: L("Links"), tint: .blue, path: $explorer.leftPath, entries: explorer.leftEntries, selection: $explorer.leftSelection, sideLeft: true).frame(minWidth: 430)
                explorerPane(title: L("Rechts"), tint: .green, path: $explorer.rightPath, entries: explorer.rightEntries, selection: $explorer.rightSelection, sideLeft: false).frame(minWidth: 430)
            }
            HStack(spacing: 12) {
                explorerMetric(L("Ausgewählt"), value: "\(explorer.leftSelection.count + explorer.rightSelection.count)")
                explorerMetric(L("Übersprungen"), value: "\(explorer.skippedCount)")
                explorerMetric(L("Kopiert"), value: "\(explorer.copiedCount)")
                explorerMetric(L("Verbleibend"), value: "\(explorer.remainingCount)")
                explorerMetric(L("Fortschritt"), value: "\(Int(explorer.progress * 100)) %")
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(L(explorer.status), systemImage: explorer.busy ? "arrow.triangle.2.circlepath" : "checkmark.circle.fill")
                        .foregroundStyle(explorer.busy ? Color.blue : (explorer.failed ? Color.red : (explorer.status == "Kopiervorgang abgeschlossen" && explorer.pendingCopy == nil ? Color.green : Color.secondary)))
                    Spacer(minLength: 8)
                    if explorer.busy {
                        Text(explorer.currentItem).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .layoutPriority(-1)
                    }
                    if explorer.copyRunning {
                        Button { explorer.cancelCopy() } label: { Label(L(explorer.stoppingCopy ? "Halte an …" : "Anhalten"), systemImage: "stop.circle") }
                            .buttonStyle(.borderedProminent).tint(.orange).fixedSize().layoutPriority(1).disabled(explorer.stoppingCopy)
                    }
                    if !explorer.busy && !store.running && explorer.pendingCopy != nil {
                        if explorer.pendingCopy?.nasIdentity?.hasPrefix("smbfs:") == true { Button(L("NAS verbinden …")) { explorer.reconnectPendingNAS() } }
                        Button(L("Fortsetzen")) { explorer.resumeCopy() }.disabled(explorer.cleanupPending)
                        Button { explorer.cleanInterruptedCopy() } label: { Label(L("Aufräumen"), systemImage: "trash") }
                            .buttonStyle(.borderedProminent).tint(.orange)
                    }
                    if let log = explorer.copyLog, !explorer.busy { Button(L("Protokoll")) { NSWorkspace.shared.open(log) } }
                }
                ProgressView(value: explorer.progress)
                if explorer.copyTotal > 0 {
                    HStack {
                        Text(ByteCountFormatter.string(fromByteCount: explorer.copyBytes, countStyle: .file) + " / " + ByteCountFormatter.string(fromByteCount: explorer.copyTotal, countStyle: .file) + EN(" verarbeitet", " processed"))
                        Text(ByteCountFormatter.string(fromByteCount: explorer.copyVerifiedBytes, countStyle: .file) + EN(" neu kopiert", " newly copied"))
                        Spacer()
                        if explorer.copyRunning && explorer.copyRate > 0 { Text(ByteCountFormatter.string(fromByteCount: Int64(explorer.copyRate), countStyle: .file) + EN("/s (Schreibphase)", "/s (writing)")) }
                        if explorer.copyRunning, explorer.copiedCount > 0, explorer.remainingCount > 0, explorer.copyDuration > 0 {
                            let estimate = min(8640000.0, explorer.copyDuration / Double(explorer.copiedCount + explorer.skippedCount) * Double(explorer.remainingCount))
                            Text(EN("Rest ca. \(Int(estimate)) s", "Est. remaining: \(Int(estimate)) s"))
                        }
                        Text(EN("Dauer: \(Int(explorer.copyDuration)) s", "Duration: \(Int(explorer.copyDuration)) s"))
                    }.font(.caption).foregroundStyle(.secondary)
                }
                Text(L(explorer.info)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }
    private func explorerPathTab(_ path: String, active: Bool, tint: Color, open: @escaping () -> Void, close: @escaping () -> Void) -> some View {
        HStack(spacing: 7) {
            Button(action: open) {
                HStack(spacing: 5) {
                    Image(systemName: "folder.fill").font(.caption)
                    Text(path == "/" ? "Macintosh HD" : URL(fileURLWithPath: path).lastPathComponent)
                        .font(.caption.weight(active ? .semibold : .regular)).lineLimit(1)
                }.foregroundStyle(active ? tint : Color.primary)
            }.buttonStyle(.plain).fastHelp(path)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.secondary)
                    .padding(3).contentShape(Rectangle())
            }.buttonStyle(.plain).fastHelp(L("Tab schließen")).accessibilityLabel(L("Tab schließen"))
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(active ? tint.opacity(0.19) : Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(active ? tint.opacity(0.85) : Color.secondary.opacity(0.25), lineWidth: active ? 1.5 : 1))
    }
    private func addExplorerTab(loaded: String?, left: Bool) {
        let tabs = left ? explorer.leftTabs : explorer.rightTabs
        guard !explorer.busy, let loaded, tabs.count < 20 else { return }
        if !tabs.contains(where: { $0.path == loaded }) { explorer.addTab(path: loaded, left: left); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: loaded, isDirectory: true); panel.prompt = L("Tab öffnen")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if left { leftSearch = "" } else { rightSearch = "" }
        explorer.addTab(path: url.standardizedFileURL.path, left: left)
    }
    private func copyCurrentPath(_ path: String, left: Bool) {
        let token = UUID()
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(path, forType: .string) else { return }
        if left { leftCopiedPath = token } else { rightCopiedPath = token }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if left, leftCopiedPath == token { leftCopiedPath = nil }
            if !left, rightCopiedPath == token { rightCopiedPath = nil }
        }
    }
    private func explorerPane(title: String, tint: Color, path: Binding<String>, entries: [ExplorerEntry], selection: Binding<Set<String>>, sideLeft: Bool) -> some View {
        let tabs = sideLeft ? explorer.leftTabs : explorer.rightTabs
        let activeTab = sideLeft ? explorer.leftActiveTab : explorer.rightActiveTab
        let search = sideLeft ? $leftSearch : $rightSearch
        let grid = sideLeft ? $leftGrid : $rightGrid
        let inlinePreview = sideLeft ? $leftInlinePreview : $rightInlinePreview
        let thumbnails = sideLeft ? $leftThumbnails : $rightThumbnails
        let loaded = sideLeft ? explorer.leftLoaded : explorer.rightLoaded
        let sort = sideLeft ? $leftSort : $rightSort
        let sizeBinding = sideLeft ? $leftSizeWidth : $rightSizeWidth
        let addedBinding = sideLeft ? $leftAddedWidth : $rightAddedWidth
        let modifiedBinding = sideLeft ? $leftModifiedWidth : $rightModifiedWidth
        let sizeWidth = sizeBinding.wrappedValue
        let addedWidth = addedBinding.wrappedValue
        let modifiedWidth = modifiedBinding.wrappedValue
        let measured = sideLeft ? explorer.leftMeasured : explorer.rightMeasured
        let measuring = sideLeft ? explorer.leftMeasure != nil : explorer.rightMeasure != nil
        let selectedEntries = selection.wrappedValue.isEmpty ? [] : entries.filter { selection.wrappedValue.contains($0.url.path) }
        let selectedBytes = selectedEntries.compactMap { measured[$0.url.path] ?? $0.size }.reduce(Int64(0), +)
        let unknown = selectedEntries.filter { measured[$0.url.path] == nil && $0.size == nil }.count

        let visible = explorer.visibleEntries(left: sideLeft, query: search.wrappedValue, sort: sort.wrappedValue)
        return VStack(alignment: .leading, spacing: 0) {
            explorerHeader(title: title, tint: tint, left: sideLeft)
            if !tabs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tabs) { tab in
                            explorerPathTab(tab.path, active: activeTab == tab.id, tint: tint, open: {
                                search.wrappedValue = ""; explorer.activateTab(tab.id, left: sideLeft)
                            }, close: { explorer.closeTab(tab.id, left: sideLeft) })
                            .onDrag {
                                tabDragID = tab.id; tabDragLeft = sideLeft
                                let provider = NSItemProvider()
                                provider.registerDataRepresentation(forTypeIdentifier: tabDragType, visibility: .ownProcess) { completion in
                                    completion(Data(tab.id.uuidString.utf8), nil); return nil
                                }
                                return provider
                            }
                            .onDrop(of: [tabDragType], isTargeted: nil) { providers in
                                guard tabDragLeft == sideLeft, let source = tabDragID, source != tab.id,
                                      providers.contains(where: { $0.hasItemConformingToTypeIdentifier(tabDragType) }) else { return false }
                                explorer.reorderTab(source, before: tab.id, left: sideLeft); tabDragID = nil
                                return true
                            }
                        }
                        Button { addExplorerTab(loaded: loaded, left: sideLeft) } label: {
                            Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(tint).frame(width: 29, height: 25)
                                .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(tint.opacity(0.45), lineWidth: 1))
                        }.buttonStyle(.plain)
                            .disabled(loaded == nil || loaded != path.wrappedValue || tabs.count >= 20)
                            .accessibilityLabel(L("Neuer Tab")).fastHelp(L("Weiteren Tab öffnen"))
                    }.padding(.vertical, 2)
                }.padding(.horizontal, 12).padding(.top, 5)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 5) {
                    Button { search.wrappedValue = ""; explorer.home(left: sideLeft) } label: { Image(systemName: "house.fill").foregroundStyle(tint) }.fastHelp(EN("Downloads öffnen", "Open Downloads"))
                    Button { search.wrappedValue = ""; explorer.navigateHistory(left: sideLeft, forward: false) } label: { Image(systemName: "chevron.left").font(.headline).foregroundStyle(tint) }.disabled(!explorer.canBack(left: sideLeft)).fastHelp(L("Zurück im Verlauf"))
                    Button { search.wrappedValue = ""; explorer.navigateHistory(left: sideLeft, forward: true) } label: { Image(systemName: "chevron.right").font(.headline).foregroundStyle(tint) }.disabled(!explorer.canForward(left: sideLeft)).fastHelp(L("Vorwärts im Verlauf"))
                    Button { if let loaded { explorer.navigate(loaded, left: !sideLeft) } } label: { Image(systemName: "arrow.left.arrow.right") }.fastHelp(L("Pfad auf anderer Seite öffnen"))
                    Menu {
                        Button(L("Aktuellen Ordner merken / entfernen")) { if let loaded { explorer.favorite(loaded) } }
                        Button(L("Favoriten verwalten …")) { favoritesShown = true }
                        ForEach(explorer.favoriteGroups, id: \.self) { group in
                            Section(group == "Favoriten" ? L("Favoriten") : group) {
                                ForEach(explorer.favorites.filter { explorer.favoriteGroup($0) == group }, id: \.self) { f in Button(explorer.favoriteTitle(f)) { search.wrappedValue = ""; explorer.navigate(f, left: sideLeft) }.help(f) }
                            }
                        }
                    } label: { Image(systemName: "star") }.fastHelp(L("Favoriten"))
                    Button { search.wrappedValue = ""; explorer.navigate("/", left: sideLeft) } label: {
                        Text("HDD").font(.caption).foregroundStyle(tint)
                    }.fastHelp(L("Macintosh HD – Hauptlaufwerk")).accessibilityLabel("Macintosh HD")
                    Menu {
                        Section(L("Lokale Laufwerke")) {
                            ForEach(explorer.drives.filter { $0.local }) { d in Button { search.wrappedValue = ""; explorer.navigate(d.path, left: sideLeft) } label: { Label(d.name + " · " + d.path, systemImage: "internaldrive") } }
                        }
                        Section(L("Netzwerklaufwerke")) {
                            ForEach(explorer.drives.filter { !$0.local }) { d in Button { search.wrappedValue = ""; explorer.navigate(d.path, left: sideLeft) } label: { Label(d.name + (d.readable ? EN(" · lesbar", " · readable") : EN(" · nicht lesbar", " · unreadable")) + " · " + d.path, systemImage: "server.rack") } }
                        }
                        Divider()
                        Button(L("NAS verbinden …")) { explorer.connectNAS() }
                        Button(L("Laufwerke aktualisieren")) { explorer.refreshDrives() }
                        Button(L("/Volumes öffnen")) { search.wrappedValue = ""; explorer.navigate("/Volumes", left: sideLeft) }
                    } label: { Text(L("Laufwerke")).font(.caption).foregroundStyle(tint) }
                    .fastHelp(L("Verbundene Laufwerke – USB und NAS")).accessibilityLabel(L("Verbundene Laufwerke"))
                    Button { addExplorerTab(loaded: loaded, left: sideLeft) } label: {
                        Text(L("Neuer Tab")).font(.caption).foregroundStyle(tint)
                    }.tint(tint)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(tint.opacity(0.45), lineWidth: 1).allowsHitTesting(false))
                        .disabled(loaded == nil || loaded != path.wrappedValue || tabs.count >= 20)
                        .fastHelp(L("Neuen Tab öffnen"))
                    Menu { Button(L("NAS verbinden …")) { explorer.connectNAS() }; Divider(); Toggle(L("Letzte Pfade merken"), isOn: $explorer.rememberPaths); Toggle(L("Versteckte Dateien"), isOn: $explorer.showHidden); Toggle(L("Bildminiaturen in Symbolansicht"), isOn: thumbnails); Toggle(L("Kopier-Mitteilungen"), isOn: Binding(get: { store.notificationsEnabled }, set: { store.setNotifications($0) })); Button(L("Updateprüfung …")) { ReleaseCheck.prompt() }; Divider(); Button(L("Auswahl duplizieren (⌘D)")) { explorer.duplicate(left: sideLeft) }; Button(L("Mehrfach umbenennen (⌘⌥R)")) { explorer.batchRename(left: sideLeft) }; Button(L("Letzte Verschiebung / Umbenennung rückgängig (⌘Z)")) { explorer.undoLastMove() } } label: { Image(systemName: "ellipsis.circle") }.fastHelp(L("Weitere Optionen"))
                    TextField(L("Suchen"), text: search).textFieldStyle(.roundedBorder)
                    Button { advancedSearchLeft = sideLeft; advancedSearchShown = true } label: { Image(systemName: "magnifyingglass.circle") }.disabled(loaded != path.wrappedValue).fastHelp(L("Erweiterte Suche mit Unterordnern und Dateitypen"))
                }
                HStack(spacing: 5) {
                    TextField(L("Pfad"), text: path, onCommit: { explorer.refresh(sideLeft: sideLeft) })
                        .textFieldStyle(.roundedBorder).frame(minWidth: 75)
                    Button { explorer.choose(left: sideLeft) } label: { Image(systemName: "folder") }.fastHelp(L("Ordner auswählen …"))
                    Button {
                        if let loaded { copyCurrentPath(loaded, left: sideLeft) }
                    } label: {
                        Label(L((sideLeft ? leftCopiedPath : rightCopiedPath) == nil ? "Copy" : "Kopiert"), systemImage: (sideLeft ? leftCopiedPath : rightCopiedPath) == nil ? "doc.on.doc" : "checkmark")
                            .font(.caption).foregroundStyle(tint)
                    }.disabled(loaded == nil || loaded != path.wrappedValue).fastHelp(L("Aktuellen Verzeichnispfad kopieren"))
                    Button { inlinePreview.wrappedValue.toggle() } label: { Image(systemName: "eye").foregroundStyle(inlinePreview.wrappedValue ? tint : Color.secondary) }.fastHelp(L("Integrierte Vorschau ein-/ausblenden"))
                    Button { grid.wrappedValue.toggle() } label: { Image(systemName: grid.wrappedValue ? "list.bullet" : "square.grid.2x2") }.fastHelp(L("Listen- oder Symbolansicht"))
                    Button { beginFolder(left: sideLeft) } label: { Label(L("Neuer Ordner"), systemImage: "folder.badge.plus") }.disabled(loaded != path.wrappedValue || store.running).fastHelp(L("Ordner im aktuellen Verzeichnis erstellen"))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        let components = URL(fileURLWithPath: path.wrappedValue).pathComponents
                        ForEach(Array(components.indices), id: \.self) { i in
                            if i > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary) }
                            Button(components[i]) {
                                path.wrappedValue = NSString.path(withComponents: Array(components.prefix(i+1)))
                                explorer.refresh(sideLeft: sideLeft)
                            }.buttonStyle(.plain)
                        }
                    }.font(.caption)
                }
                if folderDraftLeft == sideLeft, folderDraftPath == path.wrappedValue, loaded == path.wrappedValue {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill").foregroundStyle(tint)
                        TextField(L("Ordnername"), text: $folderDraftName)
                            .textFieldStyle(.roundedBorder).focused($folderDraftFocused)
                            .onSubmit { finishFolder() }
                            .onExitCommand { folderDraftPath = nil }
                        Button { finishFolder() } label: { Image(systemName: "checkmark.circle.fill").foregroundStyle(tint) }.help(L("Ordner erstellen"))
                        Button { folderDraftPath = nil } label: { Image(systemName: "xmark.circle") }.help(L("Abbrechen"))
                    }.padding(6).background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }
                if grid.wrappedValue {
                    ScrollView { LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))]) {
                        ForEach(visible, id: \.url.path) { entry in
                            VStack(spacing: 5) {
                                if thumbnails.wrappedValue { ExplorerThumbnail(entry: entry, enabled: true).frame(width: 48, height: 48) }
                                else { Image(nsImage: ExplorerIcons.shared.icon(entry)).resizable().frame(width: 32, height: 32) }
                                if isRenaming(entry, left: sideLeft) { renameField() } else { Text(entry.name).font(.caption).lineLimit(2) }
                                if selection.wrappedValue.contains(entry.url.path) && !isRenaming(entry, left: sideLeft) {
                                    Button { activeLeft = sideLeft; explorer.trash(selection.wrappedValue.contains(entry.url.path) ? selection.wrappedValue : [entry.url.path], left: sideLeft) } label: {
                                        Image(systemName: "trash.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.red)
                                            .frame(width: 30, height: 28).background(Color.red.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                                    }.buttonStyle(.borderless).disabled(store.running || loaded != path.wrappedValue).help(L("Alle ausgewählten Einträge in den Papierkorb verschieben"))
                                }
                            }.frame(maxWidth: .infinity, minHeight: 76)
                            .background(selection.wrappedValue.contains(entry.url.path) ? (activeLeft == sideLeft ? tint : Color.secondary).opacity(0.20) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                            .onDrag { isRenaming(entry, left: sideLeft) ? NSItemProvider() : dragProvider(entry, left: sideLeft) }
                            .onTapGesture(count: 2) { activeLeft = sideLeft; explorer.open(entry, left: sideLeft) }
                            .contextMenu { Button(L("Öffnen")) { explorer.open(entry, left: sideLeft) }; Button(L("Umbenennen")) { beginRename(entry, left: sideLeft) }.disabled(store.running || loaded != path.wrappedValue); Button(L("Pfad kopieren")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.url.path, forType: .string) }; Button(L("Vorschau")) { preview.open(entry.url, among: visible.map { $0.url }, left: sideLeft) }; Button(L("Informationen")) { let a = NSAlert(); a.messageText = entry.name; a.informativeText = entry.url.path + EN("\nGröße: ", "\nSize: ") + entry.sizeText + EN("\nGeändert: ", "\nModified: ") + entry.modifiedText; a.runModal() }; Button(L("Im Finder zeigen")) { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }; Divider(); Button(L("In Papierkorb verschieben"), role: .destructive) { explorer.trash(selection.wrappedValue.contains(entry.url.path) ? selection.wrappedValue : [entry.url.path], left: sideLeft) }.disabled(store.running || loaded != path.wrappedValue) }
                            .onTapGesture { activeLeft = sideLeft; if NSEvent.modifierFlags.contains(.command) { if selection.wrappedValue.contains(entry.url.path) { selection.wrappedValue.remove(entry.url.path) } else { selection.wrappedValue.insert(entry.url.path) } } else { selection.wrappedValue = [entry.url.path] } }
                        }
                    } }
                } else {
                HStack(spacing: 10) {
                    sortHeader(.name, sort: sort, tint: tint).frame(maxWidth: .infinity, alignment: .leading)
                    sortHeader(.size, sort: sort, tint: tint).frame(width: sizeWidth, alignment: .trailing).overlay(alignment: .leading) { ExplorerResizeHandle(width: sizeBinding, maximum: max(48, min(170, 340 - addedWidth - modifiedWidth))) }
                    sortHeader(.added, sort: sort, tint: tint).frame(width: addedWidth, alignment: .leading).overlay(alignment: .leading) { ExplorerResizeHandle(width: addedBinding, maximum: max(48, min(170, 340 - sizeWidth - modifiedWidth))) }
                    sortHeader(.modified, sort: sort, tint: tint).frame(width: modifiedWidth, alignment: .leading).overlay(alignment: .leading) { ExplorerResizeHandle(width: modifiedBinding, maximum: max(48, min(170, 340 - sizeWidth - addedWidth))) }
                }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 10)
                List(selection: selection) {
                    ForEach(IndexedExplorerEntries(visible), id: \.element.url.path) { index, entry in
                        HStack(spacing: 10) {
                            Image(nsImage: ExplorerIcons.shared.icon(entry)).resizable().frame(width: 18, height: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                if isRenaming(entry, left: sideLeft) { renameField() } else { Text(entry.name).lineLimit(1) }
                                Text(entry.modifiedText).font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(entry.sizeText).font(.caption).foregroundStyle(.secondary).frame(width: sizeWidth, alignment: .trailing)
                            Text(entry.addedText).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: addedWidth, alignment: .leading).help(entry.addedText)
                            Text(entry.modifiedText).font(.caption).lineLimit(1).frame(width: modifiedWidth, alignment: .leading)
                        }
                        .overlay(alignment: .center) {
                            if selection.wrappedValue.contains(entry.url.path) && !isRenaming(entry, left: sideLeft) {
                                Button { activeLeft = sideLeft; explorer.trash(selection.wrappedValue.contains(entry.url.path) ? selection.wrappedValue : [entry.url.path], left: sideLeft) } label: {
                                    Image(systemName: "trash.fill").font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(Color.red.opacity(0.85))
                                        .frame(width: 30, height: 26)
                                        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                                }.buttonStyle(.borderless).disabled(store.running || loaded != path.wrappedValue)
                                    .help(L("Alle ausgewählten Einträge in den Papierkorb verschieben"))
                                    .accessibilityLabel(L("Alle ausgewählten Einträge in den Papierkorb verschieben"))
                            }
                        }
                        .tag(entry.url.path)
                        .listRowBackground(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.035))
                        .contentShape(Rectangle())
                        .onDrag { isRenaming(entry, left: sideLeft) ? NSItemProvider() : dragProvider(entry, left: sideLeft) }
                            .onTapGesture(count: 2) { activeLeft = sideLeft; explorer.open(entry, left: sideLeft) }
                            .contextMenu { Button(L("Öffnen")) { explorer.open(entry, left: sideLeft) }; Button(L("Umbenennen")) { beginRename(entry, left: sideLeft) }.disabled(store.running || loaded != path.wrappedValue); Button(L("Pfad kopieren")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.url.path, forType: .string) }; Button(L("Vorschau")) { preview.open(entry.url, among: visible.map { $0.url }, left: sideLeft) }; Button(L("Informationen")) { let a = NSAlert(); a.messageText = entry.name; a.informativeText = entry.url.path + EN("\nGröße: ", "\nSize: ") + entry.sizeText + EN("\nGeändert: ", "\nModified: ") + entry.modifiedText; a.runModal() }; Button(L("Im Finder zeigen")) { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }; Divider(); Button(L("In Papierkorb verschieben"), role: .destructive) { explorer.trash(selection.wrappedValue.contains(entry.url.path) ? selection.wrappedValue : [entry.url.path], left: sideLeft) }.disabled(store.running || loaded != path.wrappedValue) }
                    }
                }
                .listStyle(.plain)
                .tint(activeLeft == sideLeft ? tint : Color.secondary)
                }
                if inlinePreview.wrappedValue {
                    if loaded == path.wrappedValue, selectedEntries.count == 1, let entry = selectedEntries.first, !entry.isDirectory {
                        InlineFilePreview(url: entry.url).frame(height: 180).clipShape(RoundedRectangle(cornerRadius: 8))
                    } else { Text(L("Eine Datei für die Vorschau auswählen")).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 40) }
                }
                HStack(spacing: 8) {
                    if measuring || (sideLeft ? explorer.leftMeasureStatus : explorer.rightMeasureStatus).hasPrefix("Berechnung vorbereitet") {
                        ProgressView().controlSize(.small)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("Gesamtgröße der Auswahl")).font(.caption).foregroundStyle(.secondary)
                        Text(L(sideLeft ? explorer.leftMeasureStatus : explorer.rightMeasureStatus))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(selection.wrappedValue.isEmpty ? "—" : ByteCountFormatter.string(fromByteCount: selectedBytes, countStyle: .file))
                            .font(.title3.bold().monospacedDigit()).foregroundStyle(tint)
                        if unknown > 0 { Text(EN("\(unknown) Größen unbekannt · Teilsumme", "\(unknown) unknown sizes · subtotal")).font(.caption2).foregroundStyle(.secondary) }
                    }
                }.padding(9).background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                if let used = sideLeft ? explorer.leftUsed : explorer.rightUsed { ProgressView(value: used).tint(tint).help(L("Belegter Speicherplatz")) }
                Text(L(sideLeft ? explorer.leftSpace : explorer.rightSpace)).font(.caption).foregroundStyle(.secondary)
                Text(EN("\(selection.wrappedValue.count) ausgewählt · \(visible.count) sichtbar", "\(selection.wrappedValue.count) selected · \(visible.count) visible")).font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
        }
        .onDrop(of: [internalDragType], isTargeted: nil) { providers in acceptDrag(providers, left: sideLeft) }
        .onAppear { explorer.autoMeasure(left: sideLeft) }
        .onChange(of: selection.wrappedValue) { _ in explorer.autoMeasure(left: sideLeft) }
        .onDisappear { explorer.stopMeasurement(left: sideLeft) }
        .simultaneousGesture(TapGesture().onEnded { activeLeft = sideLeft })
        .disabled(explorer.busy)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(tint.opacity(activeLeft == sideLeft ? 0.65 : 0), lineWidth: 2).allowsHitTesting(false) }
    }
    private func sortHeader(_ column: ExplorerSortColumn, sort: Binding<ExplorerSort>, tint: Color) -> some View {
        let active = sort.wrappedValue.column == column
        return Button {
            var next = sort.wrappedValue
            next.select(column)
            sort.wrappedValue = next
        } label: {
            HStack(spacing: 4) {
                Text(L(column.rawValue)).lineLimit(1)
                Image(systemName: active ? (sort.wrappedValue.ascending ? "chevron.up" : "chevron.down") : "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(active ? tint : Color.secondary)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(EN("Nach \(column.rawValue) sortieren – erneut klicken für umgekehrte Reihenfolge", "Sort by \(L(column.rawValue)) – click again to reverse"))
        .accessibilityValue(L(active ? (sort.wrappedValue.ascending ? "Aufsteigend" : "Absteigend") : "Nicht ausgewählt"))
    }
    private func explorerHeader(title: String, tint: Color, left: Bool) -> some View {
        HStack(spacing: 10) {
            if !left { explorerCopyButton(left: false, tint: tint); Spacer(minLength: 4) }
            Label(title, systemImage: left ? "folder.fill" : "externaldrive.fill")
                .font(.title3.bold()).foregroundStyle(tint)
            if left { Spacer(minLength: 4); explorerCopyButton(left: true, tint: tint) }
        }
        .padding(12)
        .background(tint.opacity(0.13))
    }
    private func explorerCopyButton(left: Bool, tint: Color) -> some View {
        Button { explorer.copySelected(fromLeft: left) } label: {
            Label(L("Kopieren"), systemImage: left ? "arrow.right" : "arrow.left")
                .font(.headline).padding(.horizontal, 6).padding(.vertical, 3)
        }
        .buttonStyle(.borderedProminent).tint(tint)
        .disabled(explorer.busy || explorer.pendingCopy != nil || store.running || (left ? explorer.leftSelection.isEmpty : explorer.rightSelection.isEmpty) || explorer.leftLoaded != explorer.leftPath || explorer.rightLoaded != explorer.rightPath)
        .help(L(left ? "Auswahl von links nach rechts kopieren" : "Auswahl von rechts nach links kopieren"))
    }
    private var sourcesPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader(L("Quellen"), icon: "folder.fill", tint: .blue)
            if store.sources.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        pasteTarget = false; targetSelected = false; store.pick(true)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill").foregroundStyle(Color.orange).font(.title2)
                            Text(L("Keine Quelle ausgewählt")).font(.headline)
                            Spacer(minLength: 0)
                            Image(systemName: "plus.circle.fill").font(.system(size: 25, weight: .semibold)).foregroundStyle(Color.blue)
                        }.padding(12).background(Color.blue.opacity(0.16), in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(locked).help(L("Quellordner auswählen"))
                    Text(L("Ordner auswählen oder hier klicken und ⌘V / Strg+V drücken.")).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }.padding(12).frame(height: 230).contentShape(Rectangle()).onTapGesture { pasteTarget = false; targetSelected = false }
            } else {
                VStack(spacing: 0) {
                    List(store.sources, id: \.self, selection: $store.selection) { path in
                        HStack(spacing: 9) {
                            Image(systemName: "folder.fill").foregroundStyle(Color.orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(URL(fileURLWithPath: path).lastPathComponent).font(.headline).lineLimit(1)
                                Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                            if store.selection.contains(path) && !locked {
                                Button {
                                    store.sources.removeAll { $0 == path }; store.selection.remove(path)
                                } label: { Image(systemName: "trash").foregroundStyle(Color.red) }
                                .buttonStyle(.borderless).help(L("Nur diesen Eintrag aus dem Auftrag entfernen"))
                                .accessibilityLabel(L("Quelle aus Auftrag entfernen"))
                            }
                        }.tag(path).help(path)
                    }.listStyle(.plain).simultaneousGesture(TapGesture().onEnded { pasteTarget = false; targetSelected = false }).disabled(locked)
                    Button {
                        pasteTarget = false; targetSelected = false; store.pick(true)
                    } label: {
                        Label { Text(L("Weitere Quelle hinzufügen")).font(.headline) } icon: { Image(systemName: "plus.circle.fill").font(.system(size: 25, weight: .semibold)) }.foregroundStyle(Color.blue).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            .background(Color.blue.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain).disabled(locked)
                }.frame(height: 230)
            }
            Divider()
            HStack { Text(EN("\(store.sources.count) Ordner", "\(store.sources.count) folders")); Spacer(); Text(pasteTarget ? EN("⌘V / Strg+V", "⌘V / Ctrl+V") : EN("⌘V / Strg+V · aktiv", "⌘V / Ctrl+V · active")) }.font(.caption).foregroundStyle(.secondary).padding(10)
        }.frame(maxWidth: .infinity).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)).clipShape(RoundedRectangle(cornerRadius: 14))
    }
    private var actions: some View {
        let ready = !store.sources.isEmpty && !store.target.isEmpty
        let tint = store.running ? Color.red : Color.blue
        return VStack(spacing: 8) {
            Button {
                if store.running { store.cancel() } else { store.start() }
            } label: {
                VStack(spacing: 8) {
                    ZStack {
                        Circle().fill(LinearGradient(colors: store.running ? [Color.red.opacity(0.9), Color.red] : [Color(red: 0.12, green: 0.70, blue: 1), Color(red: 0.02, green: 0.34, blue: 0.87)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 36, height: 36)
                            .shadow(color: tint.opacity(0.20), radius: 5, x: 0, y: 3)
                        Image(systemName: store.running ? "stop.fill" : "arrow.right")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.white)
                    }
                    Text(L(store.running ? "Stop" : (store.saved == nil ? "Copy" : "Fortsetzen")))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(tint)
                }
                .frame(width: 56, height: 74)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!store.running && !ready)
            .keyboardShortcut(store.running ? .cancelAction : .defaultAction)
            .help(L(store.running ? "Kopiervorgang abbrechen" : (store.saved == nil ? "Kopiervorgang starten" : "Gespeicherten Auftrag fortsetzen")))
        }
        .frame(width: 58, height: 274)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L(store.running ? "Stop – Kopiervorgang abbrechen" : "Copy – Kopiervorgang von Quelle zu Ziel starten"))
    }
    private var targetPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader(L("Ziel"), icon: "externaldrive.fill", tint: .green)
            VStack(alignment: .leading, spacing: 12) {
                if store.target.isEmpty {
                    Button {
                        pasteTarget = true; store.selection.removeAll(); store.pick(false); targetSelected = false
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill").foregroundStyle(Color.orange).font(.title2)
                            Text(L("Kein Ziel ausgewählt")).font(.headline)
                            Spacer(minLength: 0)
                            Image(systemName: "plus.circle.fill").font(.system(size: 25, weight: .semibold)).foregroundStyle(Color.green)
                        }.padding(12).background(Color.green.opacity(0.16), in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(locked).help(L("Zielordner auswählen"))
                } else {
                    HStack(spacing: 10) {
                        Button {
                            pasteTarget = true; store.selection.removeAll(); targetSelected = true
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "folder.fill").foregroundStyle(Color.orange).font(.title2)
                                Text(store.target).lineLimit(3).truncationMode(.middle).help(store.target)
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if targetSelected && !locked {
                            Button { store.clearTarget(); targetSelected = false } label: { Image(systemName: "trash").foregroundStyle(Color.red) }
                                .buttonStyle(.borderless).help(L("Ziel aus Auftrag entfernen")).accessibilityLabel(L("Ziel aus Auftrag entfernen"))
                        }
                    }.padding(10).background(Color.green.opacity(targetSelected ? 0.25 : 0.08), in: RoundedRectangle(cornerRadius: 10))
                    Button {
                        pasteTarget = true; store.selection.removeAll(); store.pick(false); targetSelected = false
                    } label: {
                        Label { Text(L("Ziel ändern")).font(.headline) } icon: { Image(systemName: "folder.fill").font(.system(size: 23, weight: .semibold)) }.foregroundStyle(Color.green)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            .background(Color.green.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain).disabled(locked).help(L("Anderen Zielordner auswählen"))
                }
                Text(L("Hier klicken und ⌘V oder Strg+V drücken. NAS zuerst im Finder verbinden.")).font(.caption).foregroundStyle(.secondary)
                    .onTapGesture { pasteTarget = true; store.selection.removeAll(); targetSelected = !store.target.isEmpty }
                Spacer(minLength: 0)
                if let free = store.progress.free, store.running { Text(ByteCountFormatter.string(fromByteCount: free, countStyle: .file) + EN(" frei", " free")).font(.caption).foregroundStyle(.secondary) }
            }.padding(12).frame(height: 230).contentShape(Rectangle()).onTapGesture { pasteTarget = true; store.selection.removeAll(); targetSelected = !store.target.isEmpty }
            Divider()
            Text(store.target.isEmpty ? EN("0 Zielordner", "0 destination folders") : EN("1 Zielordner", "1 destination folder")).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }.frame(maxWidth: .infinity).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)).clipShape(RoundedRectangle(cornerRadius: 14))
    }
    private var progressDock: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(L(store.running ? store.progress.message : store.status), systemImage: statusIcon).foregroundStyle(color).lineLimit(1).help(L(store.status))
                Spacer()
                if store.running && !analyzing && store.progress.total > 0 { Text("\(Int(fraction * 100)) %").font(.headline.monospacedDigit()) }
                if store.running { Button(L(store.paused ? "Fortsetzen" : "Pause")) { store.togglePause() } }
                Button(L(details ? "Weniger" : "Details")) { details.toggle() }
                if let url = store.logURL, !store.running { Button(L("Protokoll")) { NSWorkspace.shared.open(url) } }
            }
            if !locked { TextField(L("Ausschlussfilter (z. B. .DS_Store, *.tmp)"), text: $store.filters).textFieldStyle(.roundedBorder) }
            if store.running {
                if analyzing || store.progress.total == 0 { ProgressView() } else { ProgressView(value: fraction) }
                Text(store.progress.current.isEmpty ? L(store.progress.message) : store.progress.current).font(.caption).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(store.progress.current)
                if !store.progress.nasStatus.isEmpty { Text(L(store.progress.nasStatus)).font(.caption).foregroundStyle(.secondary) }
            }
            if details && store.running && !analyzing {
                HStack(spacing: 10) {
                    metric(L("Bearbeitet"), value: "\(store.progress.done)")
                    metric(L("Verbleibend"), value: "\(max(0, store.progress.count - store.progress.done))")
                    metric(L("Daten bearbeitet"), value: ByteCountFormatter.string(fromByteCount: store.progress.bytes, countStyle: .file))
                    if store.progress.speed > 0 { metric(L("Restzeit (ca.)"), value: "\(Int(min(999999, Double(max(0, store.progress.total - store.progress.bytes)) / store.progress.speed / 60))) min") }
                    metric(L("Übertragung"), value: ByteCountFormatter.string(fromByteCount: Int64(max(0, store.progress.speed)), countStyle: .file) + "/s")
                }
            }
        }.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
    private func panelHeader(_ title: String, icon: String, tint: Color) -> some View {
        Label(title, systemImage: icon).font(.title3.bold()).foregroundStyle(tint).frame(maxWidth: .infinity, alignment: .leading).padding(12).background(tint.opacity(0.13))
    }
    private func actionLabel(_ title: String, icon: String) -> some View { Label(title, systemImage: icon).frame(maxWidth: .infinity).padding(.vertical, 4) }
    private func feature(_ title: String, icon: String, tint: Color) -> some View {
        Label(title, systemImage: icon).font(.caption.weight(.medium)).foregroundStyle(tint).frame(maxWidth: .infinity).padding(10).background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }
    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(title).font(.caption).foregroundStyle(.secondary); Text(value).font(.headline.monospacedDigit()) }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
    private func explorerMetric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(title).font(.caption).foregroundStyle(.secondary); Text(value).font(.headline.monospacedDigit()) }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}
@main @MainActor struct FileDuoApp: App {
    @StateObject private var store = LightStore()
    var body: some Scene { WindowGroup("FileDuo") { LightView(store: store) } }
}
