import SwiftUI
import CardCopyKit

@MainActor struct CardCopyTab: View {
    @Binding var busy: Bool
    let language: String
    let visible: Bool
    let startAllowed: Bool
    let onStatus: (CardCopyJobStatus) -> Void
    var body: some View {
        CardCopyRootView(busy: $busy, language: language, visible: visible, startAllowed: startAllowed, onStatus: onStatus)
    }
}
