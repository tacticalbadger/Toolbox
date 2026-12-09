import AppKit

enum MainMenu {
    static func install() {
        let main = NSMenu()

        // Application
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Toolbox", action: #selector(AppDelegate.showAbout(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "Check for Updates Automatically",
                        action: #selector(AppDelegate.toggleAutomaticUpdateChecks(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Lock Vault", action: #selector(AppDelegate.lockVault(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "Require Touch ID to Unlock Vault",
                        action: #selector(AppDelegate.toggleVaultAuthentication(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Toolbox", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Toolbox", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        main.addItem(appItem)

        // File
        let file = NSMenu(title: "File")
        let newWorkspace = file.addItem(withTitle: "New Workspace", action: #selector(AppDelegate.newWorkspace(_:)), keyEquivalent: "n")
        newWorkspace.keyEquivalentModifierMask = [.command, .option]
        let localTerminal = file.addItem(withTitle: "New Local Terminal",
                                         action: #selector(WorkspaceWindowController.newLocalTerminal(_:)), keyEquivalent: "t")
        localTerminal.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(withTitle: "New Connection…", action: #selector(WorkspaceWindowController.newConnection(_:)), keyEquivalent: "n")
        let newCredential = file.addItem(withTitle: "New Credential…", action: #selector(WorkspaceWindowController.newCredential(_:)), keyEquivalent: "n")
        newCredential.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(withTitle: "New Provider…", action: #selector(WorkspaceWindowController.newProvider(_:)), keyEquivalent: "")
        file.addItem(.separator())
        let browse = file.addItem(withTitle: "Browse Files (SFTP)", action: #selector(WorkspaceWindowController.browseFiles(_:)), keyEquivalent: "f")
        browse.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(.separator())
        file.addItem(withTitle: "Sync Providers", action: #selector(AppDelegate.syncProviders(_:)), keyEquivalent: "r")
        file.addItem(.separator())
        file.addItem(withTitle: "Close Tab", action: #selector(WorkspaceWindowController.closeTab(_:)), keyEquivalent: "w")
        let closePane = file.addItem(withTitle: "Close Pane", action: #selector(WorkspaceWindowController.closePane(_:)), keyEquivalent: "w")
        closePane.keyEquivalentModifierMask = [.command, .option]
        let closeWorkspace = file.addItem(withTitle: "Close Workspace", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        closeWorkspace.keyEquivalentModifierMask = [.command, .shift]
        main.addItem(submenu: file)

        // Edit
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        // Searching a terminal's text and scrollback: SwiftTerm's own find
        // bar, driven by the standard find actions and their tags.
        let find = NSMenu(title: "Find")
        let finds: [(String, String, NSEvent.ModifierFlags, NSFindPanelAction)] = [
            ("Find…", "f", [.command], .showFindPanel),
            ("Find Next", "g", [.command], .next),
            ("Find Previous", "g", [.command, .shift], .previous),
            ("Use Selection for Find", "e", [.command], .setFindString),
        ]
        for (title, key, modifiers, action) in finds {
            let item = find.addItem(withTitle: title, action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.tag = Int(action.rawValue)
        }
        edit.addItem(submenu: find)
        main.addItem(submenu: edit)

        // View
        let view = NSMenu(title: "View")
        let toggleSidebar = view.addItem(withTitle: "Toggle Sidebar", action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "s")
        toggleSidebar.keyEquivalentModifierMask = [.command, .control]
        // The keyboard into the toolbar's search field, which filters the
        // sidebar: ⌥⌘F, as in the Finder.
        let search = view.addItem(withTitle: "Search Connections", action: #selector(WorkspaceWindowController.searchConnections(_:)), keyEquivalent: "f")
        search.keyEquivalentModifierMask = [.command, .option]
        let themeItem = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        themeItem.submenu = themeMenu()
        view.addItem(themeItem)
        let remoteItem = NSMenuItem(title: "Remote Desktop", action: nil, keyEquivalent: "")
        remoteItem.submenu = remoteDesktopMenu()
        view.addItem(remoteItem)
        view.addItem(.separator())
        view.addItem(withTitle: "Make Text Bigger", action: #selector(AppDelegate.increaseFontSize(_:)), keyEquivalent: "+")
        view.addItem(withTitle: "Make Text Smaller", action: #selector(AppDelegate.decreaseFontSize(_:)), keyEquivalent: "-")
        view.addItem(withTitle: "Reset Text Size", action: #selector(AppDelegate.resetFontSize(_:)), keyEquivalent: "0")
        main.addItem(submenu: view)

        // Pane
        let pane = NSMenu(title: "Pane")
        pane.addItem(withTitle: "Split Right", action: #selector(WorkspaceWindowController.splitRight(_:)), keyEquivalent: "d")
        let splitDown = pane.addItem(withTitle: "Split Down", action: #selector(WorkspaceWindowController.splitDown(_:)), keyEquivalent: "d")
        splitDown.keyEquivalentModifierMask = [.command, .shift]
        pane.addItem(.separator())
        // What dragging the tab onto that edge of its pane does: the tab
        // that is showing gets a pane of its own there.
        let moveRight = pane.addItem(withTitle: "Move Tab to New Pane on the Right", action: #selector(WorkspaceWindowController.moveTabToNewPane(_:)), keyEquivalent: "m")
        moveRight.keyEquivalentModifierMask = [.command, .shift]
        moveRight.tag = 0
        let moveDown = pane.addItem(withTitle: "Move Tab to New Pane Below", action: #selector(WorkspaceWindowController.moveTabToNewPane(_:)), keyEquivalent: "")
        moveDown.tag = 1
        pane.addItem(.separator())
        pane.addItem(withTitle: "Focus Next Pane", action: #selector(WorkspaceWindowController.focusNextPane(_:)), keyEquivalent: "]")
        pane.addItem(withTitle: "Focus Previous Pane", action: #selector(WorkspaceWindowController.focusPreviousPane(_:)), keyEquivalent: "[")
        pane.addItem(.separator())
        let reconnect = pane.addItem(withTitle: "Reconnect", action: #selector(WorkspaceWindowController.reconnectTab(_:)), keyEquivalent: "r")
        reconnect.keyEquivalentModifierMask = [.command, .control]
        main.addItem(submenu: pane)

        // Window. The tabs are the panes' own (the system's window tabs
        // are not used), so the items for them are too, with the shortcuts
        // the system's have. They act on the pane that has the focus.
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        // ⇧ with the tab key is a character of its own (a back tab). An
        // item that names the tab character and ⇧ is found for a plain
        // ⌃Tab too, which then went backwards.
        let previousTab = window.addItem(withTitle: "Show Previous Tab", action: #selector(WorkspaceWindowController.showPreviousTab(_:)), keyEquivalent: "\u{19}")
        previousTab.keyEquivalentModifierMask = [.control, .shift]
        let nextTab = window.addItem(withTitle: "Show Next Tab", action: #selector(WorkspaceWindowController.showNextTab(_:)), keyEquivalent: "\t")
        nextTab.keyEquivalentModifierMask = [.control]
        let rename = window.addItem(withTitle: "Rename Tab…", action: #selector(WorkspaceWindowController.renameTab(_:)), keyEquivalent: "r")
        rename.keyEquivalentModifierMask = [.command, .shift]
        window.addItem(withTitle: "Move Tab to New Window", action: #selector(WorkspaceWindowController.detachTab(_:)), keyEquivalent: "")
        // For a tab that was taken out: its window has no strip to drag it
        // back by.
        window.addItem(withTitle: "Move Window Back to Tabs", action: #selector(WorkspaceWindowController.rejoinTabs(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        main.addItem(submenu: window)
        NSApp.windowsMenu = window

        let help = NSMenu(title: "Help")
        main.addItem(submenu: help)
        NSApp.helpMenu = help

        NSApp.mainMenu = main
    }

    /// Switches for every RDP connection. Resolution and the shortcuts
    /// apply at once; fast graphics and the clipboard when a session
    /// connects.
    private static func remoteDesktopMenu() -> NSMenu {
        let menu = NSMenu(title: "Remote Desktop")
        let items: [(String, String, String)] = [
            ("Retina Resolution", RdpPreferences.retinaKey,
             "Off asks for a desktop with a quarter of the pixels, scaled up: faster, less sharp."),
            ("Fast Graphics", RdpPreferences.fastGraphicsKey,
             "H.264 and RemoteFX when the host offers them. Switch off for a host that misbehaves; applies when connecting."),
            ("Share Clipboard", RdpPreferences.clipboardKey,
             "Copy and paste text, and paste files from this Mac, in remote desktops. Applies when connecting."),
            ("⌘C, ⌘X, ⌘V, ⌘A, ⌘Z as Control Shortcuts", RdpPreferences.macShortcutsKey,
             "Copy, cut, paste, select all and undo with ⌘ reach the remote desktop as Ctrl+C, X, V, A and Z. "
                + "Off sends them with the Windows key, like every other ⌘ shortcut."),
        ]
        for (title, key, help) in items {
            let item = menu.addItem(withTitle: title, action: #selector(AppDelegate.toggleRemoteDesktopPreference(_:)),
                                    keyEquivalent: "")
            item.representedObject = key
            item.toolTip = help
        }
        menu.addItem(.separator())
        let log = menu.addItem(withTitle: "Show Clipboard Log", action: #selector(AppDelegate.showClipboardLog(_:)),
                               keyEquivalent: "")
        log.toolTip = "What was announced, asked for and handed over between this Mac's clipboard and remote desktops, "
            + "with times. Never what was copied."
        return menu
    }

    private static func themeMenu() -> NSMenu {
        let menu = NSMenu(title: "Theme")
        for theme in TerminalTheme.all {
            let item = menu.addItem(withTitle: theme.name, action: #selector(AppDelegate.selectTheme(_:)), keyEquivalent: "")
            item.representedObject = theme.id
        }
        return menu
    }
}

private extension NSMenu {
    @discardableResult
    func addItem(submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
        return item
    }
}
