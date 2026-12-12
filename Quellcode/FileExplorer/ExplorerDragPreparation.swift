import Foundation
import SwiftUI

// Non-published session: beginning a drag must not invalidate both complete explorer lists.
@MainActor final class ExplorerDragContext: ObservableObject {
    var current: ExplorerDragTicket? { didSet { claimed = false; transportPending = false } }
    var claimed = false
    var transportPending = false
}

struct ExplorerPreparedDrop {
    let sourceIDs: [String: CreatedCopyDirectory]
    let targetID: CreatedCopyDirectory
    let mount: String
}

// A private random capability is the only content of the internal pasteboard representation.
// All filesystem calls run on the preparation queue, not during SwiftUI drag rendering.
final class ExplorerDragTicket: @unchecked Sendable {
    let token = UUID().uuidString
    let paths: [String]
    let sourceLeft: Bool
    let sourcePane: String
    let sourceMount: String
    private let queue = DispatchQueue(label: "fileduo.drag.prepare", qos: .userInitiated)
    private var captured: Result<[String: CreatedCopyDirectory], Error>?

    init(paths: [String], left: Bool, pane: String, mount: String) {
        self.paths = paths; sourceLeft = left; sourcePane = pane; sourceMount = mount
        queue.async { [self] in
            captured = Result {
                guard mountIdentity(sourcePane) == sourceMount else { throw CopyFailure(detail: "Quelllaufwerk geändert") }
                var ids: [String: CreatedCopyDirectory] = [:]
                for path in paths {
                    guard URL(fileURLWithPath: path).deletingLastPathComponent().path == sourcePane,
                          mountIdentity(path) == sourceMount, let id = copyIdentity(path), id.inode != 0 else {
                        throw CopyFailure(detail: "Quelle nicht verfügbar: " + path)
                    }
                    ids[path] = id
                }
                return ids
            }
        }
    }

    func prepare(destination: URL, mount: String, completion: @escaping (Result<ExplorerPreparedDrop, Error>) -> Void) {
        queue.async { [self] in
            completion(Result {
                guard let captured else { throw CopyFailure(detail: "Drag-Quelle nicht verfügbar") }
                let ids = try captured.get()
                guard !ids.isEmpty, mountIdentity(sourcePane) == sourceMount,
                      mountIdentity(destination.path) == mount,
                      !destination.path.hasPrefix("/Volumes/") || mount != mountIdentity("/"),
                      let target = copyIdentity(destination.path), target.inode != 0,
                      destination.standardizedFileURL.resolvingSymlinksInPath().path == destination.standardizedFileURL.path,
                      (try destination.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else {
                    throw CopyFailure(detail: "Zielordner nicht verfügbar oder geändert")
                }
                for (path, id) in ids {
                    guard mountIdentity(path) == sourceMount, sameCopyIdentity(id, copyIdentity(path)) else {
                        throw CopyFailure(detail: "Drag-Quelle geändert: " + path)
                    }
                }
                return ExplorerPreparedDrop(sourceIDs: ids, targetID: target, mount: mount)
            })
        }
    }
}
