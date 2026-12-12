import SwiftUI
import AppKit

// Folder rows handle their own internal drops, while the pane background retains its copy action.
struct ExplorerFolderDrop: ViewModifier {
    let enabled: Bool
    let type: String
    let tint: Color
    let action: ([NSItemProvider]) -> Bool
    @State private var targeted = false
    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content
                .background(targeted ? tint.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(targeted ? tint : Color.clear, lineWidth: 2).allowsHitTesting(false) }
                .onDrop(of: [type], isTargeted: $targeted, perform: action)
        } else { content }
    }
}
