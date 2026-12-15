import SwiftUI
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import Combine
import Darwin
import UniformTypeIdentifiers
import UserNotifications

// Host-specific presentation and storage; standalone CardCopy keeps its original locations.
private let cardCopyHost = CardCopyHostConfiguration(bundleIdentifier: Bundle.main.bundleIdentifier)
private var cardCopyEmbedded: Bool { cardCopyHost.embedded }
private let cardCopyDefaults: UserDefaults = {
    if let suite = cardCopyHost.preferencesSuite, let defaults = UserDefaults(suiteName: suite) { return defaults }
    return .standard
}()
private func cardCopyKey(_ key: String) -> String { cardCopyHost.preferenceKey(key) }
private var cardCopySupportName: String { cardCopyHost.supportName }
func L(_ de: String, _ en: String) -> String {
    cardCopyHost.german(hostLanguage: UserDefaults.standard.string(forKey: "FolderPilot.Language"), systemLanguage: Locale.preferredLanguages.first) ? de : en
}

func automaticAlternative(_ target: URL) -> URL {
    target.deletingLastPathComponent().appendingPathComponent(target.lastPathComponent + "_II", isDirectory: true).standardizedFileURL
}

struct ResumeManifest: Codable, Equatable { var sources: [String]; var target: String; var alternative: String?; var finished = false; var inventory: [String]? = nil }
struct Receipt: Codable { let source: String; let relative: String; let destination: String; let alternate: Bool; let digest: String }

struct LateCollision: Error {}
private struct PendingDirectCopy: Codable { let destination: String; let source: String; let digest: String }
struct CopyFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
final class StopFlag: @unchecked Sendable {
    private let lock = NSCondition(); private var stopped = false; private var paused = false
    func stop() { lock.lock(); stopped = true; lock.broadcast(); lock.unlock() }
    func pause(_ value: Bool) { lock.lock(); paused = value; lock.broadcast(); lock.unlock() }
    func check() throws { lock.lock(); defer { lock.unlock() }; while paused && !stopped { lock.wait() }; if stopped { throw CancellationError() } }

}
struct Profile: Codable, Identifiable { var id = UUID(); var name: String; var sources: [String]; var target: String }
struct HistoryItem: Codable, Identifiable { var id = UUID(); var date = Date(); var bytes: Int64; var status: String; var log: String; var csv: String }
// Each managed report consists of a TXT and CSV with the same UUID.
struct ReportStore {
    static func folder() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent(cardCopySupportName, isDirectory: true).appendingPathComponent("Protokolle", isDirectory: true)
    }
    static func groups(_ folder: URL) throws -> [[URL]] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [] }
        guard folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path else { throw CopyFailure("Unsafe report directory") }
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]).filter { u in
            let v = try u.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            let stem = u.deletingPathExtension().lastPathComponent
            return v.isRegularFile == true && v.isSymbolicLink != true && ["txt", "csv"].contains(u.pathExtension) && stem.hasPrefix("CardCopy-") && UUID(uuidString: String(stem.dropFirst(9))) != nil
        }
        func date(_ urls: [URL]) -> Date { urls.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max() ?? .distantPast }
        return Dictionary(grouping: files, by: { $0.deletingPathExtension().lastPathComponent }).values.sorted { date($0) > date($1) }
    }
    static func remove(_ group: [URL]) throws { for u in group { try FileManager.default.removeItem(at: u) } }
    static func trim(_ folder: URL, keep: Int = 5) throws { for group in try groups(folder).dropFirst(keep) { try remove(group) } }
}
struct HashHint: Codable { var size: Int64; var modified: Date; var inode: UInt64; var device: UInt64; var digest: String }
func loadLocal<T: Decodable>(_ type: T.Type, _ key: String, fallback: T) -> T { guard let data = cardCopyDefaults.data(forKey: cardCopyKey(key)), let value = try? JSONDecoder().decode(type, from: data) else { return fallback }; return value }
func saveLocal<T: Encodable>(_ value: T, _ key: String) { if let data = try? JSONEncoder().encode(value) { cardCopyDefaults.set(data, forKey: cardCopyKey(key)) } }
struct Entry { let url: URL; let relative: String; let size: Int64; let directory: Bool; let source: URL }
struct Job { let entry: Entry; let output: URL; let root: URL; let alternate: Bool; let kind: String }
struct Snapshot {
    var plannedDuplicateI = 0; var plannedDuplicateII = 0; var analysis = ""; var sourceFraction = 0.0; var sourceLabel = "–"; var fraction = 0.0; var status = L("Bereit", "Ready"); var speed = "–"; var eta = "–"
    var systemSkipped = 0; var existingII = 0; var existingI = 0; var completionNotice: String? = nil; var resumed = 0; var primary = 0; var alternate = 0; var verified = 0; var identical = 0; var errors = 0
}


enum WorkspacePage: CaseIterable, Hashable {
    case copy, sources, profiles, history, reports, settings
    var label: String { switch self { case .copy: return L("Kopieren", "Copy"); case .sources: return L("Quellen & Ziele", "Sources & destinations"); case .profiles: return L("Profile", "Profiles"); case .history: return L("Historie", "History"); case .reports: return L("Berichte", "Reports"); case .settings: return L("Einstellungen", "Settings") } }
    var icon: String { switch self { case .copy: return "arrow.left.arrow.right"; case .sources: return "sdcard"; case .profiles: return "square.stack"; case .history: return "clock.arrow.circlepath"; case .reports: return "doc.text"; case .settings: return "gearshape" } }
    var subtitle: String { switch self { case .copy: return L("Dateien sicher importieren", "Import files safely"); case .sources: return L("Speichermedien und Ordner verwalten", "Manage drives and folders"); case .profiles: return L("Arbeitsabläufe speichern", "Save workflows"); case .history: return L("Vergangene Kopieraufträge", "Previous copy jobs"); case .reports: return L("Protokolle und CSV-Dateien", "Logs and CSV files"); case .settings: return L("Darstellung und Sicherheit", "Appearance and safety") } }
}

// SDK and runtime guards: older SDKs build the classic interface.
private var nativeGlassAvailable: Bool {
#if CARD_COPY_GLASS
    if #available(macOS 26.0, *) { return true }
#endif
    return false
}

private extension View {
    @ViewBuilder func cardCopyGlassSurface(_ enabled: Bool, radius: CGFloat = 20) -> some View {
#if CARD_COPY_GLASS
        if #available(macOS 26.0, *), enabled {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius))
        }
#else
        self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius))
#endif
    }
    @ViewBuilder func cardCopyAction(_ enabled: Bool, prominent: Bool = false) -> some View {
#if CARD_COPY_GLASS
        if #available(macOS 26.0, *), enabled {
            if prominent { self.buttonStyle(.glassProminent) }
            else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) }
            else { self.buttonStyle(.bordered) }
        }
#else
        if prominent { self.buttonStyle(.borderedProminent) }
        else { self.buttonStyle(.bordered) }
#endif
    }
}

