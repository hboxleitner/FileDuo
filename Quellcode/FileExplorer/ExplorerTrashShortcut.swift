// Pure keyboard policy; no filesystem operations.
enum ExplorerTrashShortcut {
    static func matches(keyCode: UInt16, characters: String?, commandOnly: Bool) -> Bool {
        guard commandOnly, keyCode != 117 else { return false } // not forward delete
        return keyCode == 51 || characters == "\u{7f}" || characters == "\u{8}"
    }
    static func permits(textEditing: Bool, modal: Bool, preview: Bool, repeated: Bool, hasSelection: Bool) -> Bool {
        !textEditing && !modal && !preview && !repeated && hasSelection
    }
}
