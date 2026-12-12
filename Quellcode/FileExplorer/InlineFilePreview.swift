import SwiftUI
import AppKit
import Quartz
import QuickLook

@MainActor struct InlineFilePreview: NSViewRepresentable {
    let url: URL
    final class Coordinator { var current: URL? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 180))
        if let preview = QLPreviewView(frame: container.bounds, style: .normal) {
            preview.autoresizingMask = [.width, .height]
            container.addSubview(preview)
            preview.previewItem = url as NSURL; context.coordinator.current = url
        }
        return container
    }
    func updateNSView(_ view: NSView, context: Context) {
        guard let preview = view.subviews.first as? QLPreviewView, context.coordinator.current != url else { return }
        context.coordinator.current = url; preview.previewItem = url as NSURL; preview.refreshPreviewItem()
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        (view.subviews.first as? QLPreviewView)?.previewItem = nil; coordinator.current = nil
    }
}
