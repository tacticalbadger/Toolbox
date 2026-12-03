import AppKit

/// Testing aid behind `--demo-rdp-keys`: what the Mac's ⌘ key comes to in
/// a remote desktop. After 4 s it plays five strokes into the first remote
/// desktop pane, a second apart, by handing the pane the events the
/// keyboard would produce (⌘ down, the key, ⌘ up), and logs one
/// `rdp-keys:` line each. What the remote made of them is in the test
/// server's log, which names every key it sees (`key: down 1d`):
///
/// 1. ⌘V: Control+V (`down 1d`, `down 2f`, `up 2f`, `up 1d`) and no
///    Windows key (`e0 5b`).
/// 2. ⌘ alone: the Windows key down and up, which opens the Start menu.
/// 3. ⌘E: the Windows key held around E (`12`).
/// 4. ⌘W, which the Mac keeps: nothing.
/// 5. ⌘V with View ▸ Remote Desktop's Control shortcuts switched off for
///    the moment: the Windows key held around V.
///
/// The events go to the pane directly, so the app need not be in front;
/// the menu never sees them (⌘W closes nothing here).
@MainActor
enum RdpKeysCheck {
    private static let command: UInt16 = 0x37

    static func run() {
        let panes = (NSApp.delegate as? AppDelegate)?.workspaces.flatMap { $0.paneVC.contents } ?? []
        guard let pane = panes.compactMap({ $0 as? RdpSessionView }).first, pane.isLive, let window = pane.window else {
            NSLog("rdp-keys: no live remote desktop")
            return
        }
        window.makeFirstResponder(pane)
        let strokes: [(String, UInt16?, String)] = [
            ("⌘V", 0x09, "v"), ("⌘ alone", nil, ""), ("⌘E", 0x0E, "e"), ("⌘W", 0x0D, "w"), ("⌘V, plain", 0x09, "v"),
        ]
        for (position, stroke) in strokes.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(position)) {
                let plain = stroke.0.hasSuffix("plain")
                let defaults = UserDefaults.standard
                let before = defaults.object(forKey: RdpPreferences.macShortcutsKey)
                if plain { defaults.set(false, forKey: RdpPreferences.macShortcutsKey) }
                defer {
                    if plain { defaults.set(before, forKey: RdpPreferences.macShortcutsKey) }
                }
                var taken: Bool?
                if let down = modifier(pressed: true, in: window) { pane.flagsChanged(with: down) }
                if let keyCode = stroke.1, let key = key(keyCode, stroke.2, in: window) {
                    taken = pane.performKeyEquivalent(with: key)
                }
                if let up = modifier(pressed: false, in: window) { pane.flagsChanged(with: up) }
                NSLog("%@", "rdp-keys: \(stroke.0): " + (taken.map { $0 ? "taken by the pane" : "left to the Mac" } ?? "no key"))
            }
        }
    }

    /// ⌘ going down or up, as the left ⌘ key reports it.
    private static func modifier(pressed: Bool, in window: NSWindow) -> NSEvent? {
        // 0x08 is the bit the keyboard driver sets for the left ⌘ key.
        let flags: NSEvent.ModifierFlags = pressed ? [.command, NSEvent.ModifierFlags(rawValue: 0x08)] : []
        return NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                keyCode: command)
    }

    private static func key(_ keyCode: UInt16, _ character: String, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, NSEvent.ModifierFlags(rawValue: 0x08)],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, characters: character, charactersIgnoringModifiers: character,
                         isARepeat: false, keyCode: keyCode)
    }
}
