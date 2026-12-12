import SwiftUI
import QuickLook
import Quartz
import Darwin
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import UserNotifications

@main @MainActor struct FileDuoApp: App {
    @StateObject private var store = LightStore()
    @StateObject private var explorer = ExplorerStore()
    @StateObject private var hostGate = HostGate()
    var body: some Scene {
        Window("FileDuo", id: "main") { LightView(store: store, explorer: explorer, hostGate: hostGate) }
            .commands {
                CommandGroup(replacing: .appInfo) {
                    Button(PilotLanguage.english ? "About FileDuo" : "Über FileDuo") { showAbout() }
                }
            }
    }
    private func showAbout() {
        let en = PilotLanguage.english
        let credits = NSMutableAttributedString(string: en
            ? "File Management & Transfer\nFile Transfer · File Explorer · CardCopy\n\nDesigned & developed by Hermann Boxleitner\nIn collaboration with ChatGPT by OpenAI\n\nNative macOS application · Swift & SwiftUI\nApple Silicon & Intel\n\n"
            : "Dateiverwaltung & Dateiübertragung\nFile Transfer · File Explorer · CardCopy\n\nKonzept & Entwicklung: Hermann Boxleitner\nIn Zusammenarbeit mit ChatGPT von OpenAI\n\nNative macOS-Anwendung · Swift & SwiftUI\nApple Silicon & Intel\n\n")
        if let url = URL(string: "https://github.com/hboxleitner/FileDuo") {
            credits.append(NSAttributedString(string: en ? "FileDuo on GitHub" : "FileDuo auf GitHub", attributes: [.link: url]))
        }
        NSApplication.shared.orderFrontStandardAboutPanel(options: [.applicationName: "FileDuo", .applicationVersion: "3.1", .credits: credits])
    }
}
