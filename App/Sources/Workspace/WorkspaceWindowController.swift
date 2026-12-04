import AppKit
import SwiftUI

/// The workspace's split into sidebar and panes.
private final class WorkspaceSplitViewController: NSSplitViewController {
    /// Asked first when the sidebar is to be shown or hidden; `true` means
    /// the workspace has dealt with it.
    var sidebarToggled: (() -> Bool)?

    override func toggleSidebar(_ sender: Any?) {
        if sidebarToggled?() == true { return }
        super.toggleSidebar(sender)
    }
}

/// One workspace: a window (shown as a native tab) holding the connection
/// sidebar and a pane layout.
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
    NSMenuItemValidation, NSToolbarItemValidation {
    static var counter = 0
    static let tabbingIdentifier = NSWindow.TabbingIdentifier("com.dobbs.Toolbox.workspace")

    let paneVC = PaneContainerViewController()
    private let splitVC = WorkspaceSplitViewController()
    private(set) var sidebar: SidebarOutlineController!
    private var editorSheet: NSWindow?
    /// What the workspace is called while nothing is in it ("Workspace 3").
    private let placeholderName: String
    /// The name the user gave the workspace. Without one its tab is named
    /// after the sessions in it.
    private var customName: String?

    /// Whether this workspace was taken out of a tab bar to be a window of
    /// its own (its tab dragged out, or Window ▸ Move Tab to New Window).
    /// Such a window is its sessions under a plain title bar: no sidebar,
    /// no toolbar, no tab bar. It is a whole workspace again once it shares
    /// a window with other tabs, once its sessions are gone, and when the
    /// sidebar is asked for (View ▸ Toggle Sidebar).
    private(set) var standsAlone = false {
        didSet {
            if standsAlone != oldValue { applyChrome() }
        }
    }
    /// The tab group this window was last seen in, and the tabs it had.
    private var groupSeen: (group: NSWindowTabGroup, tabs: Int)?
    /// How the sidebar was when the workspace became a window of its own.
    private var sidebarWasCollapsed = false
    /// The window's toolbar, kept while the window goes without one.
    private var toolbar: NSToolbar?

    init(name: String) {
        placeholderName = name
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = name
        window.tabbingMode = .preferred
        window.tabbingIdentifier = Self.tabbingIdentifier
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 720, height: 420)
        window.center()
        super.init(window: window)
        window.delegate = self

        let sidebar = SidebarOutlineController(
            model: AppModel.shared,
            actions: SidebarActions(
                openConnection: { [weak self] in self?.open($0) },
                browseFiles: { [weak self] in self?.openFiles($0) },
                editConnection: { [weak self] in self?.edit($0, inFolder: $1) },
                deleteConnection: { [weak self] in self?.delete($0) },
                editCredential: { [weak self] in self?.editCredential($0, inFolder: $1) },
                deleteCredential: { [weak self] in self?.deleteCredential($0) },
                editProvider: { [weak self] in self?.editProvider($0, inFolder: $1) },
                deleteProvider: { [weak self] in self?.deleteProvider($0) },
                syncProvider: { [weak self] in self?.syncProvider($0) },
                newFolder: { [weak self] in self?.newFolder(in: $0) },
                renameFolder: { [weak self] in self?.renameFolder($0) },
                deleteFolder: { [weak self] in self?.deleteFolder($0) },
                setFolderCredential: { [weak self] in self?.setFolderCredential($0) }
            )
        )
        sidebar.expandAllOnLoad = CommandLine.arguments.contains("--expand-all")
        self.sidebar = sidebar
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 520
        sidebarItem.preferredThicknessFraction = 0.25
        sidebarItem.canCollapse = true
        let content = NSSplitViewItem(viewController: paneVC)
        content.minimumThickness = 420
        splitVC.addSplitViewItem(sidebarItem)
        splitVC.addSplitViewItem(content)
        window.contentViewController = splitVC
        // Assigning a content view controller shrinks the window to its fitting
        // size; restore the intended size afterwards.
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.center()

        let toolbar = NSToolbar(identifier: "workspace")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        self.toolbar = toolbar

        paneVC.onLayoutChange = { [weak self] in
            self?.window?.toolbar?.validateVisibleItems()
            self?.refreshTitle()
        }
        paneVC.onContentChange = { [weak self] in self?.refreshTitle() }
        paneVC.onEmptied = { [weak self] in self?.workspaceEmptied() }
        paneVC.onOpenConnection = { [weak self] connection, pane in self?.open(connection, in: pane) }
        paneVC.contextMenuProvider = { [weak self] pane in self?.paneMenu(for: pane) }
        splitVC.sidebarToggled = { [weak self] in
            // A window of its sessions only has no sidebar to show by
            // itself: the whole workspace comes back, sidebar open.
            guard let self, self.standsAlone else { return false }
            self.sidebarWasCollapsed = false
            self.standsAlone = false
            return true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Where sessions go

    /// Where a new session goes when nobody chose a pane for it: an empty
    /// pane of this workspace, otherwise a workspace tab of its own.
    /// Putting sessions side by side is left to the user: Split Right or
    /// Down and open into the empty pane, drop a connection on a pane's
    /// edge, or move a pane to another workspace.
    private func placeForNewSession() -> (workspace: WorkspaceWindowController, pane: PaneView) {
        if let pane = paneVC.emptyPane { return (self, pane) }
        guard let delegate = NSApp.delegate as? AppDelegate else {
            return (self, paneVC.paneForAdoptedSession())
        }
        // A window of its sessions only is not where sessions collect. The
        // next one goes where it would from the workspace window in front,
        // or into a workspace window of its own when there is none.
        if standsAlone {
            if let home = delegate.frontWholeWorkspace { return home.placeForNewSession() }
            let workspace = delegate.newWorkspaceWindow(asTab: false)
            return (workspace, workspace.paneVC.focusedPane)
        }
        // At the end of the tab bar, so tabs stay in the order the sessions
        // were opened in whichever tab they were opened from.
        let workspace = delegate.newWorkspaceWindow(asTab: true, beside: window?.tabGroup?.windows.last ?? window)
        // The sidebar the session was picked in carries on in the new tab:
        // same width, same filter, same folders open, same place in the list.
        workspace.matchSidebar(of: self)
        return (workspace, workspace.paneVC.focusedPane)
    }

    private func matchSidebar(of other: WorkspaceWindowController) {
        guard let mine = splitVC.splitViewItems.first, let theirs = other.splitVC.splitViewItems.first else { return }
        window?.layoutIfNeeded()
        mine.isCollapsed = theirs.isCollapsed
        if !theirs.isCollapsed {
            splitVC.splitView.setPosition(theirs.viewController.view.frame.width, ofDividerAt: 0)
        }
        sidebar.adopt(other.sidebar.viewState)
    }

    /// The tab's name: the user's, else the sessions in it, else the
    /// placeholder.
    private func refreshTitle() {
        guard let window else { return }
        let title = customName ?? Self.title(for: paneVC.contents.map(\.tabTitle)) ?? placeholderName
        if window.title != title { window.title = title }
    }

    /// "web01", "web01, db02", "web01, db02 + 3".
    static func title(for sessions: [String]) -> String? {
        guard !sessions.isEmpty else { return nil }
        let shown = sessions.prefix(2).joined(separator: ", ")
        return sessions.count > 2 ? "\(shown) + \(sessions.count - 2)" : shown
    }

    /// The last pane was closed or moved away. A tab with nothing in it has
    /// no reason to stay next to others, nor has a window that was only its
    /// sessions; the only tab of a window does, as the place the next
    /// session goes.
    private func workspaceEmptied() {
        // Not from inside the click or the move that emptied it, and only if
        // it is still empty by then.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window,
                  self.paneVC.contents.isEmpty, self.paneVC.paneCount == 1,
                  self.editorSheet == nil else { return }
            if (window.tabbedWindows?.count ?? 1) > 1 || (self.standsAlone && !self.otherWorkspaces.isEmpty) {
                window.close()
            } else {
                // The last workspace window there is: with its sidebar, to
                // open the next session from.
                self.standsAlone = false
            }
        }
    }

    // MARK: A window of its own

    /// Looks at the tab group the window is in. AppKit changes that without
    /// a word to the window's delegate: a tab dragged out of the bar is the
    /// same window in a new group of its own, while the group it was in
    /// lives on with the tabs left behind. That, and not being alone for
    /// any other reason (the first window, the tab that is left when the
    /// others close), is what makes a workspace a window of its sessions
    /// only.
    func noteTabGroup(tellingOthers: Bool = true) {
        guard let window, let group = window.tabGroup else { return }
        let tabs = group.windows.count
        let before = groupSeen
        if before?.group !== group || before?.tabs != tabs {
            groupSeen = (group, tabs)
            if tabs > 1 {
                standsAlone = false
            } else if let before, before.tabs > 1, before.group !== group,
                      before.group.windows.contains(where: { $0 !== window }),
                      !paneVC.contents.isEmpty {
                standsAlone = true
            }
            // A tab that is not showing is not told of anything: it hears
            // of a change to its group from the one that is.
            if tellingOthers {
                for other in otherWorkspaces { other.noteTabGroup(tellingOthers: false) }
            }
        }
        showOrHideTabBar()
    }

    /// Whether there is a tab bar to go back to: this is a window of its
    /// sessions only, and a whole workspace window is open.
    private var canRejoinTabs: Bool {
        standsAlone && (NSApp.delegate as? AppDelegate)?.frontWholeWorkspace != nil
    }

    /// The way back for a window that has no tab left to drag: it becomes
    /// the last tab of the workspace window in front.
    @objc func rejoinTabs(_ sender: Any?) {
        guard standsAlone, let window,
              let group = (NSApp.delegate as? AppDelegate)?.frontWholeWorkspace?.window?.tabGroup else { return }
        group.addWindow(window)
        group.selectedWindow = window
        window.makeKeyAndOrderFront(nil)
        noteTabGroup()
    }

    private func applyChrome() {
        guard let window, let sidebarItem = splitVC.splitViewItems.first else { return }
        if standsAlone {
            sidebarWasCollapsed = sidebarItem.isCollapsed
            sidebarItem.isCollapsed = true
            // Taken off, not hidden: toolbars of one kind share whether
            // they are shown, and hiding this one hid the toolbar of every
            // workspace opened afterwards.
            window.toolbar = nil
            // The keyboard does not stay behind in a sidebar that is gone.
            paneVC.focusedPane.focus()
        } else {
            window.toolbar = toolbar
            sidebarItem.isCollapsed = sidebarWasCollapsed
        }
        showOrHideTabBar()
    }

    /// A whole workspace shows the tab bar even with one tab, for the "+";
    /// a window of its sessions only shows none. AppKit keeps one answer to
    /// "the bar of a single tab" for all windows of a kind, the last one
    /// given, and goes by it when a group changes (three tabs, one dragged
    /// out, one closed: the last had no bar). So every workspace puts its
    /// own bar right each time it looks.
    private func showOrHideTabBar() {
        guard let window, let group = window.tabGroup else { return }
        let wanted = !standsAlone || group.windows.count > 1
        if group.isTabBarVisible != wanted { window.toggleTabBar(nil) }
    }

    /// What the window shows around its sessions, for `--snapshot`.
    var chromeDescription: String {
        let sidebarShown = splitVC.splitViewItems.first?.isCollapsed == false
        return "window=\(standsAlone ? "sessions only" : "whole") toolbar=\(window?.toolbar?.isVisible == true) "
            + "sidebar=\(sidebarShown) tabBar=\(window?.tabGroup?.isTabBarVisible == true)"
    }

    // MARK: Connections

    /// Opens a connection in `target`, or where new sessions go.
    func open(_ connection: Connection, in target: PaneView? = nil) {
        if connection.kind.isFileTransfer {
            openFiles(connection, in: target)
            return
        }
        guard let pane = target else {
            let place = placeForNewSession()
            place.workspace.open(connection, in: place.pane)
            return
        }
        switch connection.kind {
        case .sftp, .ftp, .ftps:
            return
        case .ssh:
            let session = TerminalSessionView(connection: connection)
            pane.setContent(session)
            paneVC.setFocus(pane.id, makeFirstResponder: true)
            connect(session)
        case .rdp:
            let session = RdpSessionView(connection: connection)
            pane.setContent(session)
            paneVC.setFocus(pane.id, makeFirstResponder: true)
            connect(session)
        case .vnc:
            let session = VncSessionView(connection: connection)
            pane.setContent(session)
            paneVC.setFocus(pane.id, makeFirstResponder: true)
            connect(session)
        }
    }

    // Finding a session's credentials and starting it: when it is opened,
    // and each time it is reconnected.

    private func connect(_ session: TerminalSessionView) {
        let connection = session.connection
        Task { @MainActor in
            do {
                guard let resolved = try await CredentialResolver.sshAuth(for: connection) else {
                    session.cancelled()
                    return
                }
                session.start(username: resolved.username, auth: resolved.auth)
            } catch {
                session.failed(describe(error))
            }
        }
    }

    private func connect(_ session: RdpSessionView) {
        let connection = session.connection
        Task { @MainActor in
            do {
                guard let resolved = try await CredentialResolver.passwordAuth(for: connection) else {
                    session.cancelled()
                    return
                }
                session.start(username: resolved.username, password: resolved.password, domain: resolved.domain)
            } catch {
                session.failed(describe(error))
            }
        }
    }

    private func connect(_ session: VncSessionView) {
        let connection = session.connection
        Task { @MainActor in
            do {
                guard let resolved = try await CredentialResolver.passwordAuth(for: connection) else {
                    session.cancelled()
                    return
                }
                session.start(username: resolved.username, password: resolved.password)
            } catch {
                session.failed(describe(error))
            }
        }
    }

    private func connect(_ files: SftpPaneView) {
        let connection = files.connection
        Task { @MainActor in
            do {
                if connection.kind.usesSsh {
                    guard let resolved = try await CredentialResolver.sshAuth(for: connection) else {
                        files.cancelled()
                        return
                    }
                    files.start(username: resolved.username, auth: resolved.auth)
                } else {
                    guard let resolved = try await CredentialResolver.ftpAuth(for: connection) else {
                        files.cancelled()
                        return
                    }
                    files.startFtp(username: resolved.username, password: resolved.password,
                                   secure: connection.kind == .ftps)
                }
            } catch {
                files.failed(describe(error))
            }
        }
    }

    // MARK: Reconnecting

    /// Connects a pane's session again where it is: a session that is over
    /// (cut off, ended by the host, failed) and one that is running (a host
    /// that has locked takes a new connection straight to the desktop). The
    /// connection is taken as it is saved now, and its credentials are
    /// found again as when it was opened: a pane whose session is over
    /// keeps none.
    func reconnect(_ pane: PaneView, asking: Bool = true) {
        guard let content = pane.content, content.canReconnect else { return }
        if asking, let warning = content.reconnectWarning,
           !Prompts.confirm(title: "Reconnect “\(content.tabTitle)”?", message: warning, ok: "Reconnect") {
            return
        }
        paneVC.setFocus(pane.id, makeFirstResponder: true)
        switch content {
        case let session as TerminalSessionView:
            session.prepareToReconnect(as: Self.saved(session.connection))
            connect(session)
        case let session as RdpSessionView:
            session.prepareToReconnect(as: Self.saved(session.connection))
            connect(session)
        case let session as VncSessionView:
            session.prepareToReconnect(as: Self.saved(session.connection))
            connect(session)
        case let files as SftpPaneView:
            files.prepareToReconnect(as: Self.saved(files.connection))
            connect(files)
        default:
            break
        }
    }

    /// The connection as it is saved now: edited since the session was
    /// opened, the reconnect goes by the edit (a corrected port, another
    /// credential). Deleted, or made a different kind of connection, the
    /// session keeps to what it was opened with.
    private static func saved(_ connection: Connection) -> Connection {
        AppModel.shared.connections.first { $0.id == connection.id && $0.kind == connection.kind } ?? connection
    }

    @objc func reconnectPane(_ sender: Any?) { reconnect(paneVC.focusedPane) }

    /// Opens a file browser: SFTP for SSH and SFTP connections, FTP or FTPS
    /// for those kinds.
    func openFiles(_ connection: Connection, in target: PaneView? = nil) {
        guard connection.kind.usesSsh || connection.kind.isFileTransfer else {
            Prompts.info(title: "File browsing needs SSH or FTP",
                         message: "This connection is \(connection.kind.label). Create a File Transfer connection for the host instead.")
            return
        }
        guard let pane = target else {
            let place = placeForNewSession()
            place.workspace.openFiles(connection, in: place.pane)
            return
        }
        let files = SftpPaneView(connection: connection)
        pane.setContent(files)
        paneVC.setFocus(pane.id, makeFirstResponder: true)
        connect(files)
    }

    /// Opens a terminal running the user's shell on this Mac.
    func openLocalTerminal(in target: PaneView? = nil) {
        guard let pane = target else {
            let place = placeForNewSession()
            place.workspace.openLocalTerminal(in: place.pane)
            return
        }
        let terminal = LocalTerminalView()
        pane.setContent(terminal)
        paneVC.setFocus(pane.id, makeFirstResponder: true)
    }

    @objc func newLocalTerminal(_ sender: Any?) { openLocalTerminal() }

    /// The connection behind a session, if it has one (a terminal on this
    /// Mac does not).
    private static func connection(of content: PaneContent?) -> Connection? {
        switch content {
        case let terminal as TerminalSessionView: return terminal.connection
        case let files as SftpPaneView: return files.connection
        case let rdp as RdpSessionView: return rdp.connection
        case let vnc as VncSessionView: return vnc.connection
        default: return nil
        }
    }

    /// The connection behind the focused pane, if any.
    private var focusedConnection: Connection? {
        Self.connection(of: paneVC.focusedPane.content)
    }

    @objc func browseFiles(_ sender: Any?) {
        guard let connection = focusedConnection else { return }
        openFiles(connection)
    }

    private func presentSheet<Content: View>(_ content: Content) {
        guard editorSheet == nil else { return }
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: content))
        sheet.styleMask = [.titled]
        editorSheet = sheet
        window?.beginSheet(sheet)
    }

    func edit(_ connection: Connection?, inFolder folder: String? = nil) {
        guard editorSheet == nil else { return }
        var draft = connection.map(ConnectionDraft.init) ?? ConnectionDraft()
        if connection == nil, let folder {
            draft.folder = folder
            // A folder that hands down a credential is the natural default.
            if AppModel.shared.inheritedCredential(forFolder: folder) != nil { draft.authMethod = .folder }
        }
        let editor = ConnectionEditorView(
            model: AppModel.shared,
            draft: draft,
            onSave: { [weak self] result, password in
                guard let self else { return }
                Task { @MainActor in
                    do {
                        try await AppModel.shared.save(result, storedPassword: password)
                        self.endEditor()
                    } catch {
                        Prompts.error(title: "Couldn't save the connection", message: describe(error))
                    }
                }
            },
            onCancel: { [weak self] in self?.endEditor() }
        )
        presentSheet(editor)
    }

    // MARK: Credentials

    func editCredential(_ credential: Credential?, inFolder folder: String? = nil) {
        var draft = credential.map(CredentialDraft.init) ?? CredentialDraft()
        if credential == nil, let folder { draft.folder = folder }
        let editor = CredentialEditorView(
            draft: draft,
            onSave: { [weak self] record, secret in
                guard let self else { return }
                Task { @MainActor in
                    do {
                        try await AppModel.shared.saveCredential(record, secret: secret)
                        self.endEditor()
                    } catch {
                        Prompts.error(title: "Couldn't save the credential", message: describe(error))
                    }
                }
            },
            onCancel: { [weak self] in self?.endEditor() }
        )
        presentSheet(editor)
    }

    func deleteCredential(_ credential: Credential) {
        let users = AppModel.shared.store.connectionsUsingCredential(id: credential.id)
        let folders = AppModel.shared.store.foldersUsingCredential(id: credential.id)
        var message = "The credential is removed from Toolbox."
        if case .vault = credential.kind { message = "The stored secret is deleted from the vault." }
        if !users.isEmpty {
            message += " \(users.count) connection\(users.count == 1 ? "" : "s") still reference it and will ask for a password instead."
        }
        if !folders.isEmpty {
            message += " \(folders.count) folder\(folders.count == 1 ? " passes" : "s pass") it down to connections; they lose it."
        }
        guard Prompts.confirm(title: "Delete “\(credential.name)”?", message: message, ok: "Delete") else { return }
        do {
            try AppModel.shared.deleteCredential(credential)
        } catch {
            Prompts.error(title: "Couldn't delete the credential", message: describe(error))
        }
    }

    // MARK: Providers

    func editProvider(_ provider: Provider?, inFolder folder: String? = nil) {
        var draft = provider.map(ProviderDraft.init) ?? ProviderDraft()
        if provider == nil, let folder { draft.parent = folder }
        let editor = ProviderEditorView(
            model: AppModel.shared,
            draft: draft,
            onSave: { [weak self] saved, syncNow in
                guard let self else { return }
                Task { @MainActor in
                    do {
                        let stored = try await AppModel.shared.saveProvider(saved)
                        self.endEditor()
                        if syncNow {
                            self.syncProvider(stored)
                        }
                    } catch {
                        Prompts.error(title: "Couldn't save the provider", message: describe(error))
                    }
                }
            },
            onCancel: { [weak self] in self?.endEditor() }
        )
        presentSheet(editor)
    }

    func deleteProvider(_ provider: Provider) {
        guard Prompts.confirm(title: "Delete “\(provider.name)”?",
                              message: "Everything it generated is removed from the sidebar too.",
                              ok: "Delete") else { return }
        do {
            try AppModel.shared.deleteProvider(provider)
        } catch {
            Prompts.error(title: "Couldn't delete the provider", message: describe(error))
        }
    }

    func syncProvider(_ provider: Provider) {
        Task { @MainActor in
            await ProviderSync.shared.sync(provider, interactive: true)
        }
    }

    // MARK: Folders

    func newFolder(in parent: String?) {
        let location = parent.map { "Inside \(($0 as NSString).lastPathComponent)" } ?? "At the top level"
        guard let name = Prompts.askText(title: "New Folder", message: location, initial: "untitled folder", ok: "Create"),
              !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            try AppModel.shared.addFolder(parent.map { "\($0)/\(name)" } ?? name)
        } catch {
            Prompts.error(title: "Couldn't create the folder", message: describe(error))
        }
    }

    func renameFolder(_ path: String) {
        let leaf = (path as NSString).lastPathComponent
        let parent = (path as NSString).deletingLastPathComponent
        guard let name = Prompts.askText(title: "Rename Folder", message: path, initial: leaf, ok: "Rename"),
              !name.trimmingCharacters(in: .whitespaces).isEmpty, name != leaf else { return }
        do {
            try AppModel.shared.renameFolder(path, to: parent.isEmpty ? name : "\(parent)/\(name)")
        } catch {
            Prompts.error(title: "Couldn't rename the folder", message: describe(error))
        }
    }

    func deleteFolder(_ path: String) {
        guard Prompts.confirm(title: "Delete folder “\((path as NSString).lastPathComponent)”?",
                              message: "Only empty folders can be deleted.", ok: "Delete") else { return }
        do {
            try AppModel.shared.deleteFolder(path)
        } catch {
            Prompts.error(title: "Couldn't delete the folder", message: describe(error))
        }
    }

    func setFolderCredential(_ path: String) {
        guard editorSheet == nil else { return }
        let editor = FolderCredentialView(
            model: AppModel.shared,
            folder: path,
            selection: AppModel.shared.folderCredentials[path],
            onSave: { [weak self] id in
                guard let self else { return }
                do {
                    try AppModel.shared.setFolderCredential(path, id)
                    self.endEditor()
                } catch {
                    Prompts.error(title: "Couldn't set the folder credential", message: describe(error))
                }
            },
            onCancel: { [weak self] in self?.endEditor() }
        )
        presentSheet(editor)
    }

    private func endEditor() {
        guard let sheet = editorSheet else { return }
        window?.endSheet(sheet)
        editorSheet = nil
    }

    func delete(_ connection: Connection) {
        guard Prompts.confirm(title: "Delete “\(connection.name)”?",
                              message: "This removes the connection from the sidebar. Open sessions are not affected.",
                              ok: "Delete") else { return }
        do {
            try AppModel.shared.delete(connection)
        } catch {
            Prompts.error(title: "Couldn't delete the connection", message: describe(error))
        }
    }

    // MARK: Workspaces

    private var otherWorkspaces: [WorkspaceWindowController] {
        ((NSApp.delegate as? AppDelegate)?.workspaces ?? []).filter { $0 !== self }
    }

    /// Moves a pane's session into another workspace, keeping it running.
    func movePane(_ pane: PaneView, to target: WorkspaceWindowController) {
        guard target !== self, let content = paneVC.lift(pane) else { return }
        target.paneVC.adopt(content)
        target.window?.makeKeyAndOrderFront(nil)
    }

    @objc func movePaneToNewWorkspace(_ sender: Any?) {
        let pane = paneVC.focusedPane
        guard canMoveToNewWorkspace, let delegate = NSApp.delegate as? AppDelegate else { return }
        let target = delegate.newWorkspaceWindow(asTab: true, beside: window)
        movePane(pane, to: target)
    }

    /// A session that already has its workspace to itself gains nothing
    /// from a new one.
    private var canMoveToNewWorkspace: Bool {
        paneVC.focusedPane.content != nil && paneVC.paneCount > 1
    }

    @objc func movePaneToWorkspace(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WorkspaceWindowController else { return }
        movePane(paneVC.focusedPane, to: target)
    }

    /// Header context menu: reconnect, where to send the pane, and close.
    /// Also what a right-click anywhere in a pane brings up once its
    /// session is over.
    private func paneMenu(for pane: PaneView) -> NSMenu? {
        guard let content = pane.content else { return nil }
        let menu = NSMenu()
        // There for every session opened from a connection, and greyed out
        // while the session is on its way up.
        if Self.connection(of: content) != nil {
            let reconnect = NSMenuItem(title: "Reconnect", action: #selector(reconnectPane(_:)), keyEquivalent: "")
            reconnect.target = self
            menu.addItem(reconnect)
            menu.addItem(.separator())
        }
        if canMoveToNewWorkspace {
            let toNew = NSMenuItem(title: "Move to New Workspace", action: #selector(movePaneToNewWorkspace(_:)), keyEquivalent: "")
            toNew.target = self
            menu.addItem(toNew)
        }
        let others = otherWorkspaces
        if !others.isEmpty {
            let submenu = NSMenu(title: "Move to Workspace")
            for workspace in others {
                let item = NSMenuItem(title: workspace.window?.title ?? "Workspace",
                                      action: #selector(movePaneToWorkspace(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = workspace
                submenu.addItem(item)
            }
            let parent = NSMenuItem(title: "Move to Workspace", action: nil, keyEquivalent: "")
            parent.submenu = submenu
            menu.addItem(parent)
        }
        if canRejoinTabs {
            let back = NSMenuItem(title: "Move Window Back to Tabs", action: #selector(rejoinTabs(_:)), keyEquivalent: "")
            back.target = self
            menu.addItem(back)
        }
        if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
        let close = NSMenuItem(title: "Close Pane", action: #selector(closePane(_:)), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
        return menu
    }

    // MARK: Actions (menu + toolbar)

    @objc func newConnection(_ sender: Any?) { edit(nil) }
    @objc func newCredential(_ sender: Any?) { editCredential(nil) }
    @objc func newProvider(_ sender: Any?) { editProvider(nil) }
    @objc func splitRight(_ sender: Any?) { paneVC.split(.horizontal) }
    @objc func splitDown(_ sender: Any?) { paneVC.split(.vertical) }
    @objc func focusNextPane(_ sender: Any?) { paneVC.focusNeighbor(1) }
    @objc func focusPreviousPane(_ sender: Any?) { paneVC.focusNeighbor(-1) }

    @objc func closePane(_ sender: Any?) {
        let pane = paneVC.focusedPane
        if let warning = pane.content?.closeWarning,
           !Prompts.confirm(title: "Close pane?", message: warning, ok: "Close") {
            return
        }
        paneVC.closePane(pane.id)
    }

    /// Also reached by double-clicking the workspace's tab. An empty name
    /// goes back to naming the tab after its sessions.
    @objc func renameWorkspace(_ sender: Any?) {
        guard let window else { return }
        guard let entered = Prompts.askText(
            title: "Rename Workspace",
            message: "Double-click a tab to rename it any time. Leave the name empty to have the tab named after its sessions.",
            initial: window.title, ok: "Rename") else { return }
        let name = entered.trimmingCharacters(in: .whitespaces)
        // Confirming the automatic name unchanged does not pin it.
        if customName == nil, name == window.title { return }
        customName = name.isEmpty ? nil : name
        refreshTitle()
    }

    private var canClosePane: Bool {
        paneVC.focusedPane.content != nil || paneVC.paneCount > 1
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(closePane(_:)): return canClosePane
        case #selector(reconnectPane(_:)): return paneVC.focusedPane.content?.canReconnect ?? false
        case #selector(rejoinTabs(_:)): return canRejoinTabs
        case #selector(browseFiles(_:)): return focusedConnection.map { $0.kind.usesSsh || $0.kind.isFileTransfer } ?? false
        case #selector(movePaneToNewWorkspace(_:)): return canMoveToNewWorkspace
        case #selector(movePaneToWorkspace(_:)): return paneVC.focusedPane.content != nil
        case #selector(focusNextPane(_:)), #selector(focusPreviousPane(_:)): return paneVC.paneCount > 1
        default: return true
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case Self.closePaneItem: return canClosePane
        case Self.browseFilesItem: return focusedConnection.map { $0.kind.usesSsh || $0.kind.isFileTransfer } ?? false
        default: return true
        }
    }

    // MARK: NSWindowDelegate

    /// After every event the window is on screen for: the moment to see
    /// whether its tab was dragged out or dropped among others.
    func windowDidUpdate(_ notification: Notification) {
        noteTabGroup()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let live = paneVC.sessionsToWarnAbout
        guard live > 0 else { return true }
        return Prompts.confirm(title: "Close “\(sender.title)”?",
                               message: "\(live) active session\(live == 1 ? "" : "s") will be disconnected.",
                               ok: "Close")
    }

    func windowWillClose(_ notification: Notification) {
        paneVC.terminateAll()
        let left = otherWorkspaces
        (NSApp.delegate as? AppDelegate)?.windowControllerDidClose(self)
        // The tabs left behind have one neighbour fewer, and no event of
        // their own to notice it by when a session ended by itself.
        DispatchQueue.main.async {
            for workspace in left { workspace.noteTabGroup(tellingOthers: false) }
        }
    }

    // MARK: NSToolbarDelegate

    private static let newConnectionItem = NSToolbarItem.Identifier("newConnection")
    private static let localTerminalItem = NSToolbarItem.Identifier("localTerminal")
    private static let splitRightItem = NSToolbarItem.Identifier("splitRight")
    private static let splitDownItem = NSToolbarItem.Identifier("splitDown")
    private static let closePaneItem = NSToolbarItem.Identifier("closePane")
    private static let browseFilesItem = NSToolbarItem.Identifier("browseFiles")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.newConnectionItem, Self.localTerminalItem, .flexibleSpace,
         Self.browseFilesItem, Self.splitRightItem, Self.splitDownItem, Self.closePaneItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.newConnectionItem:
            return toolbarItem(id, symbol: "plus", label: "New Connection", action: #selector(newConnection(_:)))
        case Self.localTerminalItem:
            return toolbarItem(id, symbol: "terminal", label: "New Local Terminal", action: #selector(newLocalTerminal(_:)))
        case Self.browseFilesItem:
            return toolbarItem(id, symbol: "folder", label: "Browse Files", action: #selector(browseFiles(_:)))
        case Self.splitRightItem:
            return toolbarItem(id, symbol: "rectangle.split.2x1", label: "Split Right", action: #selector(splitRight(_:)))
        case Self.splitDownItem:
            return toolbarItem(id, symbol: "rectangle.split.1x2", label: "Split Down", action: #selector(splitDown(_:)))
        case Self.closePaneItem:
            return toolbarItem(id, symbol: "xmark.rectangle", label: "Close Pane", action: #selector(closePane(_:)))
        default:
            return nil
        }
    }

    private func toolbarItem(_ id: NSToolbarItem.Identifier, symbol: String, label: String, action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.toolTip = label
        item.target = self
        item.action = action
        item.isBordered = true
        return item
    }
}
