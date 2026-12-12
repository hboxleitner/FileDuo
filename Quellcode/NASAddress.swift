import Foundation

// Derive a credential-free SMB address only from a recognized SMB mount identity.
struct NASAddress {
    static func fromMountIdentity(_ identity: String?) -> String? {
        guard let identity, identity.hasPrefix("smbfs:") else { return nil }
        let source = String(identity.dropFirst("smbfs:".count))
        let raw = source.hasPrefix("//") ? "smb:" + source : source
        guard var components = URLComponents(string: raw), components.scheme?.lowercased() == "smb", let host = components.host, !host.isEmpty, !components.path.isEmpty, components.path != "/" else { return nil }
        components.user = nil; components.password = nil; components.query = nil; components.fragment = nil
        return components.url?.absoluteString
    }
}
