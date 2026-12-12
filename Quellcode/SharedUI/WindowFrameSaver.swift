import SwiftUI
import QuickLook
import Quartz
import Darwin
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import UserNotifications

struct WindowFrameSaver: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { let view = NSView(); DispatchQueue.main.async { view.window?.setFrameAutosaveName("FolderCopyLight.MainWindow") }; return view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