struct ContentView: View {
    @State private var paused = false
    @State private var profiles = loadLocal([Profile].self, "profiles5", fallback: [])
    @AppStorage(cardCopyKey("alwaysCreateII63"), store: cardCopyDefaults) private var alwaysCreateII = true
    @State private var deleteReport: HistoryItem? = nil
    @State private var confirmDelete = false
    @State private var history = loadLocal([HistoryItem].self, "history5", fallback: [])
    @State private var profileName = ""
    @State private var page: WorkspacePage = .copy
    @AppStorage(cardCopyKey("appearance6"), store: cardCopyDefaults) private var appearance = "system"
    @AppStorage(cardCopyKey("nativeGlass61"), store: cardCopyDefaults) private var preferGlass = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var useGlass: Bool { preferGlass && nativeGlassAvailable && !reduceTransparency }
    @State private var csvURL: URL? = nil
    @State private var sources: [URL] = ContentView.savedSources()
    @State private var target: URL? = ContentView.saved("target")
    @State private var completionNotice = ""
    @State private var showCompletion = false
    @State private var volumes: [URL] = []
    @State private var volumeRefreshID = UUID()
    @State private var standaloneForeignBusy = false
    @Binding var busy: Bool
    let hostLanguage: String?
    @Environment(\.locale) private var originalLocale
    let hostVisible: Bool
    let startAllowed: Bool
    let onStatus: (CardCopyJobStatus) -> Void
    init(busy: Binding<Bool>, hostLanguage: String?, hostVisible: Bool = true, startAllowed: Bool = true, onStatus: @escaping (CardCopyJobStatus) -> Void = { _ in }) {
        self._busy = busy; self.hostLanguage = hostLanguage; self.hostVisible = hostVisible; self.startAllowed = startAllowed; self.onStatus = onStatus
    }
    private func checkStandaloneLock() {
        guard !cardCopyEmbedded else { return }
        guard !busy else { if standaloneForeignBusy { standaloneForeignBusy = false }; return }
        let lease = SuiteOperationLease.acquire()
        let locked = lease == nil
        if standaloneForeignBusy != locked { standaloneForeignBusy = locked }
        withExtendedLifetime(lease) {}
    }
    private func publishHostStatus() {
        onStatus(CardCopyJobStatus(fraction: stats.fraction, status: stats.status, speed: stats.speed, eta: stats.eta, paused: paused))
    }
    @AppStorage("FolderCopyLight.Appearance") private var hostAppearance = "Automatisch"
    private var effectiveAppearance: Binding<String> {
        if !cardCopyEmbedded { return $appearance }
        return Binding(get: { hostAppearance == "Hell" ? "light" : hostAppearance == "Dunkel" ? "dark" : "system" },
                       set: { hostAppearance = $0 == "light" ? "Hell" : $0 == "dark" ? "Dunkel" : "Automatisch" })
    }
    private var workspaceIcon: NSImage {
        if cardCopyEmbedded, let url = Bundle.main.url(forResource: "CardCopy", withExtension: "icns"), let icon = NSImage(contentsOf: url) { return icon }
        return NSApplication.shared.applicationIconImage
    }
    @State private var stats = Snapshot()
    @State private var stop: StopFlag? = nil
    @State private var logURL: URL? = nil
    static func saved(_ key: String) -> URL? { cardCopyDefaults.string(forKey: cardCopyKey(key)).map { URL(fileURLWithPath: $0, isDirectory: true) } }
    static func savedSources() -> [URL] {
        if let paths = cardCopyDefaults.stringArray(forKey: cardCopyKey("sources")) { return paths.map { URL(fileURLWithPath: $0, isDirectory: true) } }
        return saved("source").map { [$0] } ?? []
    }
    func saveSources() { cardCopyDefaults.set(sources.map { $0.path }, forKey: cardCopyKey("sources")) }
    func addSources(_ urls: [URL]) {
        for u in urls { let v = u.resolvingSymlinksInPath().standardizedFileURL; if !sources.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL.path == v.path }) { sources.append(v) } }
        saveSources()
    }
    func dropFolders(_ providers: [NSItemProvider], targetDrop: Bool) -> Bool {
        guard !busy else { return false }
        let selected = targetDrop ? Array(providers.prefix(1)) : providers
        for provider in selected where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                guard let url, url.isFileURL, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return }
                DispatchQueue.main.async { guard !busy else { return }; if targetDrop { target = url; remember("target", url) } else { addSources([url]) } }
            }
        }
        return !selected.isEmpty
    }
    func exportCSV(_ url: URL) {
        guard !busy, let lease = SuiteOperationLease.acquire() else { completionNotice = L("Anderer Auftrag aktiv oder Auftragssperre nicht verfügbar.", "Another job is active or the operation lock is unavailable."); showCompletion = true; return }
        defer { withExtendedLifetime(lease) {} }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "CardCopy-Report.csv"; panel.allowedContentTypes = [.commaSeparatedText]
        if panel.runModal() == .OK, let out = panel.url { do { try Data(contentsOf: url).write(to: out, options: .atomic) } catch { completionNotice = error.localizedDescription; showCompletion = true } }
    }
    func chooseSources() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true; p.canCreateDirectories = false; p.message = L("Eine oder mehrere Quellen auswählen", "Select one or more sources")
        if p.runModal() == .OK { addSources(p.urls) }
    }
    func remember(_ key: String, _ url: URL?) { cardCopyDefaults.set(url?.path, forKey: cardCopyKey(key)) }
    // Keep ContentView state and its worker alive, but do not build the inactive
    // embedded workspace. An opacity(0) tree still evaluates and lays out its views.
    var body: some View {
        ZStack {
            if hostVisible { workspace }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(cardCopyEmbedded ? nil : (appearance == "dark" ? .dark : appearance == "light" ? .light : nil))
        .environment(\.locale, hostLanguage.map { Locale(identifier: $0) } ?? originalLocale)
        .task {
            guard !cardCopyEmbedded else { return }
            while !Task.isCancelled {
                checkStandaloneLock()
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            }
        }
        .onChange(of: paused) { _ in publishHostStatus() }
        .alert(L("Kopierauftrag", "Copy job"), isPresented: Binding(get: { hostVisible && showCompletion }, set: { showCompletion = $0 })) { Button("OK", role: .cancel) {} } message: { Text(completionNotice) }
        .confirmationDialog(L("Protokolle löschen?", "Delete reports?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L("Löschen", "Delete"), role: .destructive) { manageReports(delete: true, item: deleteReport) }
            Button(L("Abbrechen", "Cancel"), role: .cancel) {}
        } message: { Text(L("Nur interne Protokolle und CSV-Berichte werden gelöscht. Fotos und Wiederaufnahmedaten bleiben erhalten.", "Only internal logs and CSV reports are deleted. Photos and resume data are retained.")) }
        .onAppear { if hostVisible { refresh() }; manageReports(); UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        .onChange(of: hostVisible) { visible in if visible { refresh() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in if hostVisible { refresh() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in if hostVisible { refresh() } }
    }
    private var workspace: some View {
        HStack(spacing: 0) {
            sidebar
            if !useGlass { Divider() }
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(page.label).font(.largeTitle.bold())
                        Text(page.subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(L("SHA-256 aktiv", "SHA-256 enabled"), systemImage: "checkmark.shield")
                        .font(.caption).foregroundStyle(.green)
                }.padding(24)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch page {
                        case .copy:
                            if useGlass {
                                ViewThatFits(in: .horizontal) {
                                    HStack(alignment: .top, spacing: 16) {
                                        panel { sourceControls }.frame(minWidth: 350)
                                        panel { destinationControls }.frame(minWidth: 300)
                                    }
                                    VStack(spacing: 16) { panel { sourceControls }; panel { destinationControls } }
                                }
                            } else {
                                panel { sourceControls }
                                panel { destinationControls }
                            }
                            panel { dashboard }
                        case .sources:
                            panel { sourceControls }
                            panel { destinationControls }
                        case .profiles: panel { profileControls }
                        case .history: historyView
                        case .reports: panel { reportView }
                        case .settings: panel { settingsView }
                        }
                    }.padding(24).frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    if busy || page == .copy { progressControls }
                    if busy || page == .copy { jobControls }
                    if standaloneForeignBusy && !busy {
                        Label(L("Anderer Auftrag aktiv oder Auftragssperre nicht verfügbar.", "Another job is active or the operation lock is unavailable."), systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Label(L("Lokal · Offline", "Local · Offline"), systemImage: "lock.shield")
                        Spacer(); Text("CardCopy 7.0")
                    }.font(.caption).foregroundStyle(.secondary)
                }.padding(16).cardCopyGlassSurface(useGlass)
                    .padding(useGlass ? 12 : 0)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            if useGlass {
                LinearGradient(colors: [Color.accentColor.opacity(0.13), Color(nsColor: .windowBackgroundColor), Color.accentColor.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(nsImage: workspaceIcon).resizable().frame(width: 38, height: 38)
                VStack(alignment: .leading) { Text("CardCopy").font(.headline); Text("Professional").font(.caption).foregroundStyle(.secondary) }
            }.padding(.bottom, 20)
            Text(L("ARBEITSBEREICH", "WORKSPACE")).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(WorkspacePage.allCases.filter { $0 != .settings }, id: \.self) { item in navigation(item) }
            Spacer()
            navigation(.settings)
            Label(L("Lokal · Offline", "Local · Offline"), systemImage: "lock.shield")
                .font(.caption).foregroundStyle(.secondary).padding(.top, 8)
        }.padding(14).frame(width: 180).frame(maxHeight: .infinity)
            .cardCopyGlassSurface(useGlass).padding(useGlass ? 10 : 0)
    }
    func navigation(_ item: WorkspacePage) -> some View {
        Button { page = item } label: {
            Label(item.label, systemImage: item.icon).font(.system(size: 13, weight: page == item ? .semibold : .regular))
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .foregroundColor(page == item ? .white : .primary)
                .background(page == item ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }
    func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.secondary.opacity(0.15)))
    }
    @ViewBuilder var sourceControls: some View {
            HStack {
                Text(L("Quellen (\(sources.count))", "Sources (\(sources.count))")).font(.headline); Spacer()
                Button(L("Hinzufügen …", "Add …"), action: chooseSources).disabled(busy)
                Button(L("Alle entfernen", "Remove all")) { sources.removeAll(); saveSources() }.disabled(busy || sources.isEmpty)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if sources.isEmpty { Text(L("Keine Quelle ausgewählt", "No source selected")).foregroundStyle(.secondary) }
                    ForEach(sources, id: \.path) { u in
                        HStack {
                            Image(systemName: "sdcard")
                            VStack(alignment: .leading) { Text(u.lastPathComponent).font(.headline); Text(u.path).font(.caption).lineLimit(1).truncationMode(.middle) }
                            Spacer()
                            if !FileManager.default.fileExists(atPath: u.path) { Text(L("Nicht erreichbar", "Unavailable")).foregroundStyle(.orange).font(.caption) }
                            Button { sources.removeAll { $0.path == u.path }; saveSources() } label: { Image(systemName: "minus.circle") }.disabled(busy)
                        }
                    }
                }.padding(8)
            }.frame(height: CGFloat(min(max(sources.count, 1), 5)) * 48 + 16).onDrop(of: [UTType.fileURL], isTargeted: nil) { dropFolders($0, targetDrop: false) }.overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            if !volumes.isEmpty {
                Menu(L("Wechseldatenträger hinzufügen", "Add removable drive")) {
                    ForEach(volumes, id: \.path) { u in Button(u.lastPathComponent) { addSources([u]) } }
                }.disabled(busy)
            }
            Label(L("Ordner hierher ziehen", "Drop folders here"), systemImage: "plus.circle").font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder var destinationControls: some View {
            selection(L("Ziel I", "Destination I"), target, "externaldrive") { if let u = choose() { target = u; remember("target", u) } }.onDrop(of: [UTType.fileURL], isTargeted: nil) { dropFolders($0, targetDrop: true) }
            HStack { Image(systemName: "folder").font(.title2).frame(width: 32); VStack(alignment: .leading) { Text(L("Ziel II – automatisch", "Destination II – automatic")).font(.headline); Text(target.map { automaticAlternative($0).path } ?? "–").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }; Spacer() }
            if let target {
                let alternate = automaticAlternative(target.resolvingSymlinksInPath())
                let values = try? alternate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let ready = values?.isDirectory == true && values?.isSymbolicLink != true
                Label(ready ? L("Ordner _II vorhanden", "_II folder exists") : (alwaysCreateII ? L("Ordner _II wird beim Start angelegt", "_II folder will be created on start") : L("Ordner _II noch nicht angelegt – bei Bedarf automatisch", "_II folder not created yet – automatic when needed")), systemImage: ready ? "folder.fill" : "folder.badge.plus").font(.caption).foregroundStyle(.secondary)
            }
            Toggle(L("Ordner _II immer anlegen", "Always create _II folder"), isOn: $alwaysCreateII).disabled(busy)
            Text(L("Identische Dateien in beiden Zielen werden übersprungen. Keine Datei wird überschrieben.", "Identical files in either destination are skipped. No files are overwritten.")).font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder var profileControls: some View {
            HStack {
                TextField(L("Profilname", "Profile name"), text: $profileName).frame(maxWidth: 160)
                Button(L("Profil speichern", "Save profile")) { if let target { profiles.removeAll { $0.name == profileName }; profiles.append(Profile(name: profileName, sources: sources.map { $0.path }, target: target.path)); saveLocal(profiles, "profiles5") } }.disabled(busy || target == nil || sources.isEmpty || profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Menu(L("Profile", "Profiles")) { ForEach(profiles) { p in Button(p.name) { sources = p.sources.map { URL(fileURLWithPath: $0) }; target = URL(fileURLWithPath: p.target); profileName = p.name; saveSources(); remember("target", target) }; Button(L("Löschen: ", "Delete: ") + p.name) { profiles.removeAll { $0.id == p.id }; saveLocal(profiles, "profiles5") } } }.disabled(busy)
                Spacer()
            }
            ForEach(profiles) { p in
                HStack {
                    VStack(alignment: .leading) { Text(p.name).font(.headline); Text(p.target).font(.caption).foregroundStyle(.secondary); Text(L("\(p.sources.count) Quellen", "\(p.sources.count) sources")).font(.caption) }
                    Spacer()
                    Button(L("Laden", "Load")) { sources = p.sources.map { URL(fileURLWithPath: $0) }; target = URL(fileURLWithPath: p.target); profileName = p.name; saveSources(); remember("target", target); page = .copy }.disabled(busy)
                }
            }
    }
    @ViewBuilder var jobControls: some View {
            HStack {
                Button(L("Alle \(sources.count) Quellen kopieren", "Copy all \(sources.count) sources")) { start(resume: false) }.cardCopyAction(useGlass, prominent: true).controlSize(.large).disabled(!startAllowed || standaloneForeignBusy || busy || sources.isEmpty || target == nil)
                Button(paused ? L("Weiter", "Continue") : L("Pause", "Pause")) { paused.toggle(); stop?.pause(paused) }.cardCopyAction(useGlass).disabled(!busy)
                Button(L("Abbrechen", "Cancel")) { stop?.stop() }.cardCopyAction(useGlass).disabled(!busy)
                Spacer()
            }
            Button(L("Letzten passenden Auftrag fortsetzen", "Resume last matching job")) { start(resume: true) }.disabled(!startAllowed || standaloneForeignBusy || busy || sources.isEmpty || target == nil)
    }
    @ViewBuilder var progressControls: some View {
        HStack { Text(paused ? L("Pause angefordert / pausiert", "Pause requested / paused") : stats.status).lineLimit(2); Spacer(); Text("\(Int(stats.fraction * 100)) %").font(.headline.monospacedDigit()) }
        ProgressView(value: stats.fraction)
        HStack { Text(L("Ø \(stats.speed)", "Avg. \(stats.speed)")); Spacer(); Text(L("Restzeit: \(stats.eta)", "Time remaining: \(stats.eta)")) }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        if busy { Text(stats.sourceLabel).font(.caption).lineLimit(1); ProgressView(value: stats.sourceFraction) }
    }
    var dashboard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Übersicht", "Overview")).font(.headline)
            if !stats.analysis.isEmpty { Text(stats.analysis).font(.caption).textSelection(.enabled) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 10)], spacing: 10) {
                metric(L("Ziel I", "Destination I"), stats.primary, "folder", .accentColor)
                metric(L("Ziel II", "Destination II"), stats.alternate, "folder.badge.plus", .orange)
                metric(L("Geprüft", "Verified"), stats.verified, "checkmark.shield", .green)
                metric(L("Schon in I", "Already in I"), stats.existingI, "checkmark.circle", .green)
                metric(L("Schon in II", "Already in II"), stats.existingII, "checkmark.circle", .green)
                metric(L("Fehler", "Errors"), stats.errors, "exclamationmark.triangle", stats.errors > 0 ? .red : .secondary)
                metric(L("Fortgesetzt", "Resumed"), stats.resumed, "arrow.clockwise", .secondary)
                metric(L("Nikon-Systemdateien", "Nikon system files"), stats.systemSkipped, "doc.badge.minus", .secondary)
            }
        }
    }
    func metric(_ name: String, _ count: Int, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) { Image(systemName: icon).foregroundStyle(color); Text(count.formatted()).font(.title2.bold().monospacedDigit()); Text(name).font(.caption).foregroundStyle(.secondary) }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
    var historyView: some View {
        VStack(alignment: .leading, spacing: 12) {
            panel { Text(L("Gespeicherte Aufträge", "Saved jobs")).font(.headline); Text(history.count.formatted()).font(.title); Text(ByteCountFormatter.string(fromByteCount: history.reduce(Int64(0)) { $0 + $1.bytes }, countStyle: .file)).font(.title2) }
            HStack { Text(L("Maximal 5 Protokolle", "Maximum 5 reports")).foregroundStyle(.secondary); Spacer(); Button(L("Alle Protokolle löschen …", "Delete all reports …")) { deleteReport = nil; confirmDelete = true }.disabled(busy) }
            if history.isEmpty { Text(L("Noch keine Aufträge", "No jobs yet")).foregroundStyle(.secondary) }
            ForEach(Array(history.reversed())) { h in
                panel { Text(h.date.formatted()).font(.headline); Text(ByteCountFormatter.string(fromByteCount: h.bytes, countStyle: .file)); Text(h.status).font(.caption); HStack { Button(L("Protokoll", "Log")) { NSWorkspace.shared.open(URL(fileURLWithPath: h.log)) }; Button("CSV") { exportCSV(URL(fileURLWithPath: h.csv)) }.disabled(h.csv.isEmpty || busy); Button(L("Löschen …", "Delete …")) { deleteReport = h; confirmDelete = true }.disabled(busy) } }
            }
        }
    }
    @ViewBuilder var reportView: some View {
        dashboard
        HStack {
            Button(L("Protokoll öffnen", "Open log")) { if let logURL { NSWorkspace.shared.open(logURL) } }.disabled(logURL == nil || busy)
            Button(L("CSV exportieren", "Export CSV")) { if let csvURL { exportCSV(csvURL) } }.disabled(csvURL == nil || busy)
            Button(L("Alle Protokolle löschen …", "Delete all reports …")) { deleteReport = nil; confirmDelete = true }.disabled(busy)
        }
        Text(L("Frühere Berichte findest du in der Historie.", "Find earlier reports in History.")).font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder var settingsView: some View {
        Picker(L("Darstellung", "Appearance"), selection: effectiveAppearance) {
            Text(L("System", "System")).tag("system"); Text(L("Hell", "Light")).tag("light"); Text(L("Dunkel", "Dark")).tag("dark")
        }.pickerStyle(.segmented)
        Toggle(L("Natives Liquid Glass", "Native Liquid Glass"), isOn: $preferGlass)
            .disabled(!nativeGlassAvailable)
        Text(!nativeGlassAvailable ? L("Benötigt macOS 26 und einen Build mit macOS-26-SDK.", "Requires macOS 26 and a build with the macOS 26 SDK.") : reduceTransparency ? L("Transparenz ist in den Bedienungshilfen reduziert.", "Transparency is reduced in Accessibility settings.") : useGlass ? L("Natives Liquid Glass ist aktiv.", "Native Liquid Glass is active.") : L("Klassische Darstellung aktiv.", "Classic appearance active."))
            .font(.caption).foregroundStyle(.secondary)
        Divider()
        Text(L("Aktive Sicherheitsfunktionen", "Active safety features")).font(.headline)
        ForEach([L("SHA-256-Prüfsummenkontrolle", "SHA-256 verification"), L("Identische Dateien überspringen", "Skip identical files"), L("Automatischer Ordner _II", "Automatic _II folder"), L("Ruhezustand verhindern", "Prevent sleep"), L("Automatischer Start nach Analyse", "Automatic start after analysis"), L("Keine automatische Löschung oder Auswerfung", "No automatic deletion or eject")], id: \.self) { name in Label(name, systemImage: "checkmark.shield").foregroundStyle(.secondary) }
        Text(L("Diese Sicherheitsfunktionen sind fest aktiviert.", "These safety features are always enabled.")).font(.caption)
    }
    func refresh() {
        let ticket = UUID(); volumeRefreshID = ticket
        DispatchQueue.global(qos: .utility).async {
            let found = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey], options: [.skipHiddenVolumes]) ?? []).filter { u in
                guard let v = try? u.resourceValues(forKeys: [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey]) else { return false }
                return v.volumeIsRemovable == true || (v.volumeIsEjectable == true && v.volumeIsInternal != true)
            }
            DispatchQueue.main.async {
                guard volumeRefreshID == ticket else { return }
                if volumes != found { volumes = found }
            }
        }
    }
    func selection(_ title: String, _ url: URL?, _ icon: String, action: @escaping () -> Void) -> some View {
        HStack { Image(systemName: icon).font(.title2).frame(width: 32); VStack(alignment: .leading) { Text(title).font(.headline); Text(url?.path ?? L("Nicht ausgewählt", "Not selected")).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }; Spacer(); Button(L("Auswählen …", "Choose …"), action: action).disabled(busy) }
    }
    func choose(_ message: String = L("Ordner auswählen", "Choose folder")) -> URL? {
        let panelLease = SuiteOperationLease.acquire(); defer { withExtendedLifetime(panelLease) {} }
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = panelLease != nil; p.allowsMultipleSelection = false; p.message = message
        return p.runModal() == .OK ? p.url : nil
    }
    func manageReports(delete: Bool = false, item: HistoryItem? = nil) {
        guard !busy else { return }
        do {
            let folder = try ReportStore.folder()
            let lockDir = folder.deletingLastPathComponent().appendingPathComponent("Resume", isDirectory: true)
            try FileManager.default.createDirectory(at: lockDir, withIntermediateDirectories: true)
            let fd = Darwin.open(lockDir.appendingPathComponent("job.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, mode_t(0o600))
            guard fd >= 0 else { throw CopyFailure("Cannot open job lock") }; defer { Darwin.close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CopyFailure(L("Ein anderer Kopierauftrag läuft.", "Another copy job is running.")) }
            if delete {
                for group in try ReportStore.groups(folder) where item == nil || group.contains(where: { $0.path == item?.log || $0.path == item?.csv }) { try ReportStore.remove(group) }
            }
            try ReportStore.trim(folder)
        } catch { completionNotice = L("Protokollverwaltung: ", "Report management: ") + error.localizedDescription; showCompletion = true }
        let fm = FileManager.default
        history = Array(history.filter { fm.fileExists(atPath: $0.log) || (!$0.csv.isEmpty && fm.fileExists(atPath: $0.csv)) }.suffix(5))
        saveLocal(history, "history5")
        if let logURL, !fm.fileExists(atPath: logURL.path) { self.logURL = nil }
        if let csvURL, !fm.fileExists(atPath: csvURL.path) { self.csvURL = nil }
    }
    func start(resume: Bool) {
        guard startAllowed, hostVisible, !standaloneForeignBusy, !busy, !sources.isEmpty, let target else { return }
        guard let lease = SuiteOperationLease.acquire() else {
            completionNotice = L("Anderer Auftrag aktiv oder Auftragssperre nicht verfügbar.", "Another job is active or the operation lock is unavailable."); showCompletion = true; return
        }
        let selectedSources = sources; let createII = alwaysCreateII
        let flag = StopFlag(); stop = flag; busy = true; paused = false; csvURL = nil; stats = Snapshot(status: L("Dateien werden erfasst …", "Scanning files …")); logURL = nil; publishHostStatus()
        DispatchQueue.global(qos: .userInitiated).async {
            let worker = Worker(flag: flag, update: { s in DispatchQueue.main.async { stats = s; publishHostStatus() } }, pick: { nil })
            worker.run(sources: selectedSources, target: target, alternative: nil, resume: resume, alwaysCreateII: createII)
            let log = worker.logURL
            DispatchQueue.main.async {
                defer { withExtendedLifetime(lease) {} }
                logURL = log; csvURL = worker.csvURL; busy = false; paused = false; stop = nil
                if let log { history.append(HistoryItem(bytes: worker.committedBytes, status: worker.s.status, log: log.path, csv: worker.csvURL?.path ?? "")); saveLocal(history, "history5") }
                completionNotice = worker.s.completionNotice ?? worker.s.status; showCompletion = true; manageReports()
                let content = UNMutableNotificationContent(); content.title = "CardCopy"; content.body = worker.s.fraction == 1 ? L("Kopierauftrag abgeschlossen", "Copy job completed") : L("Kopierauftrag nicht vollständig", "Copy job incomplete")
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { _ in }
            }
        }
    }
}

final class Worker {
    let fm = FileManager.default; let testStore: URL?; let flag: StopFlag; let update: (Snapshot) -> Void; let pick: () -> URL?
    let dateFormatter = ISO8601DateFormatter()
    var csvURL: URL?; var csvHandle: FileHandle?; var committedBytes: Int64 = 0
    var hints: [String: HashHint] = [:]; var hintURL: URL?; var hintsDirty = 0
    func flushHints() { guard let hintURL, hintsDirty > 0 else { return }; if hints.count > 50000 { hints.removeAll() }; do { try JSONEncoder().encode(hints).write(to: hintURL, options: .atomic); hintsDirty = 0 } catch { try? record("INDEX WARNING \(error.localizedDescription)") } }
    func csvField(_ value: String) -> String { let safe = ["=", "+", "-", "@", "\t", "\r", "\n"].contains(where: { value.hasPrefix($0) }) ? "'" + value : value; return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    var journal: URL?; var manifest: ResumeManifest?
    var s = Snapshot(); var logURL: URL?; var logHandle: FileHandle?; var lastUpdate = Date.distantPast
    var sourceTotal: Int64 = 0; var sourceStart: Int64 = 0; var total: Int64 = 0; var done: Int64 = 0; var copiedBytes: Int64 = 0; var started = Date()
    init(flag: StopFlag, update: @escaping (Snapshot) -> Void, pick: @escaping () -> URL?, testStore: URL? = nil) { self.testStore = testStore; self.flag = flag; self.update = update; self.pick = pick }
    func record(_ line: String) throws { guard let logHandle else { throw CopyFailure(L("Protokoll nicht verfügbar", "Log unavailable")) }; let stamp = dateFormatter.string(from: Date()); try logHandle.write(contentsOf: Data((stamp + " " + line + "\n").utf8)); if let csvHandle { try csvHandle.write(contentsOf: Data(([stamp, line].map(csvField).joined(separator: ";") + "\r\n").utf8)) } }
    func openLog() throws {
        let folder = try (testStore ?? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent(cardCopySupportName, isDirectory: true)).appendingPathComponent("Protokolle", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let u = folder.appendingPathComponent("CardCopy-\(UUID().uuidString).txt")
        guard fm.createFile(atPath: u.path, contents: nil) else { throw CopyFailure(L("Protokoll konnte nicht erstellt werden", "Could not create log")) }
        logHandle = try FileHandle(forWritingTo: u); logURL = u
        let csv = u.deletingPathExtension().appendingPathExtension("csv"); try Data("\u{FEFF}Timestamp;Event\r\n".utf8).write(to: csv, options: .withoutOverwriting); csvHandle = try FileHandle(forWritingTo: csv); try csvHandle?.seekToEnd(); csvURL = csv
    }
    func support() throws -> URL {
        let u = try (testStore ?? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent(cardCopySupportName, isDirectory: true)).appendingPathComponent("Resume", isDirectory: true)
        try fm.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]); return u
    }
    func saveManifest() throws {
        guard let journal, let manifest else { throw CopyFailure("Resume journal unavailable") }
        try JSONEncoder().encode(manifest).write(to: journal.appendingPathComponent("manifest.json"), options: .atomic)
    }
    func setupJournal(_ roots: [URL], _ dst: URL, _ alt: URL?, resume: Bool) throws {
        let base = try support(); let wanted = ResumeManifest(sources: roots.map { $0.path }, target: dst.path, alternative: alt?.path)
        if resume {
            let dirs = try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]).sorted { a,b in
                ((try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }
            for dir in dirs where isDir(dir) {
                guard let m = try? JSONDecoder().decode(ResumeManifest.self, from: Data(contentsOf: dir.appendingPathComponent("manifest.json"))), !m.finished, m.sources == wanted.sources, m.target == wanted.target, m.alternative == wanted.alternative else { continue }
                journal = dir; manifest = m; try record("RESUME \(dir.lastPathComponent)"); return
            }
            throw CopyFailure(L("Kein passender unvollständiger Auftrag. Quellen und beide Ziele müssen übereinstimmen.", "No matching unfinished job. Sources and both destinations must match."))
        }
        let dir = base.appendingPathComponent(UUID().uuidString, isDirectory: true); try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]); journal = dir; manifest = wanted; try saveManifest()
    }
    func setAlternative(_ root: URL) throws { manifest?.alternative = root.path; try saveManifest() }
    func receiptURL(_ e: Entry) throws -> URL {
        guard let journal else { throw CopyFailure("Resume journal unavailable") }
        let key = SHA256.hash(data: Data((e.source.path + "\u{0}" + e.relative).utf8)).map { String(format: "%02x", $0) }.joined()
        return journal.appendingPathComponent(key + ".json")
    }
    func regular(_ u: URL) -> Bool {
        guard let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }; return v.isRegularFile == true && v.isSymbolicLink != true
    }
    // Match the original name and existing numbered variants, including gaps.
    func existingMatch(_ e: Entry, root: URL, numbered: Bool = true) throws -> URL? {
        guard !e.directory, regular(e.url), e.url.resolvingSymlinksInPath().path == e.url.path,
              isDir(root), root.resolvingSymlinksInPath().path == root.path,
              try parents(root, e.relative, create: false) else { return nil }
        let base = root.appendingPathComponent(e.relative), parent = base.deletingLastPathComponent()
        guard isDir(parent) else { return nil }
        let stem = base.deletingPathExtension().lastPathComponent + "_", ext = base.pathExtension
        var digest: SHA256.Digest? = nil
        // Preserve the canonical parent spelling, even if Foundation returns /private/var aliases.
        let candidates = [base] + (numbered ? (try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)).map { parent.appendingPathComponent($0.lastPathComponent) }.filter { u in
            let name = u.deletingPathExtension().lastPathComponent
            return u.pathExtension == ext && name.hasPrefix(stem) && (Int(name.dropFirst(stem.count)) ?? 0) > 0
        } : [])
        let sourceHint = validHint(e.url)
        let ordered = candidates.map { u in (u, sourceHint != nil && validHint(u) == sourceHint ? 0 : 1) }.sorted { $0.1 < $1.1 }.map { $0.0 }
        for u in ordered {
            try flag.check()
            guard regular(u), u.resolvingSymlinksInPath().path == u.path,
                  (try fm.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value == e.size else { continue }
            if digest == nil { digest = try hash(e.url) }
            if let digest, try hash(u) == digest { return u }
        }
        return nil
    }
    func skipExisting(_ e: Entry, _ out: URL, primary: Bool = false) throws {
        if primary { s.existingI += 1 } else { s.existingII += 1 }; s.identical += 1
        try record("BEREITS IN ZIEL \(primary ? "I" : "II") (SHA-256) \(e.relative) → \(out.path)")
    }
    func alreadyVerified(_ e: Entry, dst: URL, alt: URL?) throws -> Bool {
        let u = try receiptURL(e); guard exists(u) else { return false }
        let r = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: u)); guard r.source == e.source.path, r.relative == e.relative else { throw CopyFailure("Invalid resume receipt") }
        guard let root = r.alternate ? alt : dst else { throw CopyFailure("Missing resume destination") }
        let out = URL(fileURLWithPath: r.destination).standardizedFileURL
        let expectedParent = root.appendingPathComponent(e.relative).deletingLastPathComponent().standardizedFileURL
        guard out.deletingLastPathComponent().path == expectedParent.path, try parents(root, e.relative, create: false) else { throw CopyFailure("Invalid resume destination: \(r.destination)") }
        // A receipt is written before the exclusive rename. If no output exists, retry the file.
        guard exists(out) else { return false }
        guard regular(e.url), regular(out), out.resolvingSymlinksInPath().path == out.path, e.url.resolvingSymlinksInPath().path == e.url.path else { throw CopyFailure("Unsafe resume file: \(e.relative)") }
        let sourceHash = try hash(e.url).map { String(format: "%02x", $0) }.joined()
        let destHash = try hash(out).map { String(format: "%02x", $0) }.joined()
        guard sourceHash == r.digest, destHash == r.digest else { throw CopyFailure(L("Fortsetzen nicht sicher: Datei geändert: ", "Cannot safely resume: file changed: ") + e.relative) }
        s.resumed += 1; s.verified += 1; try record("RESUME OK \(e.relative) → \(out.path)"); return true
    }
    func canonical(_ u: URL) throws -> URL {
        let v = u.resolvingSymlinksInPath().standardizedFileURL; var d: ObjCBool = false
        guard fm.fileExists(atPath: v.path, isDirectory: &d), d.boolValue else { throw CopyFailure(L("Ordner nicht erreichbar: \(v.path)", "Folder unavailable: \(v.path)")) }; return v
    }
    func overlaps(_ a: URL, _ b: URL) -> Bool {
        let x = a.path.lowercased(), y = b.path.lowercased(); return x == y || x.hasPrefix(y == "/" ? "/" : y + "/") || y.hasPrefix(x == "/" ? "/" : x + "/")
    }
    func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) || (try? fm.destinationOfSymbolicLink(atPath: u.path)) != nil }
    func isDir(_ u: URL) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue && (try? fm.destinationOfSymbolicLink(atPath: u.path)) == nil }
    func parents(_ root: URL, _ relative: String, create: Bool) throws -> Bool {
        guard isDir(root), root.resolvingSymlinksInPath().path == root.path else { throw CopyFailure(L("Ziel nicht erreichbar: \(root.path)", "Destination unavailable: \(root.path)")) }
        var u = root
        for part in relative.split(separator: "/").dropLast() {
            u.appendPathComponent(String(part)); if exists(u) { if !isDir(u) { return false } } else if create { try fm.createDirectory(at: u, withIntermediateDirectories: false) }
        }; return true
    }
    func scan(_ root: URL, _ prefix: String = "", source: URL) throws -> [Entry] {
        var result: [Entry] = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        for listed in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            try flag.check(); let name = listed.lastPathComponent; let rel = prefix + name
            // Use the canonical directory supplied by the worker, not Foundation's alternate absolute spelling.
            // Do not resolve the child itself: symlink detection below must still see the link.
            let u = root.appendingPathComponent(name)
            if [".DS_Store", ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems"].contains(name) { try record("SYSTEMDATEI AUSGELASSEN \(rel)"); continue }
            let v = try u.resourceValues(forKeys: keys)
            if v.isRegularFile == true && v.isSymbolicLink != true && name.uppercased() == "NC_FLLST.DAT" { s.systemSkipped += 1; try record("SYSTEMDATEI AUSGELASSEN \(rel)"); continue }
            if v.isSymbolicLink == true { throw CopyFailure(L("Symbolischer Link wird nicht kopiert: \(rel)", "Symbolic link will not be copied: \(rel)")) }
            if v.isDirectory == true { result.append(Entry(url: u, relative: rel, size: 0, directory: true, source: source)); result += try scan(u, rel + "/", source: source) }
            else if v.isRegularFile == true { result.append(Entry(url: u, relative: rel, size: Int64(v.fileSize ?? 0), directory: false, source: source)) }
            else { throw CopyFailure(L("Nicht unterstützter Dateityp: \(rel)", "Unsupported file type: \(rel)")) }
        }; return result
    }
    func readRetry<T>(_ action: () throws -> T) throws -> T {
        for attempt in 0..<3 { try flag.check(); do { return try action() } catch { if attempt == 2 { throw error }; try record("READ RETRY \(attempt+1): \(error.localizedDescription)"); Thread.sleep(forTimeInterval: Double(attempt+1) * 0.3) } }; throw CopyFailure("Read failed")
    }
    func validHint(_ u: URL) -> String? {
        guard let old = hints[u.path], let now = fingerprint(u, digest: old.digest), old.size == now.size, old.modified == now.modified, old.inode == now.inode, old.device == now.device else { return nil }; return old.digest
    }
    func fingerprint(_ u: URL, digest: String) -> HashHint? {
        var st = stat(); guard lstat(u.path, &st) == 0 else { return nil }
        return HashHint(size: Int64(st.st_size), modified: Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec)/1e9), inode: UInt64(st.st_ino), device: UInt64(UInt32(bitPattern: st.st_dev)), digest: digest)
    }
    func hash(_ url: URL, tick: ((Int64) -> Void)? = nil) throws -> SHA256.Digest {
        guard regular(url) else { throw CopyFailure("Unsafe hash input: \(url.path)") }
        let h = try readRetry { try FileHandle(forReadingFrom: url) }; defer { try? h.close() }; var sha = SHA256()
        while true {
            let more = try autoreleasepool { () throws -> Bool in
                try flag.check(); let offset = try h.offset(); let d = try readRetry { try h.seek(toOffset: offset); return try h.read(upToCount: 1024*1024) ?? Data() }
                if d.isEmpty { return false }; sha.update(data: d); tick?(Int64(d.count)); return true
            }
            if !more { break }
        }; let digest = sha.finalize()
        if !url.lastPathComponent.hasSuffix(".partial"), let hint = fingerprint(url, digest: digest.map { String(format: "%02x", $0) }.joined()) { hints[url.path] = hint; hintsDirty += 1 }
        return digest
    }
    func report(_ status: String, force: Bool = false) {
        let now = Date(); if !force && now.timeIntervalSince(lastUpdate) < 0.2 { return }; lastUpdate = now
        s.status = status; s.sourceFraction = sourceTotal > 0 ? min(1, Double(done-sourceStart)/Double(sourceTotal)) : 0; s.fraction = total > 0 ? min(0.999, Double(done)/Double(total)) : 0
        let elapsed = max(0.1, now.timeIntervalSince(started)); let rate = Double(done)/elapsed
        s.speed = String(format: "%.1f MB/s", Double(copiedBytes)/elapsed/1_000_000)
        s.eta = rate > 0 ? String(format: "%.0f s", Double(max(0,total-done))/rate) : "–"; update(s)
    }
    func capacity(_ root: URL) throws -> (String, Int64) {
        let a = try fm.attributesOfFileSystem(forPath: root.path)
        guard let n = a[.systemFreeSize] as? NSNumber, let id = a[.systemNumber] as? NSNumber else { throw CopyFailure(L("Freier Speicher nicht ermittelbar: \(root.path)", "Cannot determine free space: \(root.path)")) }; return (id.stringValue, n.int64Value)
    }
    #if CARD_COPY_TEST
    var forceDirectPublicationForTest = false
    var forceUnsupportedRenameForTest = false
    var forceUnsupportedLinkForTest = false
    #endif
    private var publicationMethods: [String: Int] = [:]
    private func unsupported(_ code: Int32) -> Bool { code == ENOTSUP || code == EOPNOTSUPP || code == ENOSYS }
    private func syncOutput(_ h: FileHandle, root: URL, phase: String) throws {
        if Darwin.fsync(h.fileDescriptor) == 0 { return }
        let code = errno
        if unsupported(code), (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false {
            try record("NAS \(phase): fsync nicht unterstützt (errno \(code)); SHA-256 nach Schließen, Server-Persistenz nicht garantiert")
        } else { throw CopyFailure("\(phase): fsync errno \(code) (\(String(cString: strerror(code))))") }
    }
    private func pendingFolder() throws -> URL {
        let folder = try support().appendingPathComponent("PendingDirect", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]); return folder
    }
    private func pendingPath(_ destination: URL) throws -> URL {
        let key = SHA256.hash(data: Data(destination.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return try pendingFolder().appendingPathComponent(key + ".json")
    }
    // Never delete an interrupted final file automatically. A fresh job also checks pending files.
    private func checkPending(_ roots: [URL]) throws {
        for marker in try fm.contentsOfDirectory(at: pendingFolder(), includingPropertiesForKeys: nil) {
            let pending = try JSONDecoder().decode(PendingDirectCopy.self, from: Data(contentsOf: marker))
            let out = URL(fileURLWithPath: pending.destination).standardizedFileURL
            guard roots.contains(where: { overlaps($0, out) }) else { continue }
            let parent = out.deletingLastPathComponent()
            guard isDir(parent), parent.resolvingSymlinksInPath().path == parent.path else { throw CopyFailure("NAS: Ziel der offenen Direktkopie nicht erreichbar: \(out.path)") }
            var st = stat(); let result = Darwin.lstat(out.path, &st); let code = errno
            if result != 0 && code == ENOENT { try fm.removeItem(at: marker); continue }
            let source = URL(fileURLWithPath: pending.source)
            guard result == 0, regular(out), out.resolvingSymlinksInPath().path == out.path, regular(source), source.resolvingSymlinksInPath().path == source.path,
                  try hash(out).map({ String(format: "%02x", $0) }).joined() == pending.digest,
                  try hash(source).map({ String(format: "%02x", $0) }).joined() == pending.digest else {
                throw CopyFailure(L("Offene NAS-Direktkopie: \(out.path). Datei manuell prüfen; nichts wurde überschrieben oder gelöscht.", "Pending NAS direct copy: \(out.path). Inspect manually; nothing was overwritten or deleted."))
            }
            try fm.removeItem(at: marker); try record("NAS: offene Direktkopie vollständig SHA-256 geprüft \(out.path)")
        }
    }
    private func publishDirect(_ temp: URL, _ j: Job, digest: SHA256.Digest, dates: [FileAttributeKey: Any]) throws {
        let marker = try pendingPath(j.output)
        guard !exists(marker) else { throw CopyFailure("NAS: offene Direktkopie \(j.output.path)") }
        guard try capacity(j.root).1 >= j.entry.size else { throw CopyFailure(L("Nicht genug Speicher für NAS-Direktkopie", "Insufficient space for NAS direct copy")) }
        guard try parents(j.root, j.entry.relative, create: false) else { throw CopyFailure("NAS: Zielordner geändert") }
        let pending = PendingDirectCopy(destination: j.output.path, source: j.entry.url.path, digest: digest.map { String(format: "%02x", $0) }.joined())
        try JSONEncoder().encode(pending).write(to: marker, options: .withoutOverwriting)
        let journalHandle = try FileHandle(forWritingTo: marker); defer { try? journalHandle.close() }; try journalHandle.synchronize()
        let fd = Darwin.open(j.output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        if fd < 0 { let code = errno; if code == EEXIST { try fm.removeItem(at: marker); throw LateCollision() }; throw CopyFailure("NAS O_EXCL errno \(code): \(j.output.path)") }
        let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true); var closed = false; defer { if !closed { try? out.close() } }
        var identity = stat(); guard Darwin.fstat(fd, &identity) == 0 else { throw CopyFailure("NAS: fstat fehlgeschlagen") }
        let input = try FileHandle(forReadingFrom: temp); defer { try? input.close() }
        var count: Int64 = 0
        while try autoreleasepool(invoking: { () throws -> Bool in
            try flag.check(); let data = try input.read(upToCount: 1024*1024) ?? Data()
            if data.isEmpty { return false }; try out.write(contentsOf: data); count += Int64(data.count); return true
        }) {}
        try syncOutput(out, root: j.root, phase: "Direktkopie"); try out.close(); closed = true
        func sameOutput() -> Bool { var current = stat(); return Darwin.lstat(j.output.path, &current) == 0 && current.st_ino == identity.st_ino && current.st_dev == identity.st_dev && regular(j.output) && j.output.resolvingSymlinksInPath().path == j.output.path }
        guard sameOutput(), count == j.entry.size, try hash(j.output) == digest, try hash(j.entry.url) == digest, sameOutput() else { throw CopyFailure("NAS: Direktkopie nicht sicher verifiziert: \(j.output.path)") }
        for (key, value) in dates { do { try fm.setAttributes([key: value], ofItemAtPath: j.output.path) } catch { try record("METADATEN-HINWEIS \(j.entry.relative): \(key.rawValue) \(error.localizedDescription)") } }
        try fm.removeItem(at: marker)
    }
    private func publish(_ temp: URL, _ j: Job, digest: SHA256.Digest, dates: [FileAttributeKey: Any]) throws {
        let volume = try capacity(j.root).0
        var method = publicationMethods[volume] ?? 0
        #if CARD_COPY_TEST
        if forceDirectPublicationForTest { method = 2 }
        #endif
        if method == 0 {
            let code: Int32
            #if CARD_COPY_TEST
            if forceUnsupportedRenameForTest { code = ENOTSUP } else {
                if renamex_np(temp.path, j.output.path, UInt32(RENAME_EXCL)) == 0 { publicationMethods[volume] = 0; return }; code = errno
            }
            #else
            if renamex_np(temp.path, j.output.path, UInt32(RENAME_EXCL)) == 0 { publicationMethods[volume] = 0; return }; code = errno
            #endif
            if code == EEXIST { throw LateCollision() }
            guard unsupported(code) else { throw CopyFailure("RENAME_EXCL errno \(code): \(j.output.path)") }
            try record("NAS: RENAME_EXCL nicht unterstützt (errno \(code)); versuche Hardlink"); method = 1
        }
        if method == 1 {
            let code: Int32
            #if CARD_COPY_TEST
            if forceUnsupportedLinkForTest { code = ENOTSUP } else {
                if Darwin.link(temp.path, j.output.path) == 0 { publicationMethods[volume] = 1; return }; code = errno
            }
            #else
            if Darwin.link(temp.path, j.output.path) == 0 { publicationMethods[volume] = 1; return }; code = errno
            #endif
            if code == EEXIST { throw LateCollision() }
            guard unsupported(code) || code == EPERM || code == EXDEV else { throw CopyFailure("Hardlink errno \(code): \(j.output.path)") }
            try record("NAS: Hardlink nicht unterstützt (errno \(code)); exklusive Direktkopie"); method = 2
        }
        try publishDirect(temp, j, digest: digest, dates: dates); publicationMethods[volume] = method
        try record("NAS: O_EXCL und SHA-256 OK \(j.output.path)")
    }
    func copy(_ j: Job) throws {
        try flag.check(); guard try parents(j.root, j.entry.relative, create: true) else { throw CopyFailure(L("Ordnerkonflikt: \(j.output.path)", "Folder conflict: \(j.output.path)")) }
        if j.entry.directory { if !exists(j.output) { try fm.createDirectory(at: j.output, withIntermediateDirectories: false) }; guard isDir(j.output) else { throw CopyFailure(L("Ordnerkonflikt: \(j.output.path)", "Folder conflict: \(j.output.path)")) }; return }
        guard !exists(j.output) else { throw LateCollision() }
        let temp = j.output.deletingLastPathComponent().appendingPathComponent(".CardCopy-\(UUID().uuidString).partial")
        let tempFD = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard tempFD >= 0 else { throw CopyFailure(L("Temporäre Datei konnte nicht erstellt werden", "Could not create temporary file")) }; Darwin.close(tempFD)
        defer { try? fm.removeItem(at: temp) }
        guard regular(j.entry.url), j.entry.url.resolvingSymlinksInPath().path == j.entry.url.path else { throw CopyFailure("Unsafe source: \(j.entry.relative)") }
        let beforeAttrs = try fm.attributesOfItem(atPath: j.entry.url.path)
        let input = try readRetry { try FileHandle(forReadingFrom: j.entry.url) }; defer { try? input.close() }
        let output = try FileHandle(forWritingTo: temp); var outputClosed = false; defer { if !outputClosed { try? output.close() } }
        var sha = SHA256(); var bytes: Int64 = 0
        while true {
            let more = try autoreleasepool { () throws -> Bool in
                try flag.check(); let offset = try input.offset(); let d = try readRetry { try input.seek(toOffset: offset); return try input.read(upToCount: 1024*1024) ?? Data() }
                if d.isEmpty { return false }; try output.write(contentsOf: d); sha.update(data: d)
                bytes += Int64(d.count); done += Int64(d.count); copiedBytes += Int64(d.count); report(L("Kopieren: \(j.entry.relative)", "Copying: \(j.entry.relative)")); return true
            }
            if !more { break }
        }
        try syncOutput(output, root: j.root, phase: "Temporäre Datei"); try output.close(); outputClosed = true
        guard bytes == j.entry.size else { throw CopyFailure(L("Quelldateigröße hat sich geändert", "Source file size changed")) }
        let digest = sha.finalize()
        let readBack = try hash(temp) { n in self.done += n; self.report(L("Prüfen: \(j.entry.relative)", "Verifying: \(j.entry.relative)")) }
        guard digest == readBack else { throw CopyFailure(L("SHA-256 stimmt nicht überein", "SHA-256 mismatch")) }
        let attrs = try fm.attributesOfItem(atPath: j.entry.url.path)
        guard (attrs[.modificationDate] as? Date) == (beforeAttrs[.modificationDate] as? Date), (attrs[.systemFileNumber] as? NSNumber) == (beforeAttrs[.systemFileNumber] as? NSNumber), (attrs[.size] as? NSNumber) == (beforeAttrs[.size] as? NSNumber) else { throw CopyFailure(L("Quelldatei verändert.", "Source file changed.")) }
        var dates: [FileAttributeKey: Any] = [:]; if let d = attrs[.modificationDate] { dates[.modificationDate] = d }; if let d = attrs[.creationDate] { dates[.creationDate] = d }
        // Some destination formats cannot retain creation dates; modification time is attempted separately.
        for (key, value) in dates { do { try fm.setAttributes([key: value], ofItemAtPath: temp.path) } catch { try record("METADATEN-HINWEIS \(j.entry.relative): \(key.rawValue) \(error.localizedDescription)") } }
        try flag.check(); guard try parents(j.root, j.entry.relative, create: false), !exists(j.output) else { throw LateCollision() }
        let receipt = Receipt(source: j.entry.source.path, relative: j.entry.relative, destination: j.output.path, alternate: j.alternate, digest: digest.map { String(format: "%02x", $0) }.joined())
        let receiptPath = try receiptURL(j.entry)
        try JSONEncoder().encode(receipt).write(to: receiptPath, options: .atomic)
        // A receipt precedes publication; retain it after ambiguous failures for safe resume.
        do { try publish(temp, j, digest: digest, dates: dates) }
        catch is LateCollision { try fm.removeItem(at: receiptPath); throw LateCollision() }
        committedBytes += bytes
        if let hint = fingerprint(j.output, digest: receipt.digest) { hints[j.output.path] = hint; hintsDirty += 1 }
        if let hint = fingerprint(j.entry.url, digest: receipt.digest) { hints[j.entry.url.path] = hint; hintsDirty += 1 }
        if j.alternate { s.alternate += 1 } else { s.primary += 1 }; s.verified += 1
        try record("OK Quelle=\(j.entry.source.path) \(j.kind) \(j.entry.relative) → \(j.output.path) SHA256=\(digest.map { String(format: "%02x", $0) }.joined())")
    }
    func run(sources: [URL], target: URL, alternative: URL?, resume: Bool, alwaysCreateII: Bool = false) {
        var assertion: IOPMAssertionID = 0
        let held = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "CardCopy Kopiervorgang" as CFString, &assertion) == kIOReturnSuccess
        defer { if held { IOPMAssertionRelease(assertion) }; try? logHandle?.close(); try? csvHandle?.close() }
        do {
            let lockURL = try support().appendingPathComponent("job.lock")
            let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, mode_t(0o600))
            guard fd >= 0 else { throw CopyFailure("Cannot open job lock") }; defer { Darwin.close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CopyFailure(L("Ein anderer Kopierauftrag läuft.", "Another copy job is running.")) }
            let index = try support().deletingLastPathComponent().appendingPathComponent("SHA256-index.json"); hintURL = index
            if let data = try? Data(contentsOf: index), let decoded = try? JSONDecoder().decode([String: HashHint].self, from: data) { hints = decoded }
            defer { flushHints() }
            if testStore == nil { try ReportStore.trim(try ReportStore.folder(), keep: 4) }
            try openLog(); try record("VERSION CardCopy 7.0 / Build 75"); try record("START Quellen=\(sources.map { $0.path }.joined(separator: "; ")) Ziel I=\(target.path) Ziel II=\(alternative?.path ?? "offen")")
            if !held { try record("WARNUNG Ruhezustand konnte nicht verhindert werden") }
            let roots = try sources.map { try canonical($0) }, dst = try canonical(target)
            for (i, src) in roots.enumerated() {
                guard !overlaps(src,dst) else { throw CopyFailure(L("Quelle und Ziel I müssen getrennt sein", "Source and destination I must be separate")) }
                guard !roots.prefix(i).contains(where: { overlaps(src,$0) }) else { throw CopyFailure(L("Quellen dürfen sich nicht überschneiden: \(src.path)", "Sources must not overlap: \(src.path)")) }
            }
            let privateStore = try support().deletingLastPathComponent().resolvingSymlinksInPath()
            guard !roots.contains(where: { overlaps($0,privateStore) }), !overlaps(dst,privateStore) else { throw CopyFailure(L("CardCopy-Datenordner darf nicht Teil des Auftrags sein.", "CardCopy data folder cannot be part of the job.")) }
            let automatic = alternative == nil
            let alt = try alternative.map { try canonical($0) } ?? automaticAlternative(dst)
            func validate(_ a: URL) throws { if roots.contains(where: { overlaps($0,a) }) || overlaps(dst,a) || overlaps(privateStore,a) { throw CopyFailure(L("Ziel II muss getrennt von allen Quellen und Ziel I liegen", "Destination II must be separate from all sources and destination I")) } }
            try validate(alt)
            if automatic && (dst.path == "/" || dst.lastPathComponent.isEmpty) { throw CopyFailure(L("Bitte einen Zielordner statt des Systemstamms wählen.", "Select a destination folder instead of the filesystem root.")) }
            func ensureAlternative() throws -> URL {
                try flag.check()
                if !exists(alt) {
                    guard automatic else { throw CopyFailure("Manual destination II unavailable") }
                    let parent = alt.deletingLastPathComponent()
                    guard isDir(parent), parent.resolvingSymlinksInPath().path == parent.path else { throw CopyFailure("Unsafe destination II parent") }
                    try fm.createDirectory(at: alt, withIntermediateDirectories: false)
                    try record("ZIEL II AUTOMATISCH ERSTELLT: \(alt.path)")
                }
                guard isDir(alt), alt.resolvingSymlinksInPath().path == alt.path else { throw CopyFailure(L("Ziel II ist kein sicherer Ordner: \(alt.path)", "Destination II is not a safe directory: \(alt.path)")) }
                return alt
            }
            try record("ZIEL II PFAD \(alt.path) | immer anlegen=\(alwaysCreateII)")
            if alwaysCreateII { _ = try ensureAlternative() }
            try checkPending([dst, alt])
            try setupJournal(roots, dst, alt, resume: resume)
            var entries: [Entry] = []; var jobs: [Job] = []; var reserved = Set<String>(); var plannedFiles: [String:Entry] = [:]; var plannedDirs = Set<String>(); var plannedByRelative: [String:[Job]] = [:]
            func key(_ u: URL) -> String { u.path.precomposedStringWithCanonicalMapping.lowercased() }
            func plannedParentConflict(_ root: URL, _ relative: String) -> Bool {
                var u = root
                for part in relative.split(separator: "/").dropLast() { u.appendPathComponent(String(part)); if plannedFiles[key(u)] != nil { return true } }
                return false
            }
            for src in roots { try record("ERFASSE QUELLE \(src.path)"); s.status = L("Erfasse: \(src.path)", "Scanning: \(src.path)"); update(s); entries += try scan(src, source: src) }
            let inventory = entries.map { e in SHA256.hash(data: Data((e.source.path + "\u{0}" + e.relative + "\u{0}" + String(e.size) + "\u{0}" + String(e.directory)).utf8)).map { String(format: "%02x", $0) }.joined() }.sorted()
            if resume, let prior = manifest?.inventory, prior != inventory { throw CopyFailure(L("Quellen seit dem letzten Auftrag verändert.", "Sources changed since the previous job.")) }
            manifest?.inventory = inventory; try saveManifest()
            for e in entries {
                try autoreleasepool {
                try flag.check(); if resume && !e.directory { s.status = L("Prüfe Wiederaufnahme: ", "Checking resume: ") + e.relative; if Date().timeIntervalSince(lastUpdate) >= 0.2 { lastUpdate = Date(); update(s) }; if try alreadyVerified(e, dst: dst, alt: alt) { return } }; let main = dst.appendingPathComponent(e.relative); var kind = "NEU"
                let blocked = !(try parents(dst,e.relative,create:false)) || (exists(main) && !(e.directory && isDir(main))) || plannedParentConflict(dst,e.relative) || (reserved.contains(key(main)) && !(e.directory && plannedDirs.contains(key(main))))
                if !e.directory {
                    s.status = L("Vergleiche: \(e.relative)", "Comparing: \(e.relative)"); if Date().timeIntervalSince(lastUpdate) >= 0.2 { lastUpdate = Date(); update(s) }
                    if let match = try existingMatch(e, root: dst, numbered: false) { try skipExisting(e, match, primary: true); return }
                    if let match = try existingMatch(e, root: alt) { try skipExisting(e, match); return }
                }
                if !e.directory {
                    var digest: SHA256.Digest? = nil
                    for earlier in plannedByRelative[e.relative] ?? [] where earlier.entry.size == e.size {
                        try flag.check()
                        if digest == nil { digest = try hash(e.url) }
                        if let digest, try hash(earlier.entry.url) == digest {
                            jobs.append(Job(entry:e,output:earlier.output,root:earlier.root,alternate:earlier.alternate,kind:"IDENTISCH GEPLANT"))
                            if earlier.alternate { s.plannedDuplicateII += 1 } else { s.plannedDuplicateI += 1 }
                            try record("IDENTISCH GEPLANT (SHA-256) \(e.relative) → \(earlier.output.path)")
                            return
                        }
                    }
                }
                if !blocked {
                    let j = Job(entry:e,output:main,root:dst,alternate:false,kind:kind)
                    jobs.append(j); reserved.insert(key(main)); if e.directory { plannedDirs.insert(key(main)) } else { plannedFiles[key(main)] = e; plannedByRelative[e.relative,default:[]].append(j) }; return
                }
                kind = "NAMENSKONFLIKT"
                let root = try ensureAlternative()
                guard try parents(root,e.relative,create:false), !plannedParentConflict(root,e.relative) else { throw CopyFailure(L("Ordnerkonflikt in Ziel II: \(e.relative)", "Folder conflict in destination II: \(e.relative)")) }
                var out = root.appendingPathComponent(e.relative)
                if e.directory { if (exists(out) && !isDir(out)) || plannedFiles[key(out)] != nil { throw CopyFailure(L("Ordnerkonflikt in Ziel II: \(out.path)", "Folder conflict in destination II: \(out.path)")) } }
                else { let base = out; var n = 1; while exists(out) || reserved.contains(key(out)) { let ext = base.pathExtension; out = base.deletingLastPathComponent().appendingPathComponent(base.deletingPathExtension().lastPathComponent + "_\(n)" + (ext.isEmpty ? "" : "."+ext)); n += 1 } }
                let j = Job(entry:e,output:out,root:root,alternate:true,kind:kind)
                reserved.insert(key(out)); if e.directory { plannedDirs.insert(key(out)) } else { plannedFiles[key(out)] = e; plannedByRelative[e.relative,default:[]].append(j) }; jobs.append(j)
                }
            }
            var required: [String:Int64] = [:], available: [String:Int64] = [:]
            var capacityCache: [String:(String,Int64)] = [:]
            for j in jobs where !j.entry.directory && j.kind != "IDENTISCH GEPLANT" {
                let info: (String,Int64)
                if let cached = capacityCache[j.root.path] { info = cached } else { info = try capacity(j.root); capacityCache[j.root.path] = info }
                required[info.0,default:0] += j.entry.size; available[info.0] = info.1
            }
            for (id,bytes) in required { guard bytes <= (available[id] ?? 0) else { throw CopyFailure(L("Nicht genügend freier Speicher: benötigt \(bytes) Bytes, frei \(available[id] ?? 0) Bytes", "Insufficient space: need \(bytes) bytes, available \(available[id] ?? 0) bytes")) } }
            let newI = jobs.filter { !$0.entry.directory && !$0.alternate && $0.kind != "IDENTISCH GEPLANT" }.count, newII = jobs.filter { !$0.entry.directory && $0.alternate && $0.kind != "IDENTISCH GEPLANT" }.count
            let plannedBytes = jobs.filter { $0.kind != "IDENTISCH GEPLANT" }.reduce(Int64(0)) { $0 + $1.entry.size }
            s.analysis = L("Analyse: I \(newI), II \(newII), vorhanden \(s.existingI+s.existingII), Duplikate zwischen Quellen \(s.plannedDuplicateI+s.plannedDuplicateII), geplant \(ByteCountFormatter.string(fromByteCount: plannedBytes, countStyle: .file))", "Analysis: I \(newI), II \(newII), existing \(s.existingI+s.existingII), duplicates across sources \(s.plannedDuplicateI+s.plannedDuplicateII), planned \(ByteCountFormatter.string(fromByteCount: plannedBytes, countStyle: .file))")
            try record(s.analysis); update(s); try flag.check()
            total = jobs.reduce(0) { $0 + $1.entry.size * 2 }; started = Date(); report(L("Kopieren beginnt …", "Starting copy …"),force:true)
            let grouped = Dictionary(grouping: jobs, by: { $0.entry.source.path })
            for (i, src) in roots.enumerated() {
                let batch = grouped[src.path] ?? []; sourceStart = done; sourceTotal = batch.reduce(0) { $0 + $1.entry.size * 2 }
                s.sourceLabel = L("Quelle \(i+1) von \(roots.count): \(src.lastPathComponent)", "Source \(i+1) of \(roots.count): \(src.lastPathComponent)"); s.sourceFraction = 0
                try record("BEGINN QUELLE \(src.path)"); report(L("Kopieren: \(src.path)", "Copying: \(src.path)"), force: true)
                for planned in batch {
                    try flag.check()
                    var j = planned
                    let before = done; let copiedBefore = copiedBytes
                    var attempts = 0
                    while true {
                        do {
                            if let match = try existingMatch(j.entry, root: dst, numbered: false) {
                                try skipExisting(j.entry, match, primary: true); done += j.entry.size * 2; break
                            }
                            if let match = try existingMatch(j.entry, root: alt) {
                                try skipExisting(j.entry, match); done += j.entry.size * 2; break
                            }
                            guard j.kind != "IDENTISCH GEPLANT" else { throw CopyFailure(L("Geplantes Duplikat nicht mehr identisch oder Ziel fehlt: \(j.entry.relative). Bitte Auftrag fortsetzen.", "Planned duplicate no longer matches or destination missing: \(j.entry.relative). Please resume the job.")) }
                            try autoreleasepool { try copy(j) }; break
                        }
                        catch is LateCollision {
                            done = before; copiedBytes = copiedBefore
                            attempts += 1
                            guard attempts <= 100 else { throw CopyFailure(L("Zu viele laufende Zielkonflikte: \(j.entry.relative)", "Too many destination conflicts: \(j.entry.relative)")) }
                            try record("LAUFENDER ZIELKONFLIKT \(j.output.path)")
                            if let match = try existingMatch(j.entry, root: dst, numbered: false) { try skipExisting(j.entry, match, primary: true); done += j.entry.size * 2; break }
                            if let match = try existingMatch(j.entry, root: alt) { try skipExisting(j.entry, match); done += j.entry.size * 2; break }
                            let root = try ensureAlternative()
                            guard try parents(root,j.entry.relative,create:false) else { throw CopyFailure(L("Ordnerkonflikt in Ziel II: \(j.entry.relative)", "Folder conflict in destination II: \(j.entry.relative)")) }
                            let base = root.appendingPathComponent(j.entry.relative)
                            var out = base; var n = 1
                            while exists(out) || reserved.contains(key(out)) {
                                try flag.check()
                                let ext = base.pathExtension
                                out = base.deletingLastPathComponent().appendingPathComponent(base.deletingPathExtension().lastPathComponent + "_\(n)" + (ext.isEmpty ? "" : "."+ext)); n += 1
                            }
                            let (_,free) = try capacity(root)
                            guard free >= j.entry.size else { throw CopyFailure(L("Nicht genügend Speicher in Ziel II: \(j.entry.relative)", "Not enough space in destination II: \(j.entry.relative)")) }
                            reserved.insert(key(out))
                            j = Job(entry:j.entry,output:out,root:root,alternate:true,kind:"LAUFENDER KONFLIKT")
                            try record("UMGELEITET \(j.entry.relative) → \(out.path)")
                            report(L("Zielkonflikt – weiter nach Ziel II: \(j.entry.relative)", "Destination conflict – continuing in destination II: \(j.entry.relative)"),force:true)
                        }
                        catch is CancellationError { throw CancellationError() }
                        catch { s.errors += 1; try record("FEHLER \(j.entry.relative): \(error.localizedDescription)"); throw error }
                    }
                }
                s.sourceFraction = 1; update(s); try record("ENDE QUELLE \(src.path)")
            }
            manifest?.finished = true; try saveManifest()
            let fileCount = entries.filter { !$0.directory }.count
            var notices: [String] = []
            if fileCount > 0 && s.existingI + s.existingII == fileCount { notices.append(L("Alle Dateien sind bereits vorhanden. Es wurde nichts erneut kopiert.", "All files already exist. Nothing was copied again.")) }
            if s.existingI > 0 { notices.append(L("\(s.existingI) Dateien waren bereits in Ziel I vorhanden und wurden übersprungen.", "\(s.existingI) files already existed in destination I and were skipped.")) }
            if fileCount > 0 && s.existingII == fileCount { notices.append(L("Alle Dateien sind bereits in Ziel II vorhanden. Es wurde nichts erneut kopiert.", "All files already exist in destination II. Nothing was copied again.")) }
            else if s.existingII > 0 { notices.append(L("\(s.existingII) Dateien waren bereits in Ziel II vorhanden und wurden übersprungen.", "\(s.existingII) files already existed in destination II and were skipped.")) }
            if s.alternate > 0 { notices.append(L("\(s.alternate) Dateien automatisch nach Ziel II kopiert.", "\(s.alternate) files automatically copied to destination II.")) }
            if fileCount == 0 { notices.append(L("Keine Dateien gefunden.", "No files found.")) }
            if s.alternate == 0 { notices.append(L("Keine neuen Dateien für Ziel II. ", "No new files for destination II. ") + (isDir(alt) ? L("Ordner bereits vorhanden.", "Folder already exists.") : L("Ordner _II nicht erforderlich und nicht angelegt.", "_II folder not required and not created."))) }
            notices.insert(L("Auftrag abgeschlossen: \(fileCount) Dateien erfasst, \(s.primary) neu in Ziel I, \(s.alternate) neu in Ziel II, \(s.existingI+s.existingII) identisch übersprungen, \(s.resumed) wiederaufgenommen.", "Job completed: \(fileCount) files scanned, \(s.primary) new in I, \(s.alternate) new in II, \(s.existingI+s.existingII) identical skipped, \(s.resumed) resumed."), at: 0)
            s.completionNotice = notices.joined(separator: "\n\n")
            try record("FERTIG Ziel I=\(s.primary) Ziel II=\(s.alternate) geprüft=\(s.verified) identisch=\(s.identical) bereitsI=\(s.existingI) bereitsII=\(s.existingII)"); s.fraction = 1; s.eta = "0 s"; s.speed = "–"; s.status = s.completionNotice ?? L("Fertig – alle kopierten Dateien überprüft.", "Done – all copied files verified."); update(s)
        } catch is CancellationError { try? record("ABGEBROCHEN"); s.status = L("Abgebrochen. Bereits geprüfte Dateien bleiben erhalten.", "Cancelled. Verified files are retained."); s.speed = "–"; s.eta = "–"; update(s) }
        catch { try? record("ABBRUCH \(error.localizedDescription)"); s.errors = max(1,s.errors); s.speed = "–"; s.eta = "–"; s.status = L("Nicht vollständig: \(error.localizedDescription)", "Incomplete: \(error.localizedDescription)"); update(s) }
    }
}
