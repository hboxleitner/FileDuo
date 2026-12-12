import Foundation

// Coalesces rapid navigation without touching filesystem APIs on the UI thread.
final class ExplorerReadTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

enum ExplorerRefreshPolicy {
    // 15-second ticks: remote/unwatched panes every 30 s, watched local panes every 60 s.
    static func shouldRefresh(visible: Bool, active: Bool, busy: Bool, loaded: Bool, watched: Bool, tick: Int) -> Bool {
        visible && active && !busy && loaded && (watched ? tick % 4 == 0 : tick % 2 == 0)
    }
    static func shouldRefreshDrives(visible: Bool, active: Bool, busy: Bool, tick: Int) -> Bool {
        visible && active && !busy && tick % 4 == 0
    }
}
