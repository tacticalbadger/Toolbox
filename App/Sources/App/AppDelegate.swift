import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var controllers: [WorkspaceWindowController] = []

    /// The workspace windows, in the order they were opened.
    var workspaces: [WorkspaceWindowController] { controllers }

    /// Every session of every pane of every workspace, showing or not.
    var sessions: [PaneContent] {
        controllers.flatMap { $0.paneVC.contents }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The tabs are the panes' own, one for every session; the
        // system's window tabs, and its menu items for them, are not used.
        NSWindow.allowsAutomaticWindowTabbing = false
        RdpPreferences.registerDefaults()
        MainMenu.install()
        _ = AppModel.shared
        Updates.shared.start()
        let controller = newWorkspaceWindow()
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            // Providers with auto-refresh run at launch, then on their timers.
            await ProviderSync.shared.syncAll(automatic: true)
            ProviderSync.shared.scheduleAutoRefresh()
            self.openConnectionFromArguments(in: controller)
        }
    }

    @objc func syncProviders(_ sender: Any?) {
        Task { @MainActor in
            await ProviderSync.shared.syncAll(automatic: false)
        }
    }

    @objc func lockVault(_ sender: Any?) {
        VaultManager.shared.lock()
    }

    @objc func toggleVaultAuthentication(_ sender: Any?) {
        VaultManager.shared.requiresAuthentication.toggle()
    }

    @objc func toggleAutomaticUpdateChecks(_ sender: Any?) {
        Updates.shared.checksAutomatically.toggle()
    }

    /// The View ▸ Remote Desktop switches; each item carries its
    /// `RdpPreferences` key.
    @objc func toggleRemoteDesktopPreference(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        RdpPreferences.toggle(key)
    }

    /// View ▸ Remote Desktop ▸ Show Clipboard Log: the file in the Finder,
    /// or its folder while nothing has been logged yet.
    @objc func showClipboardLog(_ sender: Any?) {
        ClipboardLog.flush()
        let url = ClipboardLog.url
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let folder = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
    }

    /// `Toolbox --connect <name or id>` opens that connection on launch;
    /// `--files <name or id>` opens its SFTP browser.
    private func openConnectionFromArguments(in controller: WorkspaceWindowController) {
        let args = CommandLine.arguments
        for (index, flag) in args.enumerated() where index + 1 < args.count {
            let wanted = args[index + 1]
            let action: ((Connection) -> Void)?
            switch flag {
            case "--connect": action = { controller.open($0) }
            case "--files": action = { controller.openFiles($0) }
            default: action = nil
            }
            guard let action else { continue }
            guard let connection = AppModel.shared.connections.first(where: { $0.id == wanted || $0.name == wanted }) else {
                NSLog("\(flag): no connection named \(wanted)")
                continue
            }
            action(connection)
        }
        // Testing aid: save pictures of the app's windows, drawn by the app
        // itself, a few seconds after launch (`--snapshot-after <secs>`).
        if let index = args.firstIndex(of: "--snapshot"), index + 1 < args.count {
            let directory = URL(fileURLWithPath: args[index + 1], isDirectory: true)
            let delay = args.firstIndex(of: "--snapshot-after").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 6
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                Snapshot.write(to: directory)
            }
        }
        // Testing aid for the update rehearsal (tools/e2e/update-rehearsal.sh):
        // `--updater-feed <url>` makes this run look for updates in that
        // feed (a run against a test store looks nowhere otherwise), and
        // `--demo-update` looks two seconds after launch instead of at the
        // next scheduled time.
        if args.contains("--demo-update") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                NSLog("updates: looking for an update (active: \(Updates.shared.isActive))")
                Updates.shared.checkInBackground()
            }
        }
        // And `--demo-update-window` does what Toolbox ▸ Check for Updates…
        // does, so `--snapshot` can show the window a user gets.
        if args.contains("--demo-update-window") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                Updates.shared.checkForUpdates(nil)
            }
        }
        // Testing aids: `--local-terminal` opens a terminal on this Mac the
        // way File ▸ New Local Terminal does (repeatable), and
        // `--demo-type <text>` types that line into the first one two
        // seconds later (`--demo-type-after <secs>` for another moment).
        // Typing is for runs against a store named in the environment
        // only: a launch argument must not be a way to run commands in the
        // owner's everyday app.
        for _ in args.filter({ $0 == "--local-terminal" }) {
            controller.openLocalTerminal()
        }
        if let index = args.firstIndex(of: "--demo-type"), index + 1 < args.count {
            let line = args[index + 1]
            let delay = args.firstIndex(of: "--demo-type-after").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 2
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard !AppModel.shared.usesDefaultStore else {
                    NSLog("--demo-type: ignored, this is not a run against a test store")
                    return
                }
                let terminals = self.sessions.compactMap { $0 as? LocalTerminalView }
                guard let terminal = terminals.first else {
                    NSLog("--demo-type: no local terminal is open")
                    return
                }
                terminal.type(line + "\r")
            }
        }
        // Testing aid: `--demo-key <letter>` (repeatable) presses ⌘ and
        // that letter with the keyboard wherever it is, the first after
        // 3 s and each further one 2 s later; a capital adds ⇧. `T` is
        // File ▸ New Local Terminal, `f` Edit ▸ Find. Behind another app
        // there is no key window to press anything in: then the menu item
        // with that shortcut is carried out by hand in the newest
        // workspace (see ShortcutPress), and the log says which it was.
        let keys = args.indices.filter { args[$0] == "--demo-key" && $0 + 1 < args.count }.compactMap { args[$0 + 1].first }
        for (position, key) in keys.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3 + Double(position) * 2) {
                if ShortcutPress.command(key) {
                    NSLog("--demo-key \(key): pressed in the key window")
                } else if let window = self.controllers.last?.window {
                    NSLog("--demo-key \(key): not in front, menu item by hand: \(ShortcutPress.performMenuItem(for: key, in: window))")
                } else {
                    NSLog("--demo-key \(key): no window")
                }
            }
        }
        // The tab aids count the tabs of the first workspace from 1, pane
        // after pane in the order of the layout, as they are at that
        // moment; panes are counted the same way.
        func tab(_ number: Int) -> (pane: PaneView, tab: SessionTab)? {
            let all = controller.paneVC.panesInOrder.flatMap { pane in pane.tabs.map { (pane, $0) } }
            return all.indices.contains(number - 1) ? all[number - 1] : nil
        }
        func number(after flag: String) -> Int? {
            args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil }
        }
        // Testing aid: show the nth tab after 3 s, as a click on it does,
        // and the last one again after 6 s, to see what a session shows
        // after its tab was out of sight. `--demo-select-tab-stay` leaves
        // it at the first of the two.
        if let wanted = number(after: "--demo-select-tab") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let (pane, picked) = tab(wanted) else {
                    NSLog("--demo-select-tab: there is no tab \(wanted)")
                    return
                }
                controller.paneVC.setFocus(pane.id, makeFirstResponder: false)
                pane.select(picked, takingKeyboard: true)
                NSLog("%@", "select-tab: tab \(wanted) (\(picked.title)) is showing")
                guard !args.contains("--demo-select-tab-stay") else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    guard let last = pane.tabs.last else { return }
                    controller.paneVC.setFocus(pane.id, makeFirstResponder: false)
                    pane.select(last, takingKeyboard: true)
                }
            }
        }
        // Testing aid: `--demo-next-tab` does Window ▸ Show Next Tab in the
        // first workspace after 6 s (after the drops of `--demo-drop`),
        // from whatever has the keyboard there, up the responder chain.
        if args.contains("--demo-next-tab") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                let before = controller.paneVC.focusedPane.selectedTab?.title ?? "-"
                let taken = controller.window?.firstResponder?
                    .tryToPerform(#selector(WorkspaceWindowController.showNextTab(_:)), with: nil)
                NSLog("%@", "next-tab: \(taken == true ? "taken" : "nobody took it"): \(before) -> "
                    + (controller.paneVC.focusedPane.selectedTab?.title ?? "-"))
            }
        }
        // Testing aid: `--demo-control-tab` presses ⌃Tab after 9 s and
        // again after 10.5 s, then ⌃⇧Tab after 12 s, with the keyboard
        // wherever it is (after `--demo-select-tab`: in a session), and
        // logs which tab each left showing in the pane that has the focus.
        // Only an app in front has a key window to press them in.
        if args.contains("--demo-control-tab") {
            for (delay, back) in [(9.0, false), (10.5, false), (12.0, true)] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    let before = controller.paneVC.focusedPane.selectedTab?.title ?? "-"
                    let holder = controller.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing"
                    let pressed = ShortcutPress.controlTab(back: back)
                    NSLog("%@", "control-tab: \(back ? "⌃⇧Tab" : "⌃Tab") with the keyboard in \(holder): "
                        + (pressed ? "\(before) -> \(controller.paneVC.focusedPane.selectedTab?.title ?? "-")"
                            : "not in front, nothing pressed"))
                }
            }
        }
        // Testing aid: `--demo-close-tab <n>` closes the nth tab after
        // 6 s (after the drops of `--demo-drop`), as its × does, without
        // the question.
        if let wanted = number(after: "--demo-close-tab") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                guard let (pane, picked) = tab(wanted) else {
                    NSLog("--demo-close-tab: there is no tab \(wanted)")
                    return
                }
                NSLog("%@", "close-tab: tab \(wanted) (\(picked.title))")
                controller.close(picked, in: pane, asking: false)
            }
        }
        // Testing aid: `--demo-drop <what> <pane> <where>` (repeatable)
        // lets a tab or a sidebar connection go on a pane as a drag does,
        // without a mouse (see DropCheck): `<what>` is a tab's number or a
        // connection's id, `<where>` one of left, right, top, bottom,
        // center and strip. The first after 3 s, each further one 1.5 s
        // later. `--demo-drag-out <n>` lets the nth tab go outside every
        // window after 3 s, which makes it a window of its own.
        let drops = args.indices.filter { args[$0] == "--demo-drop" && $0 + 3 < args.count }
            .map { (args[$0 + 1], Int(args[$0 + 2]) ?? 0, args[$0 + 3]) }
        for (position, (what, paneNumber, place)) in drops.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3 + Double(position) * 1.5) {
                let panes = controller.paneVC.panesInOrder
                guard panes.indices.contains(paneNumber - 1) else {
                    NSLog("--demo-drop: there is no pane \(paneNumber)")
                    return
                }
                let pane = panes[paneNumber - 1]
                if let wanted = Int(what) {
                    guard let (_, picked) = tab(wanted) else {
                        NSLog("--demo-drop: there is no tab \(wanted)")
                        return
                    }
                    DropCheck.drop(picked, on: pane, at: place, paneNumber: paneNumber, in: controller)
                } else if let connection = AppModel.shared.connections.first(where: { $0.id == what || $0.name == what }) {
                    DropCheck.drop(connection, on: pane, at: place, paneNumber: paneNumber, in: controller)
                } else {
                    NSLog("--demo-drop: neither a tab's number nor a connection: \(what)")
                }
            }
        }
        if let wanted = number(after: "--demo-drag-out") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let (pane, picked) = tab(wanted) else {
                    NSLog("--demo-drag-out: there is no tab \(wanted)")
                    return
                }
                DropCheck.letGoOutside(picked, of: pane, in: controller)
            }
        }
        // Testing aids: `--demo-new-workspace` opens a second workspace
        // after 2 s, as File ▸ New Workspace does, and `--demo-move-tab <n>`
        // moves the nth tab of the first workspace into the newest one
        // after 4 s, as Move to Workspace in the tab's menu does.
        if args.contains("--demo-new-workspace") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.newWorkspace(nil)
                NSLog("new-workspace: \(self.controllers.count) workspaces")
            }
        }
        if let wanted = number(after: "--demo-move-tab") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                guard let (_, picked) = tab(wanted), let target = self.controllers.last, target !== controller else {
                    NSLog("--demo-move-tab: there is no tab \(wanted), or no other workspace")
                    return
                }
                let moved = target.paneVC.drop(picked.id, on: target.paneVC.focusedPane, .strip(Int.max))
                NSLog("%@", "move-tab: tab \(wanted) (\(picked.title)) to workspace \(self.controllers.count): \(moved ? "moved" : "refused")")
            }
        }
        // Testing aid: `--demo-search <text>` types into the toolbar's
        // search field of the first workspace after 3 s, through the
        // field's own editor, and a second later presses Return there
        // (`--demo-search-open`: and, a second after that, Return in the
        // list, which opens what is selected). One `search:` line each.
        if let index = args.firstIndex(of: "--demo-search"), index + 1 < args.count {
            let text = args[index + 1]
            func report(_ step: String) {
                NSLog("%@", "search: \(step): toolbar=\"\(controller.searchText)\" sidebar=\"\(controller.sidebar.filterText)\" "
                    + controller.sidebar.listDescription)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let field = controller.searchField
                controller.window?.makeFirstResponder(field)
                guard let editor = field.currentEditor() as? NSTextView else {
                    NSLog("search: the toolbar's field took no keyboard (in a window: \(field.window != nil))")
                    return
                }
                editor.insertText(text, replacementRange: editor.selectedRange())
                report("typed")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                    report("Return in the field")
                    guard args.contains("--demo-search-open") else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        controller.sidebar.pressReturnInList()
                        report("Return in the list")
                    }
                }
            }
        }
        // Testing aid: ⌘V into the sidebar's filter, before and after that
        // connection is opened (see FilterPasteCheck).
        if let index = args.firstIndex(of: "--demo-filter-paste"), index + 1 < args.count {
            let wanted = args[index + 1]
            if let connection = AppModel.shared.connections.first(where: { $0.id == wanted || $0.name == wanted }) {
                FilterPasteCheck.run(in: controller, connection: connection)
            } else {
                NSLog("--demo-filter-paste: no connection named \(wanted)")
            }
        }
        // Testing aid: after 4 s, bring a remote desktop under the mouse and
        // log the cursor the system shows over it (see PointerCheck).
        if args.contains("--demo-pointer") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                PointerCheck.run()
            }
        }
        // Testing aid: after 4 s, press ⌘ shortcuts in a remote desktop and
        // log what became of them (see RdpKeysCheck).
        if args.contains("--demo-rdp-keys") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                RdpKeysCheck.run()
            }
        }
        // Testing aid: do Split Right after 2 s, which makes an empty pane
        // beside the one that has the focus and resizes what is in that
        // one. A second ahead of `--demo-drop`, which can then put a tab
        // into the empty pane.
        if args.contains("--demo-split") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                controller.splitRight(nil)
                NSLog("%@", "split: \(DropCheck.layout(of: controller))")
            }
        }
        // Testing aid: `--demo-detach-tab <n>` makes the nth tab a window
        // of its own after 3 s, as Move Tab to New Window does. That
        // window is the newest workspace: the second, when there was one.
        if let wanted = number(after: "--demo-detach-tab") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let (_, picked) = tab(wanted) else {
                    NSLog("--demo-detach-tab: there is no tab \(wanted)")
                    return
                }
                let made = controller.detach(picked) != nil
                NSLog("%@", "detach-tab: tab \(wanted) (\(picked.title)) \(made ? "is a window of its own" : "was left where it is")")
            }
        }
        // Testing aid: `--demo-terminal-from <n>` opens a local terminal
        // after 5 s the way File ▸ New Local Terminal does with the nth
        // workspace window (from 1, in the order opened) in front: to see
        // where a session goes that is opened from a window of its
        // sessions only.
        if let index = args.firstIndex(of: "--demo-terminal-from"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                guard self.controllers.indices.contains(number - 1) else {
                    NSLog("--demo-terminal-from: there is no workspace \(number)")
                    return
                }
                self.controllers[number - 1].newLocalTerminal(nil)
            }
        }
        // Testing aid: `--demo-toggle-sidebar <n>` asks for the sidebar of
        // the nth workspace window after 5 s, as View ▸ Toggle Sidebar
        // does: from whatever has the keyboard in that window, up the
        // responder chain.
        if let index = args.firstIndex(of: "--demo-toggle-sidebar"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                guard self.controllers.indices.contains(number - 1), let window = self.controllers[number - 1].window else {
                    NSLog("--demo-toggle-sidebar: there is no workspace \(number)")
                    return
                }
                let taken = window.firstResponder?.tryToPerform(#selector(NSSplitViewController.toggleSidebar(_:)), with: nil)
                NSLog("%@", "toggle-sidebar: workspace \(number): \(taken == true ? "taken" : "nobody took it")")
            }
        }
        // Testing aid: `--demo-rejoin-tabs <n>` sends the nth workspace
        // window back to the strip it can go to after 6 s, as Move Window
        // Back to Tabs does.
        if let index = args.firstIndex(of: "--demo-rejoin-tabs"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                guard self.controllers.indices.contains(number - 1) else {
                    NSLog("--demo-rejoin-tabs: there is no workspace \(number)")
                    return
                }
                self.controllers[number - 1].rejoinTabs(nil)
            }
        }
        // Testing aid: `--demo-menus` logs the menu bar after 3 s, one
        // `menus:` line per menu with its items and their shortcuts: the
        // app's own and the ones AppKit adds for tabs.
        if args.contains("--demo-menus") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] {
                    menu.update()
                    let items = menu.items.map { item -> String in
                        if item.isSeparatorItem { return "|" }
                        var keys = ""
                        if !item.keyEquivalent.isEmpty {
                            let flags = item.keyEquivalentModifierMask
                            keys = " (" + (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
                                + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "")
                                + item.keyEquivalent.uppercased() + ")"
                        }
                        return item.title + keys + (item.isEnabled ? "" : " (off)")
                    }
                    NSLog("%@", "menus: \(menu.title): \(items.joined(separator: ", "))")
                }
            }
        }
        // Testing aid: `--demo-files-open <name>` opens the entry of that
        // name in the first file browser after 3 s, as a double-click does:
        // a folder to be in when the browser is reconnected.
        if let index = args.firstIndex(of: "--demo-files-open"), index + 1 < args.count {
            let name = args[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let browsers = self.sessions.compactMap { $0 as? SftpPaneView }
                guard let model = browsers.first?.model, let entry = model.entries.first(where: { $0.name == name }) else {
                    NSLog("%@", "--demo-files-open: no file browser shows \(name)")
                    return
                }
                model.open(entry)
            }
        }
        // Testing aid: `--demo-reconnect <secs>` reconnects every session
        // after that long and logs what a right-click in each pane comes to
        // (see ReconnectCheck).
        if let index = args.firstIndex(of: "--demo-reconnect"), index + 1 < args.count,
           let after = Double(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { ReconnectCheck.run() }
        }
        // Testing aid: `--demo-window-size <width> <height>` gives the first
        // workspace's window that size after 7 s, as dragging its corner
        // does in the end: what the panes make of the room, and what a
        // remote desktop makes of its pane's new size.
        if let index = args.firstIndex(of: "--demo-window-size"), index + 2 < args.count,
           let width = Double(args[index + 1]), let height = Double(args[index + 2]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
                controller.window?.setContentSize(NSSize(width: width, height: height))
                NSLog("%@", "window-size: \(Int(width))x\(Int(height))")
            }
        }
        // Testing aid: close the pane that has the focus, with every tab in
        // it, after 6 s (after the drops of `--demo-drop`), as File ▸ Close
        // Pane does, without the question.
        if args.contains("--demo-close") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                controller.paneVC.closePane(controller.paneVC.focusedPane.id)
                NSLog("%@", "close-pane: \(DropCheck.layout(of: controller))")
            }
        }
        // Testing aids: open an editor sheet straight away.
        if let index = args.firstIndex(of: "--edit-connection"), index + 1 < args.count {
            let wanted = args[index + 1]
            controller.edit(wanted == "new" ? nil : AppModel.shared.connections.first { $0.id == wanted || $0.name == wanted })
        }
        if let index = args.firstIndex(of: "--edit-provider"), index + 1 < args.count {
            let wanted = args[index + 1]
            controller.editProvider(wanted == "new" ? nil : AppModel.shared.providers.first { $0.id == wanted || $0.name == wanted })
        }
        if let index = args.firstIndex(of: "--edit-credential"), index + 1 < args.count {
            let wanted = args[index + 1]
            controller.editCredential(wanted == "new" ? nil : AppModel.shared.credentials.first { $0.id == wanted || $0.name == wanted })
        }
        // Testing aid: `--demo-secrets <connection|credential|provider>`
        // puts a password of each kind the user can type in into the vault
        // (a connection's own, a credential's with a key passphrase, the
        // fixture provider's bind account), then opens the editor named.
        // With `-demoShowSecrets YES` the fields show what is stored, as
        // the eye would. For a run against a test store only: it writes to
        // the store and the vault.
        if let index = args.firstIndex(of: "--demo-secrets"), index + 1 < args.count {
            let editor = args[index + 1]
            Task { @MainActor in
                guard !AppModel.shared.usesDefaultStore else {
                    NSLog("--demo-secrets: ignored, this is not a run against a test store")
                    return
                }
                do {
                    let connection = try await AppModel.shared.save(
                        Connection(id: "stored-local", name: "Stored password (fixture)", kind: .rdp, host: "127.0.0.1",
                                   port: 3390, username: "demo", auth: .storedPassword, folder: nil, tags: [], source: nil),
                        storedPassword: "fixture-password")
                    let credential = try await AppModel.shared.saveCredential(
                        Credential(id: "vault-fixture", name: "Vault login (fixture)", username: "CORP\\jdoe", kind: .vault,
                                   folder: nil, hasPrivateKey: false, tags: [], source: nil),
                        secret: Secret(password: "fixture-password", privateKey: nil, passphrase: "fixture-passphrase"))
                    let bind = ProviderRole.bind.managedId(provider: "ad-fake")
                    try await VaultManager.shared.unlockedVault().setSecret(
                        id: bind, secret: Secret(password: "fixture-bind-password", privateKey: nil, passphrase: nil))
                    NSLog("demo-secrets: stored for \(connection.id), \(credential.id) and \(bind)")
                    switch editor {
                    case "connection": controller.edit(connection)
                    case "credential": controller.editCredential(credential)
                    case "provider": controller.editProvider(AppModel.shared.provider("ad-fake"))
                    default: NSLog("--demo-secrets: no editor called \(editor)")
                    }
                } catch {
                    NSLog("demo-secrets: failed: \(describe(error))")
                }
            }
        }
        // Testing aid: exercise a provider-owned account's save and removal.
        if let index = args.firstIndex(of: "--demo-provider-account"), index + 1 < args.count,
           let provider = AppModel.shared.providers.first(where: { $0.id == args[index + 1] }) {
            Task { @MainActor in
                do {
                    var draft = ProviderDraft(provider)
                    draft.bind = RoleCredentialDraft(mode: .specify, username: "CORP\\svc-toolbox", password: "fixture-password")
                    try await AppModel.shared.saveProvider(draft)
                    let managed = AppModel.shared.managedCredentials(of: provider.id)
                    let secret = try VaultManager.shared.vault.getSecret(id: ProviderRole.bind.managedId(provider: provider.id))
                    NSLog("provider-account: saved; managed=\(managed.map(\.id)) folder=\(managed.first?.folder ?? "-") vaultPasswordStored=\(secret.password == "fixture-password")")
                    draft = ProviderDraft(AppModel.shared.provider(provider.id)!)
                    NSLog("provider-account: reloaded draft mode=\(draft.bind.mode.rawValue) hasStored=\(draft.bind.hasStored)")
                    draft.bind = RoleCredentialDraft(mode: .existing, credentialId: "op-fake:i1")
                    try await AppModel.shared.saveProvider(draft)
                    let after = AppModel.shared.managedCredentials(of: provider.id)
                    let bindNow = AppModel.shared.provider(provider.id).flatMap { p -> String? in
                        if case .activeDirectory(_, _, let bind, _, _, _, _) = p.kind { return bind }
                        return nil
                    }
                    let gone = (try? VaultManager.shared.vault.getSecret(id: ProviderRole.bind.managedId(provider: provider.id))) == nil
                    NSLog("provider-account: switched; managed=\(after.map(\.id)) bind=\(bindNow ?? "-") vaultSecretRemoved=\(gone)")
                } catch {
                    NSLog("provider-account: failed: \(describe(error))")
                }
            }
        }
        // Testing aid: rename a provider the way its editor would, shortly
        // after launch, and log where its folder went (or why it stayed).
        if let index = args.firstIndex(of: "--demo-provider-rename"), index + 2 < args.count {
            let wanted = args[index + 1], name = args[index + 2]
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                Task { @MainActor in
                    guard let provider = AppModel.shared.provider(wanted) else {
                        NSLog("provider-rename: no provider with id \(wanted)")
                        return
                    }
                    var draft = ProviderDraft(provider)
                    draft.name = name
                    if let problem = draft.validationError {
                        NSLog("provider-rename: refused by the editor: \(problem)")
                        return
                    }
                    do {
                        let stored = try await AppModel.shared.saveProvider(draft)
                        NSLog("provider-rename: \(provider.folder) -> \(stored.folder), named \(stored.name)")
                    } catch {
                        NSLog("provider-rename: refused: \(describe(error))")
                    }
                }
            }
        }
        // Testing aid: rename or move a folder shortly after launch.
        if let index = args.firstIndex(of: "--demo-folder-rename"), index + 2 < args.count {
            let from = args[index + 1], to = args[index + 2]
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                do {
                    try AppModel.shared.renameFolder(from, to: to)
                    NSLog("folder-rename: \(from) -> \(to)")
                } catch {
                    NSLog("folder-rename: refused: \(describe(error))")
                }
            }
        }
        if let index = args.firstIndex(of: "--set-folder-credential"), index + 1 < args.count {
            controller.setFolderCredential(args[index + 1])
        }
        // Testing aid: unlock the vault right away and log how it went.
        if args.contains("--unlock-vault") {
            Task { @MainActor in
                do {
                    _ = try await VaultManager.shared.unlockedVault()
                    NSLog("vault unlocked")
                } catch {
                    NSLog("vault unlock failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            newWorkspaceWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let live = controllers.reduce(0) { $0 + $1.sessionsToWarnAbout }
        if live > 0,
           !Prompts.confirm(title: "Quit Toolbox?",
                            message: "\(live) active session\(live == 1 ? "" : "s") will be disconnected.",
                            ok: "Quit") {
            return .terminateCancel
        }
        controllers.forEach { $0.terminateAll() }
        return .terminateNow
    }

    // MARK: Workspaces

    /// File ▸ New Workspace: another window with a sidebar and tabs of its
    /// own. It starts out with the sidebar looking as in the one it was
    /// asked for from.
    @objc func newWorkspace(_ sender: Any?) {
        let front = frontWholeWorkspace
        let workspace = newWorkspaceWindow()
        if let front { workspace.matchSidebar(of: front) }
    }

    /// File ▸ New Local Terminal ends up here when no workspace window is
    /// open to take it.
    @objc func newLocalTerminal(_ sender: Any?) {
        newWorkspaceWindow().openLocalTerminal()
    }

    /// The workspace window in front that is a whole workspace, not one
    /// that shows its sessions only.
    var frontWholeWorkspace: WorkspaceWindowController? {
        let inFront = NSApp.orderedWindows.lazy.compactMap { $0.windowController as? WorkspaceWindowController }
            .first { !$0.standsAlone }
        return inFront ?? controllers.first { !$0.standsAlone }
    }

    /// The tab with that id, with the workspace and the pane it is in.
    func tab(_ id: UUID) -> (WorkspaceWindowController, PaneView, SessionTab)? {
        for workspace in controllers {
            for pane in workspace.paneVC.panesInOrder {
                if let tab = pane.tab(id) { return (workspace, pane, tab) }
            }
        }
        return nil
    }

    /// A new workspace window: with an empty pane, or made of a tab that
    /// was taken out of another workspace (`standsAlone`: showing that
    /// session only, in a window of the size and at the place given).
    @discardableResult
    func newWorkspaceWindow(adopting tab: SessionTab? = nil, standsAlone: Bool = false,
                            contentSize: NSSize? = nil, topLeft: NSPoint? = nil) -> WorkspaceWindowController {
        let beside = (NSApp.keyWindow ?? NSApp.mainWindow).flatMap { $0.windowController as? WorkspaceWindowController }?.window
        let controller = WorkspaceWindowController(adopting: tab, standsAlone: standsAlone)
        controllers.append(controller)
        if let window = controller.window {
            if let contentSize { window.setContentSize(contentSize) }
            if let topLeft {
                window.setFrameTopLeftPoint(topLeft)
            } else if let beside {
                // A little down and to the right of the window it was asked
                // for from, not exactly over it.
                window.setFrameTopLeftPoint(NSPoint(x: beside.frame.minX + 28, y: beside.frame.maxY - 28))
            }
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return controller
    }

    func windowControllerDidClose(_ controller: WorkspaceWindowController) {
        controllers.removeAll { $0 === controller }
    }

    // MARK: App menu

    @objc func checkForUpdates(_ sender: Any?) {
        Updates.shared.checkForUpdates(sender)
    }

    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Toolbox",
            .version: "core \(coreVersion())",
        ])
    }

    // MARK: View menu

    @objc func selectTheme(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let theme = TerminalTheme.all.first(where: { $0.id == id }) else { return }
        ThemeStore.shared.current = theme
    }

    @objc func increaseFontSize(_ sender: Any?) { ThemeStore.shared.fontSize += 1 }
    @objc func decreaseFontSize(_ sender: Any?) { ThemeStore.shared.fontSize -= 1 }
    @objc func resetFontSize(_ sender: Any?) { ThemeStore.shared.fontSize = ThemeStore.defaultFontSize }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(selectTheme(_:)) {
            let id = menuItem.representedObject as? String
            menuItem.state = id == ThemeStore.shared.current.id ? .on : .off
        }
        if menuItem.action == #selector(toggleVaultAuthentication(_:)) {
            menuItem.state = VaultManager.shared.requiresAuthentication ? .on : .off
        }
        if menuItem.action == #selector(toggleAutomaticUpdateChecks(_:)) {
            menuItem.state = Updates.shared.checksAutomatically ? .on : .off
            return Updates.shared.isActive
        }
        if menuItem.action == #selector(checkForUpdates(_:)) {
            return Updates.shared.canCheckForUpdates
        }
        if menuItem.action == #selector(toggleRemoteDesktopPreference(_:)), let key = menuItem.representedObject as? String {
            menuItem.state = UserDefaults.standard.bool(forKey: key) ? .on : .off
        }
        return true
    }
}
