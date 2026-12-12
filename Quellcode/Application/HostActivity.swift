// Navigation is independent of permission to start new work.
struct HostActivity {
    var transferRunning: Bool
    var transferPreview: Bool
    var explorerBusy: Bool
    var cardCopyBusy: Bool
    var hasWork: Bool { transferRunning || transferPreview || explorerBusy || cardCopyBusy }
    var canSwitch: Bool { true }
    var canStartNewWork: Bool { !hasWork }
}
