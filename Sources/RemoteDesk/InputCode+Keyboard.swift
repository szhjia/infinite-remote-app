import RemoteCore

extension InputCode {
    var keyboardUsage: Int? {
        guard collectionPage == 1, collectionUsage == 6, page == 7, value != 0 else { return nil }
        return usage == Int(UInt32.max) ? value : usage
    }

    private func isKeyboardUsage(_ key: Int) -> Bool {
        keyboardUsage == key
    }

    var isKeyboardF5: Bool {
        isKeyboardUsage(0x3E)
    }

    var hasNativeKeyboardEvent: Bool {
        keyboardUsage.map { (4 ... 0xE7).contains($0) } ?? false
    }

    func isNativeKeyboardShortcut(_ shortcut: KeyboardShortcut) -> Bool {
        guard shortcut.modifiers.isEmpty else { return false }
        let usages: [UInt16: Int] = [36: 0x28, 53: 0x29, 123: 0x50, 124: 0x4F, 125: 0x51, 126: 0x52]
        guard let usage = usages[shortcut.keyCode] else { return false }
        return isKeyboardUsage(usage)
    }

    func isNativeVolume(up increasesVolume: Bool) -> Bool {
        let control = increasesVolume ? 0xE9 : 0xEA
        return collectionPage == 0x0C && collectionUsage == 1 && page == 0x0C
            && ((usage == control && value != 0) || (usage == Int(UInt32.max) && value == control))
    }
}
