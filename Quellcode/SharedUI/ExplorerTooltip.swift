import SwiftUI
import QuickLook
import Quartz
import Darwin
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import UserNotifications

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
extension View {
    @MainActor func fastHelp(_ message: String) -> some View { modifier(ExplorerFastHelp(message: message)) }
}

