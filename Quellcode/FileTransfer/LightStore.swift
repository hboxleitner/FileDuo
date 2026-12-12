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
    var canStartWork: () -> Bool = { false }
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
        let panelLease = SuiteOperationLease.acquire(); defer { withExtendedLifetime(panelLease) {} }
        guard waiting.count < 50 else { status = "Maximal 50 vorgemerkte Aufträge"; return }
        let source = NSOpenPanel(); source.canChooseDirectories = true; source.canChooseFiles = false; source.allowsMultipleSelection = true; source.canCreateDirectories = panelLease != nil; source.prompt = L("Quellen übernehmen")
        guard source.runModal() == .OK, !source.urls.isEmpty else { return }
        let destination = NSOpenPanel(); destination.canChooseDirectories = true; destination.canChooseFiles = false; destination.canCreateDirectories = panelLease != nil; destination.prompt = L("Ziel übernehmen")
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
        guard canStartWork(), !running, saved == nil, !previewRunning, !sources.isEmpty, !target.isEmpty else { return }
        guard let current = mountIdentity(target), identity == nil || current == identity else { previewText = "Ziel nicht verbunden oder geändert"; return }
        var mounts: [String: String] = [:]
        for path in sources { guard let m = mountIdentity(path), !path.hasPrefix("/Volumes/") || m != mountIdentity("/") else { previewText = "Quelle nicht verbunden: " + path; return }; mounts[path] = m }
        var job = Job(); job.sources = sources; job.target = target; job.nasIdentity = current; job.sourceMounts = mounts; job.filters = filters
        guard let lease = SuiteOperationLease.acquire() else { previewText = EN("Anderer Auftrag aktiv oder Auftragssperre nicht verfügbar.", "Another job is active or the operation lock is unavailable."); return }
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
            DispatchQueue.main.async { defer { withExtendedLifetime(lease) {} }; guard let self, self.previewControl === control else { return }; self.previewControl = nil; self.previewRunning = false; self.previewText = result; if FileManager.default.fileExists(atPath: url.path) { self.previewURL = url } }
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
        let panelLease = SuiteOperationLease.acquire(); defer { withExtendedLifetime(panelLease) {} }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = source; panel.canCreateDirectories = panelLease != nil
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
        guard canStartWork(), !running, !previewRunning, let lease = SuiteOperationLease.acquire() else { return }; defer { withExtendedLifetime(lease) {} }
        do { if FileManager.default.fileExists(atPath: checkpoint.path) { try FileManager.default.removeItem(at: checkpoint) }; saved = nil; status = "Auftrag verworfen. Teilkopien bleiben erhalten." }
        catch { status = error.localizedDescription }
    }
    func start() {
        guard canStartWork(), !running, !previewRunning, !sources.isEmpty, !target.isEmpty else { return }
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
        guard let lease = SuiteOperationLease.acquire() else { status = EN("Anderer Auftrag aktiv oder Auftragssperre nicht verfügbar.", "Another job is active or the operation lock is unavailable."); return }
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
            DispatchQueue.main.async { defer { withExtendedLifetime(lease) {} }; if let p = mailbox.take() { self?.progress = p }; self?.finish(result, success: success, cancelled: control.stopped) }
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


