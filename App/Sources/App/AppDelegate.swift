import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private var controllers: [WorkspaceWindowController] = []
    private var tabClickMonitor: Any?

    var workspaces: [WorkspaceWindowController] { controllers }

    func applicationDidFinishLaunching(_ notification: Notification) {
        RdpPreferences.registerDefaults()
        MainMenu.install()
        _ = AppModel.shared
        Updates.shared.start()
        // Double-clicking a workspace tab renames it. The first click of the
        // pair has already selected the tab, so the key window is the one.
        tabClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard event.clickCount == 2, Self.isOnWorkspaceTab(event) else { return event }
            DispatchQueue.main.async {
                (NSApp.keyWindow?.windowController as? WorkspaceWindowController)?.renameWorkspace(nil)
            }
            return nil
        }
        let controller = newWorkspaceWindow(asTab: false)
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            // Providers with auto-refresh run at launch, then on their timers.
            await ProviderSync.shared.syncAll(automatic: true)
            ProviderSync.shared.scheduleAutoRefresh()
            self.openConnectionFromArguments(in: controller)
        }
    }

    /// Whether a click landed on the window's tab bar. The bar is private
    /// AppKit (NSTabBar draws the tabs itself; the "+" is an
    /// NSTabBarNewTabButton inside it), so this goes by class name.
    private static func isOnWorkspaceTab(_ event: NSEvent) -> Bool {
        guard let window = event.window, window.windowController is WorkspaceWindowController,
              let frameView = window.contentView?.superview else { return false }
        var view = frameView.hitTest(event.locationInWindow)
        var onTabBar = false
        while let current = view {
            let name = String(describing: type(of: current))
            if name.contains("NewTab") { return false }
            if name.contains("TabBar") { onTabBar = true }
            view = current.superview
        }
        return onTabBar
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
                let terminals = self.controllers.flatMap { $0.paneVC.contents }.compactMap { $0 as? LocalTerminalView }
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
        // Testing aid: show the nth workspace tab (from 1) after 3 s and
        // the last one again after 6 s, to see what a session shows after
        // its tab was out of sight.
        if let index = args.firstIndex(of: "--demo-select-tab"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard self.controllers.indices.contains(number - 1) else {
                    NSLog("--demo-select-tab: there is no tab \(number)")
                    return
                }
                let away = self.controllers[number - 1].window, back = self.controllers.last?.window
                away?.tabGroup?.selectedWindow = away
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    back?.tabGroup?.selectedWindow = back
                }
            }
        }
        // Testing aid: bring every other workspace's sessions into the
        // first one, the way Move Pane to Workspace does, after 3 s.
        if args.contains("--demo-merge") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                for other in self.controllers where other !== controller {
                    while other.paneVC.focusedPane.content != nil {
                        other.movePane(other.paneVC.focusedPane, to: controller)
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
        // Testing aids: `--demo-detach-tab <n>` takes the nth workspace tab
        // (from 1) out of the tab bar after 3 s, as Window ▸ Move Tab to New
        // Window does and as dragging it out does; `--demo-merge-windows`
        // puts every workspace back into one window after 6 s (Window ▸
        // Merge All Windows). Each is followed by what the event loop does
        // after an event, which is when a workspace looks at its tab group.
        if let index = args.firstIndex(of: "--demo-detach-tab"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard self.controllers.indices.contains(number - 1), let window = self.controllers[number - 1].window else {
                    NSLog("--demo-detach-tab: there is no tab \(number)")
                    return
                }
                window.moveTabToNewWindow(nil)
                NSApp.updateWindows()
                NSLog("%@", "detach-tab: tab \(number) (\(window.title)) is a window of its own")
            }
        }
        // Testing aid: `--demo-terminal-from <n>` opens a local terminal
        // after 5 s the way File ▸ New Local Terminal does with the nth
        // workspace's window in front: to see where a session goes that is
        // opened from a window of its sessions only.
        if let index = args.firstIndex(of: "--demo-terminal-from"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                guard self.controllers.indices.contains(number - 1) else {
                    NSLog("--demo-terminal-from: there is no tab \(number)")
                    return
                }
                self.controllers[number - 1].newLocalTerminal(nil)
                NSApp.updateWindows()
            }
        }
        // Testing aid: `--demo-toggle-sidebar <n>` asks for the sidebar of
        // the nth workspace after 5 s, as View ▸ Toggle Sidebar does: from
        // whatever has the keyboard in that window, up the responder chain.
        if let index = args.firstIndex(of: "--demo-toggle-sidebar"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                guard self.controllers.indices.contains(number - 1), let window = self.controllers[number - 1].window else {
                    NSLog("--demo-toggle-sidebar: there is no tab \(number)")
                    return
                }
                let taken = window.firstResponder?.tryToPerform(#selector(NSSplitViewController.toggleSidebar(_:)), with: nil)
                NSLog("%@", "toggle-sidebar: tab \(number): \(taken == true ? "taken" : "nobody took it")")
            }
        }
        if args.contains("--demo-merge-windows") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                self.controllers.first?.window?.mergeAllWindows(nil)
                NSApp.updateWindows()
                NSLog("merge-windows: every workspace is a tab of one window")
            }
        }
        // Testing aid: `--demo-rejoin-tabs <n>` sends the nth workspace back
        // to the tab bar after 6 s, as Move Window Back to Tabs does.
        if let index = args.firstIndex(of: "--demo-rejoin-tabs"), index + 1 < args.count, let number = Int(args[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                guard self.controllers.indices.contains(number - 1) else {
                    NSLog("--demo-rejoin-tabs: there is no tab \(number)")
                    return
                }
                self.controllers[number - 1].rejoinTabs(nil)
                NSApp.updateWindows()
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
                let browsers = self.controllers.flatMap { $0.paneVC.contents }.compactMap { $0 as? SftpPaneView }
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
        // Testing aid: move the focused pane into a fresh workspace tab.
        if args.contains("--demo-move") {
            controller.movePaneToNewWorkspace(nil)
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
            newWorkspaceWindow(asTab: false)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let live = controllers.reduce(0) { $0 + $1.paneVC.sessionsToWarnAbout }
        if live > 0,
           !Prompts.confirm(title: "Quit Toolbox?",
                            message: "\(live) active session\(live == 1 ? "" : "s") will be disconnected.",
                            ok: "Quit") {
            return .terminateCancel
        }
        controllers.forEach { $0.paneVC.terminateAll() }
        return .terminateNow
    }

    // MARK: Workspaces

    @objc func newWorkspace(_ sender: Any?) {
        newWorkspaceWindow(asTab: true)
    }

    /// File ▸ New Local Terminal ends up here when no workspace window is
    /// open to take it.
    @objc func newLocalTerminal(_ sender: Any?) {
        newWorkspaceWindow(asTab: false).openLocalTerminal()
    }

    /// AppKit sends this when the "+" button in the native tab bar is clicked.
    @objc func newWindowForTab(_ sender: Any?) {
        newWorkspaceWindow(asTab: true)
    }

    /// The workspace window in front that is a whole workspace, not one
    /// that shows its sessions only.
    var frontWholeWorkspace: WorkspaceWindowController? {
        let inFront = NSApp.orderedWindows.lazy.compactMap { $0.windowController as? WorkspaceWindowController }
            .first { !$0.standsAlone }
        return inFront ?? controllers.first { !$0.standsAlone }
    }

    /// The window a new tab goes beside. A workspace that is a window of
    /// its sessions only takes no tabs by the app's doing (the user can
    /// still drop one on it): the workspace window in front does, and
    /// without one the new workspace is a window of its own.
    private func tabHost(_ window: NSWindow?) -> NSWindow? {
        guard let workspace = window?.windowController as? WorkspaceWindowController, workspace.standsAlone else {
            return window
        }
        return frontWholeWorkspace?.window
    }

    /// A new workspace. As a tab it goes right after `sibling`'s tab, or
    /// after the key window's when no sibling is named.
    @discardableResult
    func newWorkspaceWindow(asTab: Bool, beside sibling: NSWindow? = nil) -> WorkspaceWindowController {
        WorkspaceWindowController.counter += 1
        let controller = WorkspaceWindowController(name: "Workspace \(WorkspaceWindowController.counter)")
        controllers.append(controller)
        if asTab,
           let key = tabHost(sibling ?? NSApp.keyWindow ?? NSApp.mainWindow),
           let window = controller.window,
           key.tabbingIdentifier == window.tabbingIdentifier {
            key.addTabbedWindow(window, ordered: .above)
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        // Workspaces are tabs; keep the bar visible so the "+" is always there.
        if let window = controller.window, let group = window.tabGroup, !group.isTabBarVisible {
            window.toggleTabBar(nil)
        }
        return controller
    }

    /// Fills the "Move Pane to Workspace" submenu with the other workspaces.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = (NSApp.keyWindow?.windowController as? WorkspaceWindowController)
            ?? (NSApp.mainWindow?.windowController as? WorkspaceWindowController)
        for workspace in controllers where workspace !== current {
            let item = NSMenuItem(title: workspace.window?.title ?? "Workspace",
                                  action: #selector(WorkspaceWindowController.movePaneToWorkspace(_:)),
                                  keyEquivalent: "")
            item.representedObject = workspace
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            let none = NSMenuItem(title: "No Other Workspaces", action: nil, keyEquivalent: "")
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
