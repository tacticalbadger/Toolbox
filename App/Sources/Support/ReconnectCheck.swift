import AppKit

/// Testing aid behind `--demo-reconnect <secs>`: reconnecting, without a
/// mouse. That many seconds after launch it goes through every tab of every
/// pane of every workspace and logs one `reconnect:` line for each: whether its
/// session is running, over or on its way up; what a right-click in the
/// middle of the pane comes to (the pane's menu with its items, or the
/// session's own business); and the items of the menu behind the strip
/// above the session, where an item that is greyed out says so. Then it
/// reconnects every session that can be, the way the menu's Reconnect
/// does, without the question a running shell is closed with.
///
/// The right-click is made up and handed to the code that decides about
/// it; no menu is put on screen.
@MainActor
enum ReconnectCheck {
    static func run() {
        let workspaces = (NSApp.delegate as? AppDelegate)?.workspaces ?? []
        for workspace in workspaces {
            let layout = workspace.paneVC
            for pane in layout.panesInOrder {
                // A right-click lands in the session that is showing, so
                // each tab of the pane is shown in turn; the one that was
                // showing is put back.
                let showing = pane.selectedTab
                for tab in pane.tabs {
                    pane.select(tab)
                    layout.setFocus(pane.id, makeFirstResponder: false)
                    let content = tab.content
                    let state = content.isLive ? "running" : (content.awaitsReconnect ? "over" : "not to be reconnected now")
                    let taken = rightClick(in: pane).flatMap { layout.clicked($0) }
                    let body = taken.map { "the tab's menu \(titles($0.1))" } ?? "left to the session"
                    let menu = layout.tabMenuProvider?(pane, tab).map(titles) ?? "none"
                    NSLog("%@", "reconnect: \(content.tabTitle): \(state); a right-click in it: \(body); "
                        + "the tab's menu: \(menu)")
                    if content.canReconnect { workspace.reconnect(content, asking: false) }
                }
                if let showing { pane.select(showing) }
            }
        }
    }

    /// A right-click in the middle of the pane's session, as the mouse
    /// would make it.
    private static func rightClick(in pane: PaneView) -> NSEvent? {
        guard let window = pane.window else { return nil }
        let middle = pane.point(in: .center)
        return NSEvent.mouseEvent(with: .rightMouseDown, location: middle, modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                  context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }

    /// A menu's items as the user would find them.
    private static func titles(_ menu: NSMenu) -> String {
        let items = menu.items.map { item -> String in
            if item.isSeparatorItem { return "|" }
            let off = item.action != nil && (item.target as? NSMenuItemValidation)?.validateMenuItem(item) == false
            return item.title + (off ? " (off)" : "")
        }
        return "[" + items.joined(separator: ", ") + "]"
    }
}
