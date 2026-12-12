import Foundation
import AppKit

// Manual opt-in check. No configured endpoint or background traffic by default.
@MainActor enum ReleaseCheck {
    static func prompt() {
        let a = NSAlert(); a.messageText = L("Updateprüfung")
        a.informativeText = L("Optional ein öffentliches GitHub-Repository im Format Besitzer/Repository angeben. Es wird nur bei Klick auf Prüfen abgefragt; keine automatische Installation.")
        let field = NSTextField(string: UserDefaults.standard.string(forKey: "releaseRepository") ?? "")
        field.placeholderString = L("Besitzer/Repository"); field.frame = NSRect(x: 0, y: 0, width: 300, height: 24); a.accessoryView = field
        a.addButton(withTitle: L("Prüfen")); a.addButton(withTitle: L("Abbrechen"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let slug = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard slug.range(of: "^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}$", options: .regularExpression) != nil,
              !slug.hasSuffix("/."), !slug.hasSuffix("/.."), let endpoint = URL(string: "https://api.github.com/repos/" + slug + "/releases/latest"), let releases = URL(string: "https://github.com/" + slug + "/releases") else { show(L("Ungültiger Repository-Name."), releases: nil); return }
        UserDefaults.standard.set(slug, forKey: "releaseRepository")
        var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept"); req.setValue("FileDuo", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: req) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            guard error == nil, (response as? HTTPURLResponse)?.statusCode == 200, let data, data.count < 2_000_000,
                  let release = try? JSONDecoder().decode(Release.self, from: data), let remote = version(release.tag_name), let local = version("3.1.0") else {
                DispatchQueue.main.async { show(L("Keine veröffentlichte stabile Version abrufbar. Repository oder Netzwerk prüfen."), releases: releases) }; return
            }
            let newer = local.lexicographicallyPrecedes(remote)
            DispatchQueue.main.async { show(newer ? EN("Neue Version verfügbar: \(release.tag_name)", "New version available: \(release.tag_name)") : EN("Keine neuere stabile Version gefunden (\(release.tag_name)).", "No newer stable version found (\(release.tag_name))."), releases: releases) }
        }.resume()
    }
    private struct Release: Decodable { let tag_name: String }
    nonisolated static func version(_ tag: String) -> [Int]? {
        let clean = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = clean.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }) else { return nil }; return numbers
    }
    private static func show(_ message: String, releases: URL?) {
        let a = NSAlert(); a.messageText = L("FileDuo Updateprüfung"); a.informativeText = message
        a.addButton(withTitle: "OK")
        if releases != nil { a.addButton(withTitle: L("GitHub öffnen")) }
        if a.runModal() == .alertSecondButtonReturn, let releases { NSWorkspace.shared.open(releases) }
    }
}
