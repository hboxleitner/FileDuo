import Foundation
import Darwin

struct QueuedCopy: Codable, Identifiable {
    var id = UUID()
    var sources: [String]
    var target: String
    var targetIdentity: String
    var sourceMounts: [String: String]
    var filters: String
}

// Read-only forecast for new classic 'Ergänzen' jobs. No mkdir, writes, or reconnects.
extension CopyEngine {
    func previewClassic() throws -> String {
        guard !job.sources.isEmpty, !job.target.isEmpty else { throw fail("Quelle und Ziel fehlen") }
        let root = canonical(job.target), mounted = try volume(root)
        guard root.path == URL(fileURLWithPath: job.target).standardizedFileURL.path,
              mounted.isDirectory == true, let mountURL = mounted.volume, let local = mounted.volumeIsLocal,
              let expected = job.nasIdentity, mountIdentity(root.path) == expected,
              !root.path.hasPrefix("/Volumes/") || mountURL.path != "/" else { throw fail("Ziel nicht eindeutig verbunden") }
        targetRoot = root; targetVolume = mountURL.standardizedFileURL; networkTarget = !local; expectedIdentity = expected
        var pairs: [(URL, URL)] = []; var names = Set<String>()
        let sources = job.sources.map(canonical)
        for (index, source) in sources.enumerated() {
            let raw = job.sources[index], sv = try volume(source)
            guard source.path != "/", source.path == URL(fileURLWithPath: raw).standardizedFileURL.path,
                  sv.isDirectory == true, let sourceVolume = sv.volume,
                  !raw.hasPrefix("/Volumes/") || sourceVolume.path != "/",
                  let identity = job.sourceMounts?[raw], mountIdentity(raw) == identity,
                  names.insert(source.lastPathComponent.lowercased()).inserted else { throw fail("Ungültige, getrennte oder gleichnamige Quelle: \(raw)") }
            let dst = root.appendingPathComponent(source.lastPathComponent)
            guard sources.allSatisfy({ !inside(dst, $0) && !inside($0, dst) && !inside(root, $0) }) else { throw fail("Quelle und Ziel überschneiden sich: \(raw)") }
            pairs.append((source, dst))
        }
        var copy = 0, skip = 0, conflict = 0, bytes: Int64 = 0
        // lstat distinguishes absence from inaccessible targets and does not follow the leaf link.
        func probe(_ dst: URL, directory: Bool) -> Int {
            var candidate = dst
            while candidate.path != root.path {
                var st = stat()
                if candidate.path.withCString({ Darwin.lstat($0, &st) }) != 0 {
                    let code = errno
                    if code != ENOENT { return -1 }
                } else {
                    let kind = st.st_mode & mode_t(S_IFMT)
                    if candidate.path == dst.path {
                        if directory { if kind != mode_t(S_IFDIR) { return -1 } }
                        else if kind != mode_t(S_IFREG) { return -1 }
                    } else if kind != mode_t(S_IFDIR) { return -1 }
                }
                let parent = candidate.deletingLastPathComponent()
                guard parent.path != candidate.path else { return -1 }; candidate = parent
            }
            var st = stat(); let result = dst.path.withCString { Darwin.lstat($0, &st) }; let code = errno
            return result == 0 ? 1 : (code == ENOENT ? 0 : -1)
        }
        for (source, dest) in pairs {
            try control.check(); try checkTarget(true); try checkSource(source)
            if probe(dest, directory: true) < 0 { conflict += 1; log("KONFLIKT (Ordner): \(dest.path)"); continue }
            try walk(source) { u, rel, v in
                try control.check(); try checkTarget(); try checkSource(u)
                let dst = dest.appendingPathComponent(rel)
                if v.isSymbolicLink == true || (v.isRegularFile != true && v.isDirectory != true) {
                    conflict += 1; log("NICHT KOPIERBAR: \(u.path)"); return
                }
                if fm.fileExists(atPath: directCopyMarker(dst).path) { conflict += 1; log("KONFLIKT (offene Direktkopie): \(dst.path)"); return }
                let found = probe(dst, directory: v.isDirectory == true)
                if found < 0 { conflict += 1; log("KONFLIKT: \(dst.path)"); return }
                if v.isDirectory == true { return }
                if found == 1 { skip += 1; log("ÜBERSPRINGEN (vorhanden, nicht geprüft): \(dst.path)") }
                else { copy += 1; bytes += Int64(v.fileSize ?? 0); log("KOPIEREN: \(u.path) → \(dst.path)") }
            }
        }
        try checkTarget(true)
        return "\(copy) voraussichtlich neu · \(skip) vorhanden · \(conflict) Konflikte · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) neu. Momentaufnahme; beim Kopieren wird erneut geprüft."
    }
}
