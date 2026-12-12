import Foundation

@main struct PortableTests {
    static func main() throws {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            precondition(condition(), label); checks += 1; print("PASS: " + label)
        }
        var policy = NASPublicationPolicy()
        check(policy.method == .rename, "New job begins with exclusive rename")
        policy.unsupported(.rename)
        check(policy.method == .hardlink, "Only explicit unsupported rename advances to hardlink")
        policy.unsupported(.rename)
        check(policy.method == .hardlink, "Duplicate failure does not bypass hardlink")
        policy.unsupported(.hardlink)
        check(policy.method == .direct, "Unsupported hardlink advances to exclusive creation")
        policy.unsupported(.direct)
        check(policy.method == .direct, "No unsafe fourth publication method")
        check(NASPublicationPolicy().method == .rename, "Reconnect/new worker resets cache")
        check(NASAddress.fromMountIdentity("smbfs://user:secret@nas.local/share") == "smb://nas.local/share", "SMB URL drops credentials")
        check(NASAddress.fromMountIdentity("smbfs://user@nas.local/share%20name") == "smb://nas.local/share%20name", "SMB URL preserves escaped share name")
        check(NASAddress.fromMountIdentity("apfs:/dev/disk1") == nil, "Local volumes are not SMB addresses")
        check(NASAddress.fromMountIdentity("smbfs://nas.local/") == nil, "No ambiguous server-only reconnect URL")
        let defaults = UserDefaults.standard, key = "FolderCopy.test." + UUID().uuidString, legacy = key + ".legacy"
        defer { defaults.removeObject(forKey: key); defaults.removeObject(forKey: legacy) }
        defaults.set(["/Downloads", "/Pictures"], forKey: legacy)
        let migrated = ExplorerTab.restore(key: key, legacyKey: legacy)
        check(migrated.count == 2 && migrated[0].history == ["/Downloads"], "Legacy path tabs migrate")
        var first = migrated[0]; first.path = "/Downloads/Sub"; first.history = ["/Downloads", first.path]; first.index = 1
        let second = migrated[1]
        defaults.set(try JSONEncoder().encode([first, second]), forKey: key)
        let restored = ExplorerTab.restore(key: key, legacyKey: legacy)
        check(restored == [first, second], "Stable tab identities and independent history round trip")
        first.index = 500
        defaults.set(try JSONEncoder().encode([first]), forKey: key)
        let repaired = ExplorerTab.restore(key: key, legacyKey: legacy)
        check(repaired.first?.index == 0 && repaired.first?.history == [first.path], "Invalid stored history is reset safely")
        let old = ExplorerEntry(url: URL(fileURLWithPath: "/old"), isDirectory: false, size: 12, modified: nil, added: Date(timeIntervalSince1970: 10))
        let new = ExplorerEntry(url: URL(fileURLWithPath: "/new-folder"), isDirectory: true, size: nil, modified: nil, added: Date(timeIntervalSince1970: 20))
        let unknown = ExplorerEntry(url: URL(fileURLWithPath: "/unknown"), isDirectory: false, size: 5, modified: nil, added: nil)
        var sort = ExplorerSort()
        check([old, unknown, new].sorted(by: sort.ordered).map(\.id) == [new.id, old.id, unknown.id], "Default date added descending, unknown last, folders mixed")
        sort.select(.added)
        check([old, unknown, new].sorted(by: sort.ordered).map(\.id) == [old.id, new.id, unknown.id], "Ascending also keeps unknown dates last")
        let indexed = IndexedExplorerEntries([old, new, unknown])
        check(indexed.count == 3 && indexed[1].offset == 1 && indexed[1].element == new, "Indexed row collection preserves identities without extra tuple array")
        check(PilotLanguage.text("Darstellung", english: true) == "Appearance", "English toolbar label")
        check(PilotLanguage.text("Darstellung", english: false) == "Darstellung", "German toolbar label")
        check(PilotLanguage.text("Aktuellen Verzeichnispfad kopieren", english: true) == "Copy current directory path", "English tooltip")
        check(PilotLanguage.text("Aufräumen und Auftrag verwerfen", english: true) == "Clean up and discard job", "English safety dialog")
        check(PilotLanguage.text("/Volumes/Ordner/Kopieren", english: true) == "/Volumes/Ordner/Kopieren", "Paths stay unchanged")
        check(PilotLanguage.text("Quelle nicht verbunden: /Volumes/Dunkel", english: true) == "Source not connected: /Volumes/Dunkel", "Diagnostic prefix preserves path")
        check(PilotLanguage.text("42 kopiert, 3 übersprungen, 1 Fehler", english: true) == "42 copied, 3 skipped, 1 error", "Copy summary translation")
        check(PilotLanguage.text("4,37 TB frei · 3,4 TB belegt", english: true) == "4,37 TB free · 3,4 TB used", "Space summary translation")
        check(PilotLanguage.text("3 Treffer · Limit erreicht (2.000) · 1 Lesefehler · abgebrochen", english: true) == "3 results · limit reached (2,000) · 1 read error · cancelled", "Search summary translation")
        check(PilotLanguage.text("2 Ordner berechnet · Momentaufnahme", english: true) == "2 folders calculated · snapshot", "Folder size summary translation")
        check(PilotLanguage.text("Unrecognized system message", english: true) == "Unrecognized system message", "Unknown system diagnostics stay verbatim")
        print("\(checks) portable tests passed.")
    }
}
