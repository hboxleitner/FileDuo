import SwiftUI
import AppKit

// Native mouse and dragging surface, rendered above the noninteractive row content
// and below the SwiftUI trash button. Inline text editing uses no surface.
struct ExplorerRowDragPayload {
    let token: String
    let fileURL: URL?
    let icon: NSImage
}

struct ExplorerRowMenuCommand {
    let title: String
    var enabled = true
    var separator = false
    var action: () -> Void = {}
}

@MainActor struct ExplorerNativeRow: NSViewRepresentable {
    let path: String
    let type: String
    let isFolder: Bool
    let tint: Color
    let grid: Bool
    let enabled: Bool
    let selected: () -> Bool
    let select: (NSEvent.ModifierFlags) -> Void
    let open: () -> Void
    let beginDrag: () -> ExplorerRowDragPayload?
    let finishDrag: (String, Bool) -> Void
    let acceptsToken: (String) -> Bool
    let drop: (String, Bool) -> Bool
    let menuCommands: () -> [ExplorerRowMenuCommand]

    func makeNSView(context: Context) -> ExplorerNativeRowView {
        let view = ExplorerNativeRowView(frame: .zero)
        view.configure(self)
        return view
    }
    func updateNSView(_ nsView: ExplorerNativeRowView, context: Context) { nsView.configure(self) }
}

@MainActor final class ExplorerNativeRowView: NSView, NSDraggingSource {
    private var config: ExplorerNativeRow?
    private var startPoint: NSPoint?
    private var collapseOnMouseUp = false
    private var startedDrag = false
    private var activeDragToken: String?
    private var activeDragEnd: ((String, Bool) -> Void)?
    private var menuActions: [() -> Void] = []
    private var highlighted = false
    private var registeredType: String?
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        // The original SwiftUI trash button sits above the native row surface.
        // Exclude its exact hit area even if the hosting view's native children
        // are considered before SwiftUI overlays.
        guard let config, config.enabled else { return nil }
        if config.selected() {
            let local = convert(point, from: superview)
            let trash = NSRect(x: bounds.midX - 16, y: config.grid ? bounds.minY : bounds.midY - 14, width: 32, height: 28)
            if trash.contains(local) { return nil }
        }
        return super.hitTest(point)
    }

    func configure(_ next: ExplorerNativeRow) {
        if config?.path != next.path { clearHighlight(); startPoint = nil; collapseOnMouseUp = false }
        config = next
        let requested: String? = next.isFolder && next.enabled ? next.type : nil
        if registeredType != requested {
            unregisterDraggedTypes()
            if let requested { registerForDraggedTypes([NSPasteboard.PasteboardType(requested)]) }
            registeredType = requested
        }
        if !next.isFolder || !next.enabled { clearHighlight() }
        wantsLayer = true
        setAccessibilityElement(false)
    }

    override func mouseDown(with event: NSEvent) {
        guard let config, config.enabled else { return }
        // Move focus out of a stale path/search field before applying selection.
        _ = window?.makeFirstResponder(self)
        startPoint = convert(event.locationInWindow, from: nil)
        startedDrag = false; collapseOnMouseUp = false
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.clickCount == 2 && flags.intersection([.command, .shift, .control]).isEmpty {
            config.select([]); startPoint = nil; config.open(); return
        }
        // Keep a selected group intact when starting a drag on one of its rows.
        // A normal click without dragging collapses the group on mouse-up.
        if config.selected() && flags.intersection([.command, .shift]).isEmpty {
            collapseOnMouseUp = true
        } else { config.select(flags) }
    }

    override func mouseUp(with event: NSEvent) {
        if collapseOnMouseUp && !startedDrag && config?.enabled == true { config?.select([]) }
        startPoint = nil; collapseOnMouseUp = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !startedDrag, let startPoint, let config, config.enabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - startPoint.x, point.y - startPoint.y) >= 4 else { return }
        startedDrag = true; collapseOnMouseUp = false
        guard let payload = config.beginDrag() else { return }
        let item = NSPasteboardItem()
        guard item.setData(Data(payload.token.utf8), forType: NSPasteboard.PasteboardType(config.type)) else {
            config.finishDrag(payload.token, false); return
        }
        if let fileURL = payload.fileURL { item.setString(fileURL.absoluteString, forType: .fileURL) }
        let dragItem = NSDraggingItem(pasteboardWriter: item)
        dragItem.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32), contents: payload.icon)
        activeDragToken = payload.token; activeDragEnd = config.finishDrag
        let session = beginDraggingSession(with: [dragItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // The worker, not AppKit or an external destination, owns source removal.
        context == .withinApplication ? [.copy, .move] : .copy
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if let token = activeDragToken { activeDragEnd?(token, !operation.isEmpty) }
        activeDragToken = nil; activeDragEnd = nil; startPoint = nil; collapseOnMouseUp = false
    }

    private func localToken(_ sender: NSDraggingInfo) -> String? {
        guard let config, config.isFolder, config.enabled,
              sender.draggingSource is ExplorerNativeRowView,
              let data = sender.draggingPasteboard.data(forType: NSPasteboard.PasteboardType(config.type)),
              data.count <= 64, let token = String(data: data, encoding: .utf8), config.acceptsToken(token) else { return nil }
        return token
    }
    private func markHighlight() {
        guard !highlighted, let config else { return }
        highlighted = true
        layer?.cornerRadius = 4
        layer?.borderWidth = 2
        layer?.borderColor = NSColor(config.tint).cgColor
        layer?.backgroundColor = NSColor(config.tint).withAlphaComponent(0.13).cgColor
    }
    private func clearHighlight() {
        highlighted = false; layer?.borderWidth = 0; layer?.backgroundColor = NSColor.clear.cgColor
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard localToken(sender) != nil else { clearHighlight(); return [] }
        markHighlight()
        return NSEvent.modifierFlags.contains(.option) ? .copy : .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { clearHighlight() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { localToken(sender) != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearHighlight() }
        guard let token = localToken(sender), let config else { return false }
        return config.drop(token, NSEvent.modifierFlags.contains(.option))
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { clearHighlight() }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let config, config.enabled else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menuActions = []
        for command in config.menuCommands() {
            if command.separator { menu.addItem(.separator()); continue }
            let item = NSMenuItem(title: command.title, action: #selector(invokeMenu(_:)), keyEquivalent: "")
            item.target = self; item.tag = menuActions.count; item.isEnabled = command.enabled
            menuActions.append(command.action); menu.addItem(item)
        }
        return menu
    }
    @objc private func invokeMenu(_ sender: NSMenuItem) {
        guard menuActions.indices.contains(sender.tag) else { return }
        let action = menuActions[sender.tag]
        menuActions = []
        action()
    }
}
