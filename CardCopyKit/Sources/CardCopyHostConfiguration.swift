import Foundation

// Pure host routing: also exercised by the portable FileDuo test suite.
// This does not inspect or modify user files.
struct CardCopyHostConfiguration {
    let bundleIdentifier: String?
    var embedded: Bool { bundleIdentifier == "local.foldercopy.light" }
    var supportName: String { embedded ? "FileDuo/CardCopy" : "CardCopy" }
    var preferencesSuite: String? { embedded ? "local.foldercopy.light.CardCopy" : nil }
    func preferenceKey(_ key: String) -> String { embedded ? "CardCopyKit." + key : key }
    func german(hostLanguage: String?, systemLanguage: String?) -> Bool {
        embedded ? hostLanguage != "en" : systemLanguage?.hasPrefix("de") == true
    }
}
