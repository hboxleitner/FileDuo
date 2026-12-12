import SwiftUI

// Read-only status projection; the copy worker and its original UI stay in CardCopyKit.
public struct CardCopyJobStatus: Equatable, Sendable {
    public var fraction: Double
    public var status: String
    public var speed: String
    public var eta: String
    public var paused: Bool
    public init(fraction: Double = 0, status: String = "", speed: String = "", eta: String = "", paused: Bool = false) {
        self.fraction = fraction; self.status = status; self.speed = speed; self.eta = eta; self.paused = paused
    }
}

@MainActor public struct CardCopyRootView: View {
    @State private var standaloneBusy = false
    private let hostBusy: Binding<Bool>?
    private let language: String?
    private let visible: Bool
    private let startAllowed: Bool
    private let onStatus: (CardCopyJobStatus) -> Void
    public init(busy: Binding<Bool>? = nil, language: String? = nil, visible: Bool = true, startAllowed: Bool = true, onStatus: @escaping (CardCopyJobStatus) -> Void = { _ in }) {
        self.hostBusy = busy; self.language = language; self.visible = visible; self.startAllowed = startAllowed; self.onStatus = onStatus
    }
    public var body: some View { ContentView(busy: hostBusy ?? $standaloneBusy, hostLanguage: language, hostVisible: visible, startAllowed: startAllowed, onStatus: onStatus) }
}

public func cardCopyLocalized(_ de: String, _ en: String) -> String { L(de, en) }
