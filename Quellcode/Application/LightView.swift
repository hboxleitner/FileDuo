import CardCopyKit
import Combine
import SwiftUI
import QuickLook
import Quartz
import Darwin
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import UserNotifications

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
    @ObservedObject var explorer: ExplorerStore
    @AppStorage(PilotLanguage.key) private var language = "de"
    @AppStorage("FolderCopyLight.Appearance") private var appearanceRaw = AppAppearance.system.rawValue
    @ObservedObject var hostGate: HostGate
    private var section: AppSection { hostGate.section }
    private var cardBusy: Bool { hostGate.cardBusy }
    @State private var cardVisited = false
    private var activity: HostActivity { HostActivity(transferRunning: store.running, transferPreview: store.previewRunning, explorerBusy: explorer.busy, cardCopyBusy: cardBusy) }
    @State private var foreignBusy = false
    @State private var jobDetails = false
    private var backgroundSection: AppSection? {
        if activity.transferRunning || activity.transferPreview { return section == .light ? nil : .light }
        if activity.explorerBusy { return section == .explorer ? nil : .explorer }
        if activity.cardCopyBusy { return section == .cardCopy ? nil : .cardCopy }
        return nil
    }
    private func pollExternalLock() {
        guard !activity.hasWork else { if foreignBusy { foreignBusy = false }; return }
        let lease = SuiteOperationLease.acquire()
        let locked = lease == nil
        if foreignBusy != locked { foreignBusy = locked }
        withExtendedLifetime(lease) {}
    }
    @ViewBuilder private var backgroundJobDock: some View {
        if let owner = backgroundSection {
            let progress = owner == .light ? fraction : owner == .explorer ? explorer.progress : hostGate.cardStatus.fraction
            let message = owner == .light ? (store.previewRunning ? store.previewText : store.progress.message) : owner == .explorer ? explorer.status : hostGate.cardStatus.status
            let isPaused = (owner == .light && store.paused) || (owner == .cardCopy && hostGate.cardStatus.paused)
            let safeProgress = progress.isFinite ? min(1, max(0, progress)) : 0
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label(owner.rawValue + EN(" · Auftrag aktiv", " · Job active"), systemImage: "arrow.triangle.2.circlepath").font(.caption.weight(.medium))
                    Spacer()
                    if (owner == .light && store.running && store.progress.total > 0) || (owner == .explorer && explorer.copyRunning && explorer.copyTotal > 0) || (owner == .cardCopy && progress > 0) {
                        Text("\(Int(safeProgress * 100)) %").font(.caption.monospacedDigit())
                    }
                    Button { jobDetails.toggle() } label: { Image(systemName: jobDetails ? "chevron.down" : "chevron.up") }.buttonStyle(.plain).help(EN("Auftragsdetails", "Job details"))
                }
                if (owner == .light && store.running && store.progress.total > 0) || (owner == .explorer && explorer.copyRunning && explorer.copyTotal > 0) || (owner == .cardCopy && progress > 0) {
                    ProgressView(value: safeProgress).tint(isPaused ? Color.orange : Color.green)
                } else { ProgressView().controlSize(.small) }
                if jobDetails {
                    Text(L(message)).font(.caption).lineLimit(2)
                    if owner == .cardCopy {
                        Text((hostGate.cardStatus.paused ? EN("Pause angefordert / pausiert", "Pause requested / paused") : hostGate.cardStatus.speed + " · " + EN("Restzeit: ", "Time remaining: ") + hostGate.cardStatus.eta)).font(.caption).foregroundStyle(.secondary)
                    } else if owner == .explorer {
                        Text(explorer.currentItem).font(.caption).lineLimit(1).truncationMode(.middle)
                        if explorer.copyRunning && explorer.copyTotal > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: explorer.copyBytes, countStyle: .file) + " / " + ByteCountFormatter.string(fromByteCount: explorer.copyTotal, countStyle: .file) + EN(" verarbeitet", " processed")).font(.caption).foregroundStyle(.secondary)
                        }
                    } else if store.running && store.progress.total > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: store.progress.bytes, countStyle: .file) + " / " + ByteCountFormatter.string(fromByteCount: store.progress.total, countStyle: .file) + EN(" verarbeitet", " processed")).font(.caption).foregroundStyle(.secondary)
                        Text(store.progress.current).font(.caption).lineLimit(1).truncationMode(.middle)
                    }
                    Text(EN("Steuerung im jeweiligen Bereich.", "Controls are in the corresponding workspace.")).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        } else if foreignBusy {
            Label(EN("Anderer Auftrag aktiv oder Auftragssperre nicht verfügbar.", "Another job is active or the operation lock is unavailable."), systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
        }
    }
    private var sectionSelection: Binding<AppSection> {
        Binding(get: { section }, set: { next in
            if next == .cardCopy { cardVisited = true }
            hostGate.section = next
        })
    }
    @State private var details = true
    @State private var targetSelected = false
    @State private var pasteTarget = false
    @State private var pasteMonitor: Any? = nil
    @State private var leftCopiedPath: UUID? = nil
    @State private var rightCopiedPath: UUID? = nil
    @State private var leftSearch = ""
    @StateObject private var preview = ExplorerPreview()
    @State private var activeLeft = true
    @State private var leftAnchor: String?
    @State private var rightAnchor: String?
    @State private var leftLead: String?
    @State private var rightLead: String?
    private struct ScrollRequest: Equatable { let path: String; let id = UUID() }
    @State private var leftScrollRequest: ScrollRequest?
    @State private var rightScrollRequest: ScrollRequest?
    private func selectRow(_ path: String, left: Bool, ordered: [ExplorerEntry], modifiers: NSEvent.ModifierFlags, scroll: Bool = false) {
        activateFileRow(left: left)
        let current = left ? explorer.leftSelection : explorer.rightSelection
        let result = ExplorerSelectionPolicy.select(current, clicked: path, ordered: ordered,
            anchor: left ? leftAnchor : rightAnchor, command: modifiers.contains(.command), shift: modifiers.contains(.shift))
        if left {
            if explorer.leftSelection != result.paths { explorer.leftSelection = result.paths }
            leftAnchor = result.anchor; leftLead = result.lead
            if scroll { leftScrollRequest = ScrollRequest(path: path) }
        } else {
            if explorer.rightSelection != result.paths { explorer.rightSelection = result.paths }
            rightAnchor = result.anchor; rightLead = result.lead
            if scroll { rightScrollRequest = ScrollRequest(path: path) }
        }
    }
    @StateObject private var dragContext = ExplorerDragContext()
    private let internalDragType = "local.foldercopy.light.internal-copy"
    private func dragFailed(_ detail: String) -> Bool {
        explorer.failed = true; explorer.status = EN("Drag & Drop fehlgeschlagen", "Drag & Drop failed"); explorer.info = detail
        return false
    }
    private func makeDrag(_ entry: ExplorerEntry, left: Bool) -> ExplorerRowDragPayload? {
        guard section == .explorer, !store.running, !store.previewRunning, !cardBusy, !explorer.busy, explorer.pendingCopy == nil,
              let pane = left ? explorer.leftLoaded : explorer.rightLoaded,
              pane == (left ? explorer.leftPath : explorer.rightPath),
              let mount = left ? explorer.leftMount : explorer.rightMount else {
            _ = dragFailed(EN("Laufwerk nicht bereit oder anderer Auftrag aktiv.", "Volume not ready or another job active.")); return nil
        }
        let selected = left ? explorer.leftSelection : explorer.rightSelection
        let paths = selected.contains(entry.url.path) ? previewEntries(left: left).filter { selected.contains($0.url.path) }.map { $0.url.path }.sorted() : [entry.url.path]
        guard !paths.isEmpty else { return nil }
        let session = ExplorerDragTicket(paths: paths, left: left, pane: pane, mount: mount)
        dragContext.current = session
        activeLeft = left
        return ExplorerRowDragPayload(token: session.token, fileURL: !entry.isDirectory && paths.count == 1 ? entry.url : nil, icon: ExplorerIcons.shared.icon(entry))
    }
    private func finishDrag(_ token: String, accepted: Bool) {
        // Do not discard an accepted token: the asynchronous identity checks are still running.
        if dragContext.current?.token == token, !dragContext.claimed, !dragContext.transportPending { dragContext.current = nil }
    }
    private func acceptDrag(_ providers: [NSItemProvider], left: Bool, folder: ExplorerEntry? = nil) -> Bool {
        guard !dragContext.claimed, !dragContext.transportPending,
              let session = dragContext.current, let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(internalDragType) }) else { return false }
        dragContext.transportPending = true
        let option = NSEvent.modifierFlags.contains(.option)
        _ = provider.loadDataRepresentation(forTypeIdentifier: internalDragType) { data, error in
            DispatchQueue.main.async {
                guard dragContext.current === session else { return }
                guard let data, let token = String(data: data, encoding: .utf8), token == session.token else {
                    dragContext.current = nil; _ = dragFailed(error?.localizedDescription ?? EN("Ungültiger Drag-Auftrag", "Invalid drag request")); return
                }
                dragContext.transportPending = false
                if !acceptToken(token, left: left, folder: folder, option: option, headerCopy: true) { dragContext.current = nil }
            }
        }
        return true
    }
    private func acceptToken(_ token: String, left: Bool, folder: ExplorerEntry?, option: Bool, headerCopy: Bool = false) -> Bool {
        guard let session = dragContext.current, session.token == token, !dragContext.claimed else { return false }
        guard section == .explorer, !cardBusy, !store.running, !store.previewRunning, !explorer.busy, explorer.pendingCopy == nil else {
            return dragFailed(EN("Anderer Auftrag aktiv oder Wiederaufnahme erforderlich.", "Another job is active or recovery is required."))
        }
        guard !headerCopy || session.sourceLeft != left else { return dragFailed(EN("Bitte einen Zielordner wählen.", "Choose a destination folder.")) }
        let pane = left ? explorer.leftPath : explorer.rightPath
        let destination = folder?.url ?? URL(fileURLWithPath: pane, isDirectory: true)
        guard (left ? explorer.leftLoaded : explorer.rightLoaded) == pane,
              let mount = left ? explorer.leftMount : explorer.rightMount,
              folder == nil || (folder?.isDirectory == true && destination.deletingLastPathComponent().path == pane) else {
            return dragFailed(EN("Zielordner nicht bereit oder inzwischen geändert.", "Destination not ready or changed."))
        }
        guard ExplorerNASDropPolicy.safePaneDrop(session.paths, target: destination.path) else {
            return dragFailed(EN("Ungültiges Verschiebeziel (gleicher oder untergeordneter Ordner).", "Invalid move destination (same folder or descendant)."))
        }
        let copy = headerCopy || option
        guard copy || session.sourceMount == mount else {
            return dragFailed(EN("Verschieben zwischen verschiedenen Laufwerken nicht unterstützt. Mit ⌥ kopieren; Quellen bleiben erhalten.", "Moving across volumes is not supported. Hold Option to copy; sources are retained."))
        }
        dragContext.claimed = true
        explorer.failed = false; explorer.status = EN("Drag & Drop wird geprüft …", "Checking drag & drop …"); explorer.info = EN("Quelle und Ziel werden geprüft.", "Checking source and destination.")
        session.prepare(destination: destination, mount: mount) { result in
            DispatchQueue.main.async {
                guard dragContext.current === session else { return }
                dragContext.current = nil
                guard section == .explorer, !cardBusy, !store.running, !store.previewRunning, !explorer.busy, explorer.pendingCopy == nil,
                      (left ? explorer.leftPath : explorer.rightPath) == pane,
                      (left ? explorer.leftLoaded : explorer.rightLoaded) == pane,
                      (session.sourceLeft ? explorer.leftLoaded : explorer.rightLoaded) == session.sourcePane else {
                    _ = dragFailed(EN("Ansicht oder Auftragsstatus geändert. Nichts verschoben.", "View or job status changed. Nothing moved.")); return
                }
                switch result {
                case .failure(let error): _ = dragFailed(error.localizedDescription)
                case .success(let prepared):
                    if copy { explorer.startCopy(paths: session.paths, destinationLeft: left, folder: folder?.url) }
                    else { explorer.moveDropped(paths: session.paths, destination: destination, left: left, expectedMount: prepared.mount, sourceIDs: prepared.sourceIDs, targetID: prepared.targetID) }
                }
            }
        }
        return true
    }
    private func paneDropSurface(left: Bool, tint: Color, loaded: String?, path: String) -> some View {
        ExplorerNativePaneDrop(path: path, type: internalDragType, tint: tint,
            enabled: loaded == path && !explorer.busy && !store.running && !store.previewRunning && !cardBusy && explorer.pendingCopy == nil,
            acceptsToken: { token in
                guard section == .explorer, let session = dragContext.current, session.token == token,
                      !dragContext.claimed, !dragContext.transportPending else { return false }
                return session.sourcePane != path
            }, drop: { token, option in acceptToken(token, left: left, folder: nil, option: option) })
            .frame(maxWidth: .infinity)
    }
    private func rowSurface(_ entry: ExplorerEntry, left: Bool, ordered: [ExplorerEntry], tint: Color, loaded: String?, path: String, grid: Bool = false) -> some View {
        ExplorerNativeRow(path: entry.url.path, type: internalDragType, isFolder: entry.isDirectory, tint: tint, grid: grid,
            enabled: !explorer.busy && loaded == path,
            selected: { (left ? explorer.leftSelection : explorer.rightSelection).contains(entry.url.path) },
            select: { flags in selectRow(entry.url.path, left: left, ordered: ordered, modifiers: flags) },
            open: { activeLeft = left; explorer.open(entry, left: left) },
            beginDrag: { makeDrag(entry, left: left) }, finishDrag: { finishDrag($0, accepted: $1) },
            acceptsToken: { token in section == .explorer && !explorer.busy && dragContext.current?.token == token && !dragContext.claimed },
            drop: { token, option in acceptToken(token, left: left, folder: entry, option: option) },
            menuCommands: { rowMenu(entry, left: left, ordered: ordered, loaded: loaded, path: path) })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func rowMenu(_ entry: ExplorerEntry, left: Bool, ordered: [ExplorerEntry], loaded: String?, path: String) -> [ExplorerRowMenuCommand] {
        let mutable = !store.running && !explorer.busy && loaded == path
        return [
            ExplorerRowMenuCommand(title: L("Öffnen"), action: { explorer.open(entry, left: left) }),
            ExplorerRowMenuCommand(title: L("Umbenennen"), enabled: mutable, action: { beginRename(entry, left: left) }),
            ExplorerRowMenuCommand(title: L("Pfad kopieren"), action: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.url.path, forType: .string) }),
            ExplorerRowMenuCommand(title: L("Vorschau"), action: { preview.open(entry.url, among: ordered.map { $0.url }, left: left) }),
            ExplorerRowMenuCommand(title: L("Informationen"), action: { let a = NSAlert(); a.messageText = entry.name; a.informativeText = entry.url.path + EN("\nGröße: ", "\nSize: ") + entry.sizeText + EN("\nGeändert: ", "\nModified: ") + entry.modifiedText; a.runModal() }),
            ExplorerRowMenuCommand(title: L("Im Finder zeigen"), action: { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }),
            ExplorerRowMenuCommand(title: "", separator: true),
            ExplorerRowMenuCommand(title: L("In Papierkorb verschieben"), enabled: mutable, action: {
                activeLeft = left
                let selected = left ? explorer.leftSelection : explorer.rightSelection
                explorer.trash(selected.contains(entry.url.path) ? selected : [entry.url.path], left: left)
            })
        ]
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
    // A row click explicitly activates its pane and ends a stale field editor.
    // Never resign an editor belonging to an inline rename or folder draft.
    private func activateFileRow(left: Bool) {
        activeLeft = left
        guard renameEntry == nil, folderDraftPath == nil,
              let window = NSApp.keyWindow,
              let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return }
        _ = window.makeFirstResponder(nil)
    }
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
            ZStack {
                if section == .light { lightArea }
                else if section == .explorer { explorerArea }
                if cardVisited || section == .cardCopy {
                    CardCopyTab(busy: $hostGate.cardBusy, language: language, visible: section == .cardCopy, startAllowed: !store.running && !store.previewRunning && !explorer.busy && !foreignBusy, onStatus: { if hostGate.cardStatus != $0 { hostGate.cardStatus = $0 } })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(section == .cardCopy ? 1 : 0)
                        .allowsHitTesting(section == .cardCopy)
                        .accessibilityHidden(section != .cardCopy)
                        .disabled(section != .cardCopy)
                }
            }
            backgroundJobDock
        }
        .padding(22)
        .frame(minWidth: 1120, minHeight: 720)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.locale, Locale(identifier: language == "en" ? "en" : "de"))
        .background(WindowFrameSaver())
        .onReceive(Timer.publish(every: 4, tolerance: 1, on: .main, in: .common).autoconnect()) { _ in if NSApp.isActive { pollExternalLock() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in pollExternalLock(); if section == .explorer { explorer.refreshDrives() } }
        .onChange(of: activity.hasWork) { active in if !active { jobDetails = false }; pollExternalLock() }
        .onChange(of: explorer.leftPath) { _ in dragContext.current = nil; leftAnchor = nil; leftLead = nil; leftScrollRequest = nil; if renameLeft { cancelRename() } }
        .onChange(of: explorer.rightPath) { _ in dragContext.current = nil; rightAnchor = nil; rightLead = nil; rightScrollRequest = nil; if !renameLeft { cancelRename() } }
        .onChange(of: section) { next in cancelRename(); folderDraftPath = nil; preview.close(); dragContext.current = nil; explorer.setWorkspaceVisible(next == .explorer) }
        .onChange(of: explorer.showHidden) { _ in explorer.refreshBoth() }
        .onAppear {
            if section == .cardCopy { cardVisited = true }
            explorer.setWorkspaceVisible(section == .explorer)
            pollExternalLock()
            explorer.onCopyRecord = { [weak store = store] record in store?.addHistory(record) }
            // Delayed callbacks must not start work after leaving their tab.
            explorer.canStartMutation = { [weak store = store, weak hostGate = hostGate] in hostGate?.section == .explorer && hostGate?.cardBusy == false && store?.running == false && store?.previewRunning == false }
            store.canStartWork = { [weak explorer = explorer, weak hostGate = hostGate] in hostGate?.section == .light && hostGate?.cardBusy == false && explorer?.busy == false }
            if pasteMonitor == nil {
                pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    let consumed = MainActor.assumeIsolated { () -> Bool in
                        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                        let shortcutFlags = flags.intersection([.command, .control, .option, .shift])
                        if section == .explorer, preview.visible, shortcutFlags == .command, event.charactersIgnoringModifiers?.lowercased() == "o" { preview.openCurrent(); return true }
                        if section == .explorer, preview.visible, shortcutFlags == [.command, .control], event.charactersIgnoringModifiers?.lowercased() == "f" { preview.toggleFullScreen(); return true }
                        if section == .explorer, preview.visible, shortcutFlags.isEmpty, (event.keyCode == 49 || event.keyCode == 53) {
                            if !event.isARepeat { preview.close() }
                            return true
                        }
                        if section == .explorer, preview.visible, shortcutFlags.isEmpty, [123, 124, 125, 126].contains(event.keyCode) {
                            if let url = preview.step(event.keyCode == 123 || event.keyCode == 126 ? -1 : 1) {
                                if preview.sideLeft { explorer.leftSelection = [url.path] } else { explorer.rightSelection = [url.path] }
                            }
                            return true
                        }
                        // Handle Command-Backspace explicitly before the generic shortcuts.
                        if section == .explorer,
                           ExplorerTrashShortcut.matches(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, commandOnly: shortcutFlags == .command) {
                            guard let window = event.window ?? NSApp.keyWindow, window.isKeyWindow,
                                  !advancedSearchShown, !favoritesShown, !explorer.busy, !store.running else { return false }
                            let editing = window.firstResponder is NSTextView || window.firstResponder is NSTextField || renameEntry != nil || folderDraftPath != nil
                            let selected = activeLeft ? explorer.leftSelection : explorer.rightSelection
                            // Only visible selected entries in the active pane may be trashed.
                            let visibleSelection = Set(previewEntries(left: activeLeft).map { $0.url.path }).intersection(selected)
                            guard ExplorerTrashShortcut.permits(textEditing: editing, modal: NSApp.modalWindow != nil || window.attachedSheet != nil, preview: preview.visible, repeated: event.isARepeat, hasSelection: !visibleSelection.isEmpty) else { return false }
                            explorer.trash(visibleSelection, left: activeLeft, confirm: false)
                            return true
                        }
                        if !advancedSearchShown, !favoritesShown, event.window?.isKeyWindow == true, section == .explorer, !explorer.busy, !store.running, !(event.window?.firstResponder is NSTextView), NSApp.modalWindow == nil {
                            let mods = flags.intersection([.command, .control, .option, .shift])
                            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
                            let selected = activeLeft ? explorer.leftSelection : explorer.rightSelection
                            let entries = activeLeft ? explorer.leftEntries : explorer.rightEntries
                            let search = activeLeft ? leftSearch : rightSearch
                            let needsItems = (mods == .command && (key == "c" || event.keyCode == 125)) || (mods.isEmpty && [36, 76].contains(event.keyCode))
                            let items = needsItems ? explorer.selectedEntries(left: activeLeft) : []
                            if mods == .command || mods == .control {
                                if key == "a" {
                                    let all = Set(entries.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }.map { $0.url.path })
                                    if activeLeft { explorer.leftSelection = all } else { explorer.rightSelection = all }; return true
                                }
                            }
                            if mods == .command {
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
                            if (mods.isEmpty || mods == .shift),
                               ((activeLeft ? leftGrid : rightGrid) ? [123, 124, 125, 126] : [125, 126]).contains(event.keyCode) {
                                let ordered = previewEntries(left: activeLeft)
                                let step = (event.keyCode == 123 || event.keyCode == 126) ? -1 : 1
                                if let next = ExplorerSelectionPolicy.next(ordered, current: selected, lead: activeLeft ? leftLead : rightLead, step: step) {
                                    selectRow(next, left: activeLeft, ordered: ordered, modifiers: mods, scroll: true)
                                }
                                return true
                            }
                            if mods.isEmpty, key.count == 1, let character = key.first, character.isLetter || character.isNumber {
                                let ordered = previewEntries(left: activeLeft)
                                let start = ordered.firstIndex { selected.contains($0.url.path) }.map { $0 + 1 } ?? 0
                                let match = ordered.dropFirst(start).first { $0.name.lowercased().hasPrefix(key) } ?? ordered.prefix(start).first { $0.name.lowercased().hasPrefix(key) }
                                if let match { selectRow(match.url.path, left: activeLeft, ordered: ordered, modifiers: [], scroll: true); return true }
                            }
                            if mods.isEmpty, event.keyCode == 53 { if activeLeft { explorer.leftSelection.removeAll(); leftAnchor = nil; leftLead = nil } else { explorer.rightSelection.removeAll(); rightAnchor = nil; rightLead = nil }; return true }
                        }
                        guard event.window?.isKeyWindow == true, section == .light, !locked, event.charactersIgnoringModifiers?.lowercased() == "v", flags.intersection([.command, .control, .option, .shift]) == .command || flags.intersection([.command, .control, .option, .shift]) == .control else { return false }
                        store.pasteSources(asTarget: pasteTarget)
                        return true
                    }
                    return consumed ? nil : event
                }
            }
        }
        .onDisappear {
            store.canStartWork = { false }; explorer.canStartMutation = { false }
            preview.close(); if let monitor = pasteMonitor { NSEvent.removeMonitor(monitor); pasteMonitor = nil }
        }
        .sheet(isPresented: $favoritesShown) { FavoriteManager(store: explorer) }
        .sheet(isPresented: $advancedSearchShown) {
            let left = advancedSearchLeft ?? true
            ExplorerSearchSheet(root: left ? explorer.leftPath : explorer.rightPath, hidden: explorer.showHidden) { url in
                if left { leftSearch = ""; explorer.leftPath = url.deletingLastPathComponent().path } else { rightSearch = ""; explorer.rightPath = url.deletingLastPathComponent().path }
                explorer.refresh(sideLeft: left, selectPath: url.path)
            }
        }
        .alert(L(store.outcome?.title ?? "Kopiervorgang beendet"), isPresented: Binding(get: { section == .light && store.showCompletion }, set: { store.showCompletion = $0 })) {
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
                    Text("File Management & Transfer · 3.1").font(.caption).foregroundStyle(.secondary)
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
            Picker(L("Ansicht"), selection: sectionSelection) {
                ForEach(AppSection.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 405)
                .fastHelp(EN("Zwischen File Transfer, File Explorer und CardCopy wechseln", "Switch between File Transfer, File Explorer and CardCopy"))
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
                            .disabled(!store.previewRunning && (locked || explorer.busy || cardBusy || foreignBusy || store.sources.isEmpty || store.target.isEmpty))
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
            GeometryReader { geometry in
                let paneWidth = max(0, (geometry.size.width - 8) / 2)
                HStack(spacing: 8) {
                    explorerPane(title: L("Links"), tint: .blue, path: $explorer.leftPath, entries: explorer.leftEntries, selection: $explorer.leftSelection, sideLeft: true).frame(width: paneWidth).clipped()
                    explorerPane(title: L("Rechts"), tint: .green, path: $explorer.rightPath, entries: explorer.rightEntries, selection: $explorer.rightSelection, sideLeft: false).frame(width: paneWidth).clipped()
                }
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
                        Button(L("Fortsetzen")) { explorer.resumeCopy() }.disabled(explorer.cleanupPending || cardBusy || store.previewRunning || foreignBusy)
                        Button { explorer.cleanInterruptedCopy() } label: { Label(L("Aufräumen"), systemImage: "trash") }
                            .buttonStyle(.borderedProminent).tint(.orange).disabled(cardBusy || store.previewRunning || foreignBusy)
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
        let panelLease = SuiteOperationLease.acquire(); defer { withExtendedLifetime(panelLease) {} }
        let panel = NSOpenPanel()
        panel.canCreateDirectories = panelLease != nil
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
        let sizeWidth = max(48, min(170, sizeBinding.wrappedValue))
        let addedWidth = max(48, min(170, addedBinding.wrappedValue))
        let modifiedWidth = max(48, min(170, modifiedBinding.wrappedValue))
        let measured = sideLeft ? explorer.leftMeasured : explorer.rightMeasured
        let measuring = sideLeft ? explorer.leftMeasure != nil : explorer.rightMeasure != nil
        let selectedEntries = explorer.selectedEntries(left: sideLeft)
        let selectedBytes = selectedEntries.compactMap { measured[$0.url.path] ?? $0.size }.reduce(Int64(0), +)
        let unknown = selectedEntries.filter { measured[$0.url.path] == nil && $0.size == nil }.count
        let measureStatus = sideLeft ? explorer.leftMeasureStatus : explorer.rightMeasureStatus
        let displayedMeasureStatus = measureStatus.isEmpty && selectedEntries.contains(where: { $0.isDirectory && measured[$0.id] != nil }) ? "Zwischengespeicherte Momentaufnahme" : measureStatus

        let visible = explorer.visibleEntries(left: sideLeft, query: search.wrappedValue, sort: sort.wrappedValue)
        return VStack(alignment: .leading, spacing: 0) {
            explorerHeader(title: title, tint: tint, left: sideLeft)
                .onDrop(of: [internalDragType], isTargeted: nil) { providers in acceptDrag(providers, left: sideLeft) }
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
                    ScrollViewReader { proxy in
                    GeometryReader { viewport in
                    ScrollView {
                    VStack(spacing: 0) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], spacing: 8) {
                        ForEach(visible, id: \.url.path) { entry in
                            VStack(spacing: 5) {
                                if thumbnails.wrappedValue { ExplorerThumbnail(entry: entry, enabled: true).frame(width: 48, height: 48) }
                                else { Image(nsImage: ExplorerIcons.shared.icon(entry)).resizable().frame(width: 32, height: 32) }
                                if isRenaming(entry, left: sideLeft) { renameField() } else { Text(entry.name).font(.caption).lineLimit(2) }
                                Color.clear.frame(height: 28)
                            }.frame(maxWidth: .infinity, minHeight: 108, maxHeight: 108)
                            .background(selection.wrappedValue.contains(entry.url.path) ? (activeLeft == sideLeft ? tint : Color.secondary).opacity(0.20) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                            .overlay { if !isRenaming(entry, left: sideLeft) { rowSurface(entry, left: sideLeft, ordered: visible, tint: tint, loaded: loaded, path: path.wrappedValue, grid: true) } }
                            .overlay(alignment: .bottom) {
                                if selection.wrappedValue.contains(entry.url.path) && !isRenaming(entry, left: sideLeft) {
                                    Button { activeLeft = sideLeft; explorer.trash(selection.wrappedValue.contains(entry.url.path) ? selection.wrappedValue : [entry.url.path], left: sideLeft) } label: {
                                        Image(systemName: "trash.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.red)
                                            .frame(width: 30, height: 28).background(Color.red.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                                    }.buttonStyle(.borderless).disabled(store.running || loaded != path.wrappedValue).help(L("Alle ausgewählten Einträge in den Papierkorb verschieben"))
                                }
                            }
                            .accessibilityAddTraits(selection.wrappedValue.contains(entry.url.path) ? .isSelected : [])
                            .accessibilityAction { selectRow(entry.url.path, left: sideLeft, ordered: visible, modifiers: []) }
                            .id(entry.url.path)
                        }
                    }
                    paneDropSurface(left: sideLeft, tint: tint, loaded: loaded, path: path.wrappedValue)
                        .frame(height: CGFloat(ExplorerNASDropPolicy.blankDropHeight(viewport: Double(viewport.size.height), itemCount: visible.count, columns: max(1, Int((viewport.size.width + 8) / 96)), rowHeight: 108, spacing: 8)))
                    }
                    }
                    }
                    .onChange(of: sideLeft ? leftScrollRequest : rightScrollRequest) { request in
                        if let request { proxy.scrollTo(request.path) }
                    }
                    }
                } else {
                HStack(spacing: 10) {
                    sortHeader(.name, sort: sort, tint: tint).frame(maxWidth: .infinity, alignment: .leading)
                    sortHeader(.size, sort: sort, tint: tint).frame(width: sizeWidth, alignment: .trailing).overlay(alignment: .leading) { ExplorerResizeHandle(width: sizeBinding, maximum: max(48, min(170, 340 - addedWidth - modifiedWidth))) }
                    sortHeader(.added, sort: sort, tint: tint).frame(width: addedWidth, alignment: .leading).overlay(alignment: .leading) { ExplorerResizeHandle(width: addedBinding, maximum: max(48, min(170, 340 - sizeWidth - modifiedWidth))) }
                    sortHeader(.modified, sort: sort, tint: tint).frame(width: modifiedWidth, alignment: .leading).overlay(alignment: .leading) { ExplorerResizeHandle(width: modifiedBinding, maximum: max(48, min(170, 340 - sizeWidth - addedWidth))) }
                }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 10)
                ScrollViewReader { proxy in
                GeometryReader { viewport in
                ScrollView {
                    VStack(spacing: 0) {
                    LazyVStack(spacing: 0) {
                    ForEach(IndexedExplorerEntries(visible), id: \.element.url.path) { index, entry in
                        let isSelected = selection.wrappedValue.contains(entry.id)
                        let activeSelected = isSelected && activeLeft == sideLeft
                        let rowText = activeSelected ? Color(nsColor: .alternateSelectedControlTextColor) : Color.primary
                        let mutedText = activeSelected ? rowText.opacity(0.85) : Color.secondary
                        HStack(spacing: 10) {
                            Image(nsImage: ExplorerIcons.shared.icon(entry)).resizable().frame(width: 18, height: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                if isRenaming(entry, left: sideLeft) { renameField() } else { Text(entry.name).lineLimit(1) }
                                Text(entry.modifiedText).font(.caption2).foregroundStyle(mutedText).lineLimit(1).truncationMode(.tail)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(entry.sizeText).font(.caption).foregroundStyle(mutedText).lineLimit(1).frame(width: sizeWidth, alignment: .trailing)
                            Text(entry.addedText).font(.caption).foregroundStyle(mutedText).lineLimit(1).frame(width: addedWidth, alignment: .leading).help(entry.addedText)
                            Text(entry.modifiedText).font(.caption).lineLimit(1).frame(width: modifiedWidth, alignment: .leading)
                        }
                        .foregroundStyle(rowText)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                        .overlay { if !isRenaming(entry, left: sideLeft) { rowSurface(entry, left: sideLeft, ordered: visible, tint: tint, loaded: loaded, path: path.wrappedValue) } }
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
                        .background(isSelected ? Color(nsColor: activeSelected ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor) : (index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.035)))
                        .id(entry.url.path)
                        .accessibilityAddTraits(selection.wrappedValue.contains(entry.url.path) ? .isSelected : [])
                        .accessibilityAction { selectRow(entry.url.path, left: sideLeft, ordered: visible, modifiers: []) }
                    }
                    }
                    paneDropSurface(left: sideLeft, tint: tint, loaded: loaded, path: path.wrappedValue)
                        .frame(height: CGFloat(ExplorerNASDropPolicy.blankDropHeight(viewport: Double(viewport.size.height), itemCount: visible.count)))
                    }
                }
                }
                .onChange(of: sideLeft ? leftScrollRequest : rightScrollRequest) { request in
                    if let request { proxy.scrollTo(request.path) }
                }
                }
                }
                if inlinePreview.wrappedValue {
                    if loaded == path.wrappedValue, selectedEntries.count == 1, let entry = selectedEntries.first, !entry.isDirectory {
                        InlineFilePreview(url: entry.url).frame(height: 180).clipShape(RoundedRectangle(cornerRadius: 8))
                    } else { Text(L("Eine Datei für die Vorschau auswählen")).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 180) }
                }
                HStack(spacing: 8) {
                    if measuring || (sideLeft ? explorer.leftMeasureStatus : explorer.rightMeasureStatus).hasPrefix("Berechnung vorbereitet") {
                        ProgressView().controlSize(.small)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("Gesamtgröße der Auswahl")).font(.caption).foregroundStyle(.secondary)
                        Text(L(displayedMeasureStatus))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).help(L(displayedMeasureStatus))
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(selection.wrappedValue.isEmpty ? "—" : ByteCountFormatter.string(fromByteCount: selectedBytes, countStyle: .file))
                            .font(.title3.bold().monospacedDigit()).foregroundStyle(tint)
                        if unknown > 0 { Text(EN("\(unknown) Größen unbekannt · Teilsumme", "\(unknown) unknown sizes · subtotal")).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }.frame(height: 40).padding(9).background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                if let used = sideLeft ? explorer.leftUsed : explorer.rightUsed { ProgressView(value: used).tint(tint).help(L("Belegter Speicherplatz")) }
                Text(L(sideLeft ? explorer.leftSpace : explorer.rightSpace)).font(.caption).foregroundStyle(.secondary)
                Text(EN("\(selection.wrappedValue.count) ausgewählt · \(visible.count) sichtbar", "\(selection.wrappedValue.count) selected · \(visible.count) visible")).font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
        }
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
        .disabled(explorer.busy || explorer.pendingCopy != nil || store.running || store.previewRunning || cardBusy || foreignBusy || (left ? explorer.leftSelection.isEmpty : explorer.rightSelection.isEmpty) || explorer.leftLoaded != explorer.leftPath || explorer.rightLoaded != explorer.rightPath)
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
            .disabled(!store.running && (!ready || cardBusy || explorer.busy || foreignBusy || store.previewRunning))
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
