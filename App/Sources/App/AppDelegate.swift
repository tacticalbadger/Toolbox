import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private var controllers: [WorkspaceWindowController] = []

    /// The workspace windows, in the order they were opened.
    var workspaces: [WorkspaceWindowController] { controllers }

    /// Every session of every tab of every workspace.
    var sessions: [PaneContent] {
        controllers.flatMap(\.tabs).flatMap { $0.paneVC.contents }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A workspace's tabs are its own, one for every session; the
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
        // Testing aid: show the nth tab of the first workspace (from 1)
        // after 3 s, as a click on it does, and the last one again after
        // 6 s, to see what a session shows after its tab was out of sight.
        // `--demo-select-tab-stay` leaves it at the first of the two.
        if let index = args.firstIndex(of: "--demo-select-tab"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard controller.tabs.indices.contains(number - 1) else {
                    NSLog("--demo-select-tab: there is no tab \(number)")
                    return
                }
                controller.select(controller.tabs[number - 1])
                NSLog("%@", "select-tab: tab \(number) (\(controller.selectedTab.title)) is showing")
                guard !args.contains("--demo-select-tab-stay") else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    if let last = controller.tabs.last { controller.select(last) }
                }
            }
        }
        // Testing aid: `--demo-next-tab` does Window ▸ Show Next Tab in the
        // first workspace after 3 s, from whatever has the keyboard there,
        // up the responder chain.
        if args.contains("--demo-next-tab") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let before = controller.selectedTab.title
                let taken = controller.window?.firstResponder?
                    .tryToPerform(#selector(WorkspaceWindowController.showNextTab(_:)), with: nil)
                NSLog("%@", "next-tab: \(taken == true ? "taken" : "nobody took it"): \(before) -> \(controller.selectedTab.title)")
            }
        }
        // Testing aid: `--demo-control-tab` presses ⌃Tab after 9 s and
        // again after 10.5 s, then ⌃⇧Tab after 12 s, with the keyboard
        // wherever it is (after `--demo-select-tab`: in a session), and
        // logs which tab each left showing. Only an app in front has a key
        // window to press them in.
        if args.contains("--demo-control-tab") {
            for (delay, back) in [(9.0, false), (10.5, false), (12.0, true)] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    let before = controller.selectedTab.title
                    let holder = controller.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing"
                    let pressed = ShortcutPress.controlTab(back: back)
                    NSLog("%@", "control-tab: \(back ? "⌃⇧Tab" : "⌃Tab") with the keyboard in \(holder): "
                        + (pressed ? "\(before) -> \(controller.selectedTab.title)" : "not in front, nothing pressed"))
                }
            }
        }
        // Testing aid: `--demo-close-tab <n>` closes the nth tab of the
        // first workspace after 3 s, as its × does, without the question.
        if let index = args.firstIndex(of: "--demo-close-tab"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard controller.tabs.indices.contains(number - 1) else {
                    NSLog("--demo-close-tab: there is no tab \(number)")
                    return
                }
                let tab = controller.tabs[number - 1]
                NSLog("%@", "close-tab: tab \(number) (\(tab.title))")
                controller.close(tab, asking: false)
            }
        }
        // Testing aids: `--demo-new-workspace` opens a second workspace
        // after 2 s, as File ▸ New Workspace does, and `--demo-move-tab <n>`
        // moves the nth tab of the first workspace into the newest one
        // after 4 s, as dropping it on that window does.
        if args.contains("--demo-new-workspace") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.newWorkspace(nil)
                NSLog("new-workspace: \(self.controllers.count) workspaces")
            }
        }
        if let index = args.firstIndex(of: "--demo-move-tab"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                guard controller.tabs.indices.contains(number - 1), let target = self.controllers.last, target !== controller else {
                    NSLog("--demo-move-tab: there is no tab \(number), or no other workspace")
                    return
                }
                let tab = controller.tabs[number - 1]
                NSLog("%@", "move-tab: tab \(number) (\(tab.title)) to workspace \(self.controllers.count)")
                controller.move(tab, to: target)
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
        // Testing aid: bring every other tab's sessions into the first
        // tab, the way Move Pane to Tab does, after 3 s.
        if args.contains("--demo-merge") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let first = controller.tabs.first else { return }
                for other in self.controllers.flatMap(\.tabs) where other !== first {
                    while let pane = other.paneVC.panesInOrder.first(where: { $0.content != nil }) {
                        controller.movePane(pane, to: first)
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
        // Testing aid: split the focused pane shortly after launch, which
        // resizes what is in it.
        if args.contains("--demo-split") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                controller.splitRight(nil)
            }
        }
        // Testing aid: `--demo-detach-tab <n>` takes the nth tab of the
        // first workspace (from 1) out of its strip after 3 s, as Window ▸
        // Move Tab to New Window does and as dragging it out does. The
        // window it becomes is the newest workspace: the second, when
        // there was one.
        if let index = args.firstIndex(of: "--demo-detach-tab"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard controller.tabs.indices.contains(number - 1) else {
                    NSLog("--demo-detach-tab: there is no tab \(number)")
                    return
                }
                let tab = controller.tabs[number - 1]
                let made = controller.detach(tab) != nil
                NSLog("%@", "detach-tab: tab \(number) (\(tab.title)) \(made ? "is a window of its own" : "was left where it is")")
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
        // Testing aid: move the focused pane into a fresh tab after 5 s,
        // as Pane ▸ Move Pane to New Tab does. That is for a pane of a tab
        // with more than one, which `--demo-merge` makes two seconds
        // earlier.
        if args.contains("--demo-move") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                let pane = controller.paneVC.focusedPane.content?.tabTitle ?? "an empty pane"
                let before = controller.tabs.count
                controller.movePaneToNewTab(nil)
                NSLog("%@", "move: \(pane): tabs \(before) -> \(controller.tabs.count), showing \(controller.selectedTab.title)")
            }
        }
        // Testing aid: close the focused pane shortly after launch, the way
        // its × button would.
        if args.contains("--demo-close") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                controller.paneVC.closePane(controller.paneVC.focusedPane.id)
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

    /// File ▸ New Tab and File ▸ New Local Terminal end up here when no
    /// workspace window is open to take them.
    @objc func newTab(_ sender: Any?) {
        newWorkspaceWindow()
    }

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

    /// The tab with that id and the workspace it is in.
    func tab(_ id: UUID) -> (WorkspaceWindowController, SessionTab)? {
        for workspace in controllers {
            if let tab = workspace.tabs.first(where: { $0.id == id }) { return (workspace, tab) }
        }
        return nil
    }

    func workspace(holding tab: SessionTab) -> WorkspaceWindowController? {
        controllers.first { $0.tabs.contains { $0 === tab } }
    }

    /// A new workspace window: with a blank tab, or made of a tab that was
    /// taken out of another workspace (`standsAlone`: showing that tab's
    /// sessions only, in a window of the size and at the place given).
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

    /// Fills the "Move Pane to Tab" submenu with the other tabs.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = (NSApp.keyWindow?.windowController as? WorkspaceWindowController)
            ?? (NSApp.mainWindow?.windowController as? WorkspaceWindowController)
        for tab in controllers.flatMap(\.tabs) where tab !== current?.selectedTab {
            let item = NSMenuItem(title: tab.title,
                                  action: #selector(WorkspaceWindowController.movePaneToTab(_:)),
                                  keyEquivalent: "")
            item.representedObject = tab
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            let none = NSMenuItem(title: "No Other Tabs", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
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
