import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Directory enumeration can return a different spelling of the same macOS
// path (notably /var versus /private/var). Never slice an unchecked prefix.
enum CopyTraversalPath {
    static func relative(_ entry: String, to root: String) -> String? {
        let prefix = root == "/" ? "/" : root + "/"
        guard entry.hasPrefix(prefix) else { return nil }
        let relative = String(entry.dropFirst(prefix.count))
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return relative
    }

    static func physical(_ path: String) -> String? {
        guard let resolved = path.withCString({ realpath($0, nil) }) else { return nil }
        defer { free(resolved) }
        return String(validatingUTF8: resolved)
    }

    static func relativeEntry(_ entry: URL, root: URL) -> String? {
        if let direct = relative(entry.path, to: root.path) { return direct }
        // Resolve only the parent, never the leaf: symbolic links must still
        // reach the caller as symbolic links and be rejected or skipped there.
        guard let physicalRoot = physical(root.path),
              let physicalParent = physical(entry.deletingLastPathComponent().path) else { return nil }
        let leaf = entry.lastPathComponent
        guard !leaf.isEmpty, leaf != ".", leaf != "..", !leaf.contains("/") else { return nil }
        let physicalEntry = (physicalParent == "/" ? "/" : physicalParent + "/") + leaf
        return relative(physicalEntry, to: physicalRoot)
    }
}
