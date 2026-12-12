import SwiftUI
import QuickLook
import Quartz
import Darwin
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import UserNotifications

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
        // Generic type icons for remote shares: never synchronously query a NAS pathname
        // merely to draw a row. Local icons and optional Quick Look thumbnails stay intact.
        let ext = entry.url.pathExtension.lowercased()
        let type: UTType = entry.isDirectory ? (ext == "app" ? .applicationBundle : .folder) : (UTType(filenameExtension: ext) ?? .data)
        let key = (entry.remote ? "type:" + type.identifier : "path:" + entry.url.path) as NSString
        if let image = cache.object(forKey: key) { return image }
        let image = entry.remote ? NSWorkspace.shared.icon(for: type) : NSWorkspace.shared.icon(forFile: entry.url.path)
        cache.setObject(image, forKey: key, cost: 32768); return image
    }
}
