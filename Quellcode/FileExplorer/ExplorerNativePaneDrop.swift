import SwiftUI
import AppKit

// One native destination per pane, separate from the lazily rendered file rows.
// Never performs filesystem work during drag hover.
@MainActor struct ExplorerNativePaneDrop: NSViewRepresentable {
    let path: String
    let type: String
    let tint: Color
    let enabled: Bool
    let acceptsToken: (String) -> Bool
    let drop: (String, Bool) -> Bool

    func makeNSView(context: Context) -> ExplorerNativePaneDropView {
        let view = ExplorerNativePaneDropView(frame: .zero)
        view.configure(self)
        return view
    }
    func updateNSView(_ nsView: ExplorerNativePaneDropView, context: Context) {
        nsView.configure(self)
    }
}

@MainActor final class ExplorerNativePaneDropView: NSView {
    private var config: ExplorerNativePaneDrop?
    private var registeredType: String?
    private var highlighted = false
    override var isOpaque: Bool { false }

    func configure(_ next: ExplorerNativePaneDrop) {
        if config?.path != next.path || !next.enabled { clearHighlight() }
        config = next
        wantsLayer = true
        let requested: String? = next.enabled ? next.type : nil
        if registeredType != requested {
            unregisterDraggedTypes()
            if let requested { registerForDraggedTypes([NSPasteboard.PasteboardType(requested)]) }
            registeredType = requested
        }
    }
    private func localToken(_ sender: NSDraggingInfo) -> String? {
        guard let config, config.enabled, sender.draggingSource is ExplorerNativeRowView,
              let data = sender.draggingPasteboard.data(forType: NSPasteboard.PasteboardType(config.type)),
              data.count <= 64, let token = String(data: data, encoding: .utf8), config.acceptsToken(token) else { return nil }
        return token
    }
    private func clearHighlight() {
        highlighted = false; layer?.borderWidth = 0; layer?.backgroundColor = NSColor.clear.cgColor
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard localToken(sender) != nil, let config else { clearHighlight(); return [] }
        if !highlighted {
            highlighted = true
            layer?.cornerRadius = 5; layer?.borderWidth = 2
            layer?.borderColor = NSColor(config.tint).cgColor
            layer?.backgroundColor = NSColor(config.tint).withAlphaComponent(0.13).cgColor
        }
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
}
