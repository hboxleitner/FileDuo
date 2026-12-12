import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum ExplorerNASDropPolicy {
    static func insideRecycle(_ path: String, root: String) -> Bool {
        let base = URL(fileURLWithPath: root).standardizedFileURL.path
        let item = URL(fileURLWithPath: path).standardizedFileURL.path
        return ["@Recycle", "#recycle"].contains { name in
            let recycle = URL(fileURLWithPath: base).appendingPathComponent(name).path
            return item == recycle || item.hasPrefix(recycle + "/")
        }
    }
    static func safeFolderDrop(_ sources: [String], target: String) -> Bool {
        let root = URL(fileURLWithPath: target).standardizedFileURL.path
        let paths = sources.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let chosen = Set(paths)
        guard !paths.isEmpty, chosen.count == paths.count, !chosen.contains("/") else { return false }
        for source in paths {
            guard source != root, !root.hasPrefix(source + "/") else { return false }
            // No quadratic pairwise comparisons for thousands of selected siblings.
            var parent = (source as NSString).deletingLastPathComponent
            while !parent.isEmpty && parent != "/" {
                guard !chosen.contains(parent) else { return false }
                let next = (parent as NSString).deletingLastPathComponent
                guard next != parent else { return false }
                parent = next
            }
        }
        return true
    }
    // A native drop can address the loaded pane itself or a direct child folder.
    static func paneContainsDropTarget(pane: String, target: String) -> Bool {
        let base = URL(fileURLWithPath: pane).standardizedFileURL.path
        let dest = URL(fileURLWithPath: target).standardizedFileURL
        return dest.path == base || dest.deletingLastPathComponent().path == base
    }
    static func safePaneDrop(_ sources: [String], target: String) -> Bool {
        let root = URL(fileURLWithPath: target).standardizedFileURL.path
        return safeFolderDrop(sources, target: root) && sources.allSatisfy {
            URL(fileURLWithPath: $0).standardizedFileURL.deletingLastPathComponent().path != root
        }
    }
    static func blankDropHeight(viewport: Double, itemCount: Int, columns: Int = 1, rowHeight: Double = 34, spacing: Double = 0) -> Double {
        let count = max(0, itemCount), cols = max(1, columns)
        let rows = count / cols + (count % cols == 0 ? 0 : 1)
        let content = Double(rows) * rowHeight + Double(max(0, rows - 1)) * spacing
        return max(34, viewport - content)
    }
    // Cache only the precise no-Trash-on-volume error, not arbitrary item failures.
    static func volumeTrashMissing(_ error: NSError) -> Bool {
        guard error.domain == NSCocoaErrorDomain, error.code == 3328,
              let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return underlying.domain == NSOSStatusErrorDomain && underlying.code == -120
    }
    static func trashUnsupported(_ error: NSError, depth: Int = 0) -> Bool {
        guard depth < 5 else { return false }
        if error.domain == NSPOSIXErrorDomain && [Int(ENOTSUP), Int(EOPNOTSUPP), Int(EXDEV), Int(ENOSYS)].contains(error.code) { return true }
        // NSFeatureUnsupportedError / NSFileWriteUnsupportedSchemeError.
        if error.domain == NSCocoaErrorDomain && [3328, 518].contains(error.code) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return trashUnsupported(underlying, depth: depth + 1) }
        return false
    }
}
