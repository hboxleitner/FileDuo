import SwiftUI
import AppKit
import UniformTypeIdentifiers
import QuickLookThumbnailing

@MainActor private final class ThumbnailCache {
    static let shared = ThumbnailCache()
    let images = NSCache<NSString, NSImage>()
    var active = 0
    private init() { images.countLimit = 256; images.totalCostLimit = 12 * 1024 * 1024 }
}

@MainActor private final class ThumbnailLease {
    private var ended = false
    init() { ThumbnailCache.shared.active += 1 }
    func release() { guard !ended else { return }; ended = true; ThumbnailCache.shared.active = max(0, ThumbnailCache.shared.active - 1) }
}

// Requests are made only by visible grid cells; no recursive NAS scan or full-size decode.
@MainActor struct ExplorerThumbnail: View {
    let entry: ExplorerEntry
    let enabled: Bool
    @State private var image: NSImage?
    @State private var request: QLThumbnailGenerator.Request?
    @State private var ticket = UUID()
    @State private var lease: ThumbnailLease?
    private var key: String { entry.url.path + "|" + String(entry.modified?.timeIntervalSince1970 ?? 0) + "|" + String(entry.size ?? -1) }
    var body: some View {
        Image(nsImage: image ?? ExplorerIcons.shared.icon(entry)).resizable().aspectRatio(contentMode: .fit)
            .frame(width: 48, height: 48)
            .onAppear { load() }
            .onChange(of: key) { _ in load() }
            .onChange(of: enabled) { _ in load() }
            .onDisappear { cancel() }
    }
    private func cancel() {
        ticket = UUID()
        if let request { QLThumbnailGenerator.shared.cancel(request) }
        lease?.release(); lease = nil; request = nil; image = nil
    }
    private func load() {
        cancel()
        guard enabled, !entry.isDirectory, UTType(filenameExtension: entry.url.pathExtension)?.conforms(to: .image) == true else { return }
        let cache = ThumbnailCache.shared
        let cacheKey = key
        if let cached = cache.images.object(forKey: cacheKey as NSString) { image = cached; return }
        // Bound in-flight work. Busy cells show their normal file icon until revisited.
        guard cache.active < 8 else { return }
        let currentTicket = ticket
        let req = QLThumbnailGenerator.Request(fileAt: entry.url, size: CGSize(width: 64, height: 64), scale: 2, representationTypes: .thumbnail)
        let currentLease = ThumbnailLease(); lease = currentLease; request = req
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { representation, _ in
            DispatchQueue.main.async {
                currentLease.release()
                guard ticket == currentTicket, let thumbnail = representation?.nsImage else { return }
                cache.images.setObject(thumbnail, forKey: cacheKey as NSString, cost: 128 * 128 * 4)
                image = thumbnail; request = nil; lease = nil
            }
        }
    }
}
