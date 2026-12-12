import SwiftUI
import AppKit
import CardCopyKit

@main @MainActor struct CardCopyApp: App {
    var body: some Scene {
        Window("CardCopy", id: "main") { CardCopyRootView().frame(minWidth: 780, minHeight: 520) }
            .commands {
                CommandGroup(replacing: .appInfo) {
                    Button(cardCopyLocalized("Über CardCopy", "About CardCopy")) { showAbout() }
                }
            }
    }
    private func showAbout() {
        let credits = NSMutableAttributedString(string: cardCopyLocalized(
            "Speicherkarten-Import\n\nKonzept & Entwicklung: Hermann Boxleitner\nIn Zusammenarbeit mit ChatGPT von OpenAI\n\nNative macOS-Anwendung · Swift & SwiftUI\nApple Silicon & Intel\n\n",
            "Memory Card Import\n\nDesigned & developed by Hermann Boxleitner\nIn collaboration with ChatGPT by OpenAI\n\nNative macOS application · Swift & SwiftUI\nApple Silicon & Intel\n\n"))
        if let url = URL(string: "https://github.com/hboxleitner/FileDuo") {
            credits.append(NSAttributedString(string: cardCopyLocalized("Projekt auf GitHub", "Project on GitHub"), attributes: [.link: url]))
        }
        NSApplication.shared.orderFrontStandardAboutPanel(options: [.applicationName: "CardCopy", .applicationVersion: "7.0", .credits: credits])
    }
}
