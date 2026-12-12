// A capability hint, never a permission to overwrite. Scoped to one copy worker.
struct NASPublicationPolicy {
    enum Method { case rename, hardlink, direct }
    private(set) var method: Method = .rename
    mutating func unsupported(_ failed: Method) {
        guard method == failed else { return }
        switch failed {
        case .rename: method = .hardlink
        case .hardlink: method = .direct
        case .direct: break
        }
    }
}
