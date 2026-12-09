import AppKit

/// Testing aid behind `--snapshot <dir>`: pictures of the app's windows,
/// drawn by the app itself. Unlike a screenshot it needs no Screen Recording
/// permission and works with the screen locked. Remote desktop panes are
/// saved separately, straight from the surface they display, because a
/// layer showing a surface does not draw into a bitmap, and so is the
/// cursor a pane shows when the remote desktop gave its pointer a shape.
@MainActor
enum Snapshot {
    static func write(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var desktops = 0
        var report: [String] = []
        defer { save(report.joined(separator: "\n").data(using: .utf8), as: "snapshot.txt", in: directory) }
        func note(_ line: String) {
            // As an argument: a pane's line holds a percent sign.
            NSLog("snapshot: %@", line)
            report.append(line)
        }
        // Every workspace window with what it shows around its sessions,
        // then every pane of it, then every tab of the pane with its
        // session, showing or not. For a terminal that includes the last
        // lines on its screen, which is how a run without a screenshot can
        // tell that the shell answered; like the pictures below, not
        // something to produce from the owner's own sessions.
        let workspaces = (NSApp.delegate as? AppDelegate)?.workspaces ?? []
        for (index, workspace) in workspaces.enumerated() {
            let window = workspace.window
            let panes = workspace.paneVC.panesInOrder
            let focused = panes.firstIndex { $0 === workspace.paneVC.focusedPane }.map { $0 + 1 } ?? 0
            var keyboard = "nowhere"
            if let view = window?.firstResponder as? NSView {
                keyboard = view.isDescendant(of: workspace.sidebar.view) ? "sidebar" : "elsewhere"
                for (number, pane) in panes.enumerated() where view.isDescendant(of: pane) {
                    let holder = pane.tabs.first { view.isDescendant(of: $0.content.view) }
                    keyboard = holder.map { $0 === pane.selectedTab ? "pane-\(number + 1), the tab showing" : "A TAB NOT SHOWING (\($0.title))" }
                        ?? "pane-\(number + 1), no session"
                }
            }
            note("workspace-\(index + 1) title=\(window?.title ?? "") panes=\(panes.count) tabs=\(workspace.paneVC.tabs.count) "
                + "focus=pane-\(focused) onScreen=\(window?.occlusionState.contains(.visible) == true) "
                + "\(workspace.chromeDescription) "
                + "filter=\(workspace.sidebar.filterText) search=\(workspace.searchText) keyboard=\(keyboard)")
            for (number, pane) in panes.enumerated() {
                let showing = pane.tabs.firstIndex { $0 === pane.selectedTab }.map { $0 + 1 } ?? 0
                note("  pane-\(number + 1) \(Int(pane.frame.width))x\(Int(pane.frame.height)) tabs=\(pane.tabs.count) showing=\(showing) "
                    + "strip=\(!pane.tabBar.isHidden)")
                for (position, tab) in pane.tabs.enumerated() {
                    let content = tab.content
                    note("    tab-\(position + 1) title=\(tab.title) dot=\(tab.status) "
                        + "session=\(type(of: content)):\(content.tabTitle)\(content.isLive ? "" : " (not live)")"
                        + "\(content.awaitsReconnect ? " (to reconnect)" : "") "
                        + "showing=\(tab === pane.selectedTab) hidden=\(content.view.isHidden)")
                    if let files = content as? SftpPaneView {
                        note("      files connected=\(files.model.isConnected) folder=\(files.model.path) status=\(files.model.status ?? "")")
                    }
                    var screen: String?
                    if let terminal = content as? TerminalSessionView {
                        note("      ssh \(terminal.tabTitle)")
                        screen = terminal.screenText
                    }
                    if let terminal = content as? LocalTerminalView {
                        note("      terminal \(terminal.snapshotDescription)")
                        screen = terminal.screenText
                    }
                    let lines = (screen ?? "").split(separator: "\n", omittingEmptySubsequences: true)
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    for line in lines.suffix(12) { note("      | \(line)") }
                }
            }
        }
        for (index, window) in NSApp.windows.enumerated() where window.isVisible {
            guard let view = window.contentView?.superview ?? window.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let name = "window-\(index).png"
            save(bitmap.representation(using: .png, properties: [:]), as: name, in: directory)
            note("\(name) \(Int(view.bounds.width))x\(Int(view.bounds.height)) \(type(of: window)) title=\(window.title)")
            for pane in remoteDesktops(in: view) {
                desktops += 1
                let name = "desktop-\(desktops).png"
                let image = pane.displayedImage()
                if let image {
                    save(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]), as: name, in: directory)
                }
                note("\(name) \(pane.snapshotDescription) saved=\(image != nil)")
                if let cursor = pane.cursorImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) {
                    save(cursor.representation(using: .png, properties: [:]), as: "pointer-\(desktops).png", in: directory)
                }
            }
        }
    }

    private static func save(_ data: Data?, as name: String, in directory: URL) {
        guard let data else { return }
        try? data.write(to: directory.appendingPathComponent(name))
    }

    private static func remoteDesktops(in view: NSView) -> [RdpSessionView] {
        var found: [RdpSessionView] = []
        if let pane = view as? RdpSessionView { found.append(pane) }
        for child in view.subviews { found += remoteDesktops(in: child) }
        return found
    }
}
