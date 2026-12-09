import AppKit

/// Testing aid behind `--demo-reconnect <secs>`: reconnecting, without a
/// mouse. That many seconds after launch it goes through every pane of
/// every tab of every workspace and logs one `reconnect:` line for each: whether its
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
            // A right-click lands in the tab that is showing, so each tab
            // is shown in turn; the one that was showing is put back.
            let showing = workspace.selectedTab
            for tab in workspace.tabs {
                workspace.select(tab, takingKeyboard: false)
                for pane in tab.paneVC.panesInOrder {
                    guard let content = pane.content else { continue }
                    let state = content.isLive ? "running" : (content.awaitsReconnect ? "over" : "not to be reconnected now")
                    let taken = rightClick(in: pane).flatMap { tab.paneVC.clicked($0) }
                    let body = taken.map { "the pane's menu \(titles($0.1))" } ?? "left to the session"
                    let header = tab.paneVC.contextMenuProvider?(pane).map(titles) ?? "none"
                    // What the tabs that are not showing make of the same
                    // click: nothing, or it is theirs by mistake.
                    let others = workspace.tabs.filter { $0 !== tab }
                        .filter { other in rightClick(in: pane).flatMap { other.paneVC.clicked($0) } != nil }
                    NSLog("%@", "reconnect: \(content.tabTitle): \(state); a right-click in it: \(body); "
                        + "the strip's menu: \(header)"
                        + (others.isEmpty ? "" : "; TAKEN BY \(others.count) TAB(S) NOT SHOWING"))
                    if content.canReconnect { workspace.reconnect(pane, asking: false) }
                }
            }
            workspace.select(showing, takingKeyboard: false)
        }
    }

    /// A right-click in the middle of the pane, as the mouse would make it.
    private static func rightClick(in pane: PaneView) -> NSEvent? {
        guard let window = pane.window else { return nil }
        let middle = pane.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), to: nil)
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
