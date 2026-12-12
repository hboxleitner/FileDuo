import Foundation

// Mouse and keyboard selections use the same visible ordering. A plain click
// never enumerates the list, and a range does not depend on scrolling.
struct ExplorerSelectionResult {
    let paths: Set<String>
    let anchor: String?
    let lead: String?
}

enum ExplorerSelectionPolicy {
    static func select(_ current: Set<String>, clicked: String, ordered: [ExplorerEntry], anchor: String?, command: Bool, shift: Bool) -> ExplorerSelectionResult {
        if shift, let end = ordered.firstIndex(where: { $0.id == clicked }) {
            let start = anchor.flatMap { a in ordered.firstIndex(where: { $0.id == a }) }
                ?? ordered.firstIndex(where: { current.contains($0.id) }) ?? end
            let range = Set(ordered[min(start, end)...max(start, end)].map(\.id))
            return ExplorerSelectionResult(paths: command ? current.union(range) : range, anchor: ordered[start].id, lead: clicked)
        }
        if command {
            var next = current
            if next.remove(clicked) != nil {
                return ExplorerSelectionResult(paths: next, anchor: anchor == clicked ? nil : anchor, lead: nil)
            }
            next.insert(clicked)
            return ExplorerSelectionResult(paths: next, anchor: clicked, lead: clicked)
        }
        return ExplorerSelectionResult(paths: [clicked], anchor: clicked, lead: clicked)
    }

    static func next(_ ordered: [ExplorerEntry], current: Set<String>, lead: String?, step: Int) -> String? {
        guard !ordered.isEmpty else { return nil }
        let index = lead.flatMap { p in current.contains(p) ? ordered.firstIndex(where: { $0.id == p }) : nil }
            ?? (step < 0 ? ordered.firstIndex(where: { current.contains($0.id) }) : ordered.lastIndex(where: { current.contains($0.id) }))
        let next = index.map { max(0, min(ordered.count - 1, $0 + step)) } ?? (step < 0 ? ordered.count - 1 : 0)
        return ordered[next].id
    }
}

// Built only when entries change; lookup work is proportional to the selection,
// not to the total number of entries in the directory. Preserve entry order.
struct ExplorerEntryIndex {
    private var positions: [String: Int] = [:]
    init(_ entries: [ExplorerEntry] = []) {
        positions.reserveCapacity(entries.count)
        for (i, entry) in entries.enumerated() { positions[entry.id] = i }
    }
    func selected(_ paths: Set<String>, in entries: [ExplorerEntry]) -> [ExplorerEntry] {
        paths.compactMap { positions[$0] }.sorted().compactMap { i in
            guard entries.indices.contains(i), paths.contains(entries[i].id) else { return nil }
            return entries[i]
        }
    }
}
