import SwiftUI
import QuickLook
import Quartz
import Darwin
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import UserNotifications

@MainActor struct ExplorerSearchSheet: View {
    let root: String
    let hidden: Bool
    let openParent: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var extensionFilter = ""
    @State private var recursive = true
    @State private var results: [URL] = []
    @State private var running = false
    @State private var message = "Suchbegriff oder Dateiendung eingeben."
    @State private var control: Control?
    private func start() {
        guard !running else { return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let types = Set(extensionFilter.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))) }.filter { !$0.isEmpty })
        guard !text.isEmpty || !types.isEmpty else { return }
        let token = Control(); control = token; running = true; results = []; message = "Suche …"
        let includeHidden = hidden, descend = recursive, base = root
        DispatchQueue.global(qos: .utility).async {
            var found: [URL] = []; var issues = 0; var limited = false
            let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
            let url = URL(fileURLWithPath: base)
            var options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
            if !descend { options.insert(.skipsSubdirectoryDescendants) }
            if let identity = mountIdentity(base), (!base.hasPrefix("/Volumes/") || identity != mountIdentity("/")), let iterator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: options, errorHandler: { _,_ in issues += 1; return !token.stopped }) {
                var visited = 0
                while !token.stopped, let item = iterator.nextObject() as? URL {
                    visited += 1
                    if visited.isMultiple(of: 256), mountIdentity(base) != identity { issues += 1; break }
                    autoreleasepool {
                        guard let v = try? item.resourceValues(forKeys: Set(keys)) else { issues += 1; iterator.skipDescendants(); return }
                        if v.isSymbolicLink == true { iterator.skipDescendants(); return }
                        if (text.isEmpty || item.lastPathComponent.localizedCaseInsensitiveContains(text)) && (types.isEmpty || (v.isDirectory != true && types.contains(item.pathExtension.lowercased()))) { found.append(item) }
                    }
                    if found.count >= 2000 { limited = true; break }
                }
            } else { issues += 1 }
            let final = found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            let summary = "\(final.count) Treffer" + (limited ? " · Limit erreicht (2.000)" : "") + (issues > 0 ? " · \(issues) Lesefehler" : "") + (token.stopped ? " · abgebrochen" : "")
            DispatchQueue.main.async { guard control === token else { return }; results = final; message = summary; running = false; control = nil }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Erweiterte Suche")).font(.title2.bold()); Text(root).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            HStack { TextField(L("Name enthält …"), text: $query).onSubmit { start() }; TextField(L("Endungen: jpg, pdf"), text: $extensionFilter).onSubmit { start() } }.textFieldStyle(.roundedBorder)
            HStack { Toggle(L("Unterordner durchsuchen"), isOn: $recursive); Spacer(); if running { Button(L("Abbrechen")) { control?.cancel() } } else { Button(L("Suchen")) { start() }.keyboardShortcut(.defaultAction) } }
            List(results, id: \.path) { url in
                HStack { VStack(alignment: .leading) { Text(url.lastPathComponent); Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1) }; Spacer(); Button(L("Ordner öffnen")) { control?.cancel(); openParent(url); dismiss() }.buttonStyle(.borderless) }
            }
            HStack { if running { ProgressView().controlSize(.small) }; Text(L(message)).font(.caption); Spacer(); Button(L("Schließen")) { control?.cancel(); dismiss() } }
        }.padding(20).frame(minWidth: 650, minHeight: 420).onDisappear { control?.cancel(); control = nil }
    }
}
