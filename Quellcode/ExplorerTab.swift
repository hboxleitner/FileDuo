import Foundation

// A tab has a stable identity; changing directories does not create another tab.
struct ExplorerTab: Codable, Identifiable, Equatable {
    var id = UUID()
    var path: String
    var history: [String]
    var index: Int
    init(path: String) { self.path = path; history = [path]; index = 0 }
    static func restore(key: String, legacyKey: String) -> [ExplorerTab] {
        let defaults = UserDefaults.standard
        let decoded = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([ExplorerTab].self, from: $0) }
        let source = decoded ?? (defaults.stringArray(forKey: legacyKey) ?? []).map { ExplorerTab(path: $0) }
        var seen = Set<UUID>()
        return source.prefix(20).compactMap { tab in
            guard tab.path.hasPrefix("/"), seen.insert(tab.id).inserted else { return nil }
            var value = tab
            if tab.history.count > 200 || !tab.history.indices.contains(tab.index) || tab.history[tab.index] != tab.path || tab.history.contains(where: { !$0.hasPrefix("/") }) {
                value.history = [tab.path]; value.index = 0
            }
            return value
        }
    }
}
