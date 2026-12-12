import Foundation

struct ExplorerEntry: Identifiable, Hashable, Sendable {
    var id: String { url.path }
    let url: URL
    let isDirectory: Bool
    let size: Int64?
    let modified: Date?
    let added: Date?
    var remote: Bool = false
    var addedText: String { added?.formatted(date: .numeric, time: .shortened) ?? "—" }
    var name: String { url.lastPathComponent }
    var typeText: String { isDirectory ? "Ordner" : (url.pathExtension.isEmpty ? "Datei" : url.pathExtension.uppercased()) }
    var sizeText: String { size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—" }
    var modifiedText: String {
        guard let modified else { return "—" }
        return modified.formatted(date: .numeric, time: .shortened)
    }
}

enum ExplorerSortColumn: String, CaseIterable {
    case name = "Name", size = "Größe", added = "Hinzugefügt am", modified = "Geändert am"
}
struct ExplorerSort: Equatable {
    var column: ExplorerSortColumn = .added
    var ascending = false
    mutating func select(_ next: ExplorerSortColumn) {
        if column == next { ascending.toggle() }
        else { column = next; ascending = next != .added && next != .modified }
    }
    func ordered(_ a: ExplorerEntry, _ b: ExplorerEntry) -> Bool {
        // Keep unknown values last in both directions. No recursive folder sizing.
        func compare<T: Comparable>(_ x: T?, _ y: T?) -> Bool? {
            switch (x, y) {
            case (nil, nil): return nil
            case (nil, _): return false
            case (_, nil): return true
            case let (x?, y?): return x == y ? nil : (ascending ? x < y : x > y)
            }
        }
        switch column {
        case .name:
            if a.isDirectory != b.isDirectory { return a.isDirectory }
        case .size:
            if let result = compare(a.size, b.size) { return result }
        case .added:
            if let result = compare(a.added, b.added) { return result }
        case .modified:
            if let result = compare(a.modified, b.modified) { return result }
        }
        let result = a.name.localizedStandardCompare(b.name)
        if result != .orderedSame { return ascending ? result == .orderedAscending : result == .orderedDescending }
        return a.url.path < b.url.path
    }
}

// Stable row identity without allocating an array of (index, item) pairs each render.
struct IndexedExplorerEntries: RandomAccessCollection {
    let entries: [ExplorerEntry]
    init(_ entries: [ExplorerEntry]) { self.entries = entries }
    var startIndex: Int { entries.startIndex }
    var endIndex: Int { entries.endIndex }
    func index(after i: Int) -> Int { i + 1 }
    func index(before i: Int) -> Int { i - 1 }
    subscript(position: Int) -> (offset: Int, element: ExplorerEntry) { (position, entries[position]) }
}
