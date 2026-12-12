import CardCopyKit
import SwiftUI
import QuickLook
import Quartz
import Darwin
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import UserNotifications

enum AppSection: String, CaseIterable, Identifiable {
    case light = "File Transfer"
    case explorer = "File Explorer"
    case cardCopy = "CardCopy"
    var id: String { rawValue }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system = "Automatisch"
    case light = "Hell"
    case dark = "Dunkel"
    var id: String { rawValue }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}


@MainActor final class HostGate: ObservableObject {
    @Published var section: AppSection = .explorer
    @Published var cardBusy = false
    @Published var cardStatus = CardCopyJobStatus()
}
