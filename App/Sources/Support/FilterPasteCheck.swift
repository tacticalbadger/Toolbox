import AppKit

/// Testing aid behind `--demo-filter-paste <connection id>`: presses ⌘V the
/// way the keyboard would (see `ShortcutPress`) and logs where it went.
///
/// 1. With the keyboard in the sidebar's filter and no session open.
/// 2. The same with the connection open. AppKit offers a key equivalent to
///    every view in the key window before the menu sees it, so a pane that
///    takes shortcuts it has no business with shows up here as a paste that
///    never reaches the field (a live remote desktop pane did exactly that
///    up to 0.3.1: "I can only paste into the filter once").
/// 3. The same into the toolbar's search field, which is the same filter:
///    the sidebar's field has to show what was pasted there.
/// 4. With the keyboard in the session's pane: the filter must stay as it
///    is, and the shortcut is the session's (a remote desktop gets the key,
///    which the test server counts as `keys=` in its log; a terminal gets
///    the text).
/// 5. A second session is opened (a local terminal). It gets a tab of the
///    same workspace, and the sidebar beside it is the one it was opened
///    from, untouched: filter, open folders, selection, place in the list.
///
/// The app has to be frontmost for this to mean anything: without a key
/// window the menu's Paste has nowhere to go either.
@MainActor
enum FilterPasteCheck {
    static func run(in workspace: WorkspaceWindowController, connection: Connection) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            workspace.sidebar.focusFilter()
            pressCommandV(pasting: "first-paste", in: workspace)
            report("before the session", expecting: "first-paste", in: workspace)
            workspace.open(connection)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                workspace.sidebar.focusFilter()
                pressCommandV(pasting: "second-paste", in: workspace)
                report("with the session open", expecting: "second-paste", in: workspace)
                workspace.window?.makeFirstResponder(workspace.searchField)
                pressCommandV(pasting: "search-paste", in: workspace)
                report("into the toolbar's search field", expecting: "search-paste", in: workspace)
                guard workspace.paneVC.liveSessionCount > 0 else {
                    NSLog("filter-paste: keyboard in the session: no live session to try")
                    return
                }
                workspace.window?.makeKeyAndOrderFront(nil)
                workspace.paneVC.focusedPane.focus()
                let before = workspace.sidebar.filterText
                pressCommandV(pasting: "third-paste", in: workspace)
                NSLog("filter-paste: keyboard in the session: filter untouched=\(workspace.sidebar.filterText == before) "
                    + "search untouched=\(workspace.searchText == before)")
                // 5. A second session gets a tab of the same workspace, and
                //    the sidebar is left as it is. To have more than a
                //    filter to compare, it gets a filter that leaves a long
                //    list (every folder is open while one is set), a
                //    selection, and is scrolled down.
                var view = workspace.sidebar.viewState
                view.filter = "o"
                view.selected = ["conn:\(connection.id)"]
                view.scrollOrigin.y = 120
                workspace.sidebar.adopt(view)
                let from = workspace.sidebar.viewState
                let windows = (NSApp.delegate as? AppDelegate)?.workspaces.count ?? 0, tabs = workspace.paneVC.tabs.count
                // A local terminal: a second connection to the same test
                // server would end the first one.
                workspace.openLocalTerminal()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    let to = workspace.sidebar.viewState
                    NSLog("filter-paste: second session: workspaces \(windows) -> \((NSApp.delegate as? AppDelegate)?.workspaces.count ?? 0), "
                        + "tabs \(tabs) -> \(workspace.paneVC.tabs.count), panes \(workspace.paneVC.paneCount), "
                        + "showing \(workspace.paneVC.focusedPane.selectedTab?.title ?? "-"); sidebar: "
                        + "filter kept=\(to.filter == from.filter) (\"\(to.filter)\", search \"\(workspace.searchText)\") "
                        + "open folders=\(to.expanded == from.expanded) (\(from.expanded.count) -> \(to.expanded.count)) "
                        + "selection=\(to.selected == from.selected) (\(to.selected.count)) "
                        + "scroll=\(to.scrollOrigin == from.scrollOrigin) (\(Int(from.scrollOrigin.y)) -> \(Int(to.scrollOrigin.y)))")
                }
            }
        }
    }

    private static func pressCommandV(pasting text: String, in workspace: WorkspaceWindowController) {
        guard let window = workspace.window else { return }
        // Paste reads the real clipboard: keep what it holds and put it
        // back before this returns.
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.savedItems()
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        ShortcutPress.command("v", in: window)
        pasteboard.restore(saved)
    }

    private static func report(_ step: String, expecting text: String, in workspace: WorkspaceWindowController) {
        let got = workspace.sidebar.filterText
        let live = (NSApp.delegate as? AppDelegate)?.sessions.filter { $0.isLive }.count ?? 0
        NSLog("filter-paste: \(step): active=\(NSApp.isActive) key=\(workspace.window?.isKeyWindow == true) "
            + "live=\(live) field=\"\(got)\" search=\"\(workspace.searchText)\" pasted=\(got == text && workspace.searchText == text)")
    }
}

private extension NSPasteboard {
    /// Every item with every representation it offers.
    func savedItems() -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboardItems ?? []).map { item in
            var saved: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { saved[type] = data }
            }
            return saved
        }
    }

    func restore(_ items: [[NSPasteboard.PasteboardType: Data]]) {
        clearContents()
        guard !items.isEmpty else { return }
        writeObjects(items.map { saved in
            let item = NSPasteboardItem()
            for (type, data) in saved { item.setData(data, forType: type) }
            return item
        })
    }
}
