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
        // Every workspace tab with what is in it, whichever one is showing.
        // For a terminal that includes the last lines on its screen,
        // which is how a run without a screenshot can tell that the shell
        // answered; like the pictures below, not something to produce from
        // the owner's own sessions.
        let workspaces = (NSApp.delegate as? AppDelegate)?.workspaces ?? []
        for (index, workspace) in workspaces.enumerated() {
            let window = workspace.window
            let sessions = workspace.paneVC.contents.map {
                "\(type(of: $0)):\($0.tabTitle)\($0.isLive ? "" : " (not live)")\($0.awaitsReconnect ? " (to reconnect)" : "")"
            }
            note("workspace-\(index + 1) title=\(window?.title ?? "") panes=\(workspace.paneVC.paneCount) "
                + "sessions=[\(sessions.joined(separator: " | "))] "
                + "tabs=\(window?.tabbedWindows?.count ?? 1) selected=\(window?.tabGroup?.selectedWindow === window) "
                + "onScreen=\(window?.occlusionState.contains(.visible) == true) "
                + "\(workspace.chromeDescription) "
                + "filter=\(workspace.sidebar.filterText)")
            for case let files as SftpPaneView in workspace.paneVC.contents {
                note("  files connected=\(files.model.isConnected) folder=\(files.model.path) status=\(files.model.status ?? "")")
            }
            for case let terminal as TerminalSessionView in workspace.paneVC.contents {
                note("  ssh \(terminal.tabTitle)")
                let lines = terminal.screenText.split(separator: "\n", omittingEmptySubsequences: true)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                for line in lines.suffix(12) { note("  | \(line)") }
            }
            for case let terminal as LocalTerminalView in workspace.paneVC.contents {
                note("  terminal \(terminal.snapshotDescription)")
                let lines = terminal.screenText.split(separator: "\n", omittingEmptySubsequences: true)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                for line in lines.suffix(12) { note("  | \(line)") }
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
