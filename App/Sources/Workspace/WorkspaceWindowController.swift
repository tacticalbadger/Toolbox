import AppKit
import SwiftUI

/// The workspace's split into sidebar and sessions.
private final class WorkspaceSplitViewController: NSSplitViewController {
    /// Asked first when the sidebar is to be shown or hidden; `true` means
    /// the workspace has dealt with it.
    var sidebarToggled: (() -> Bool)?

    override func toggleSidebar(_ sender: Any?) {
        if sidebarToggled?() == true { return }
        super.toggleSidebar(sender)
    }
}

/// One workspace: a window holding the connection sidebar and, beside it,
/// a layout of panes, each with tabs of its own. Every session is a tab.
/// A new one opens in the pane that has the focus; putting sessions side
/// by side is dragging a tab onto the edge of a pane. Another workspace is
/// another window, and the user's to ask for.
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
    NSMenuItemValidation, NSToolbarItemValidation, NSSearchFieldDelegate {
    let paneVC = PaneContainerViewController()
    private let splitVC = WorkspaceSplitViewController()
    private(set) var sidebar: SidebarOutlineController!
    private var editorSheet: NSWindow?

    /// Whether this workspace is a tab that was taken out of a window to
    /// be one of its own (dragged out, or Move Tab to New Window). Such a
    /// window is that session under a plain title bar and its tab: no
    /// sidebar, no toolbar. It is a whole workspace again once a second
    /// session joins it, once its session is gone, and when the sidebar is
    /// asked for (View ▸ Toggle Sidebar).
    private(set) var standsAlone = false {
        didSet {
            if standsAlone != oldValue { applyChrome() }
        }
    }
    /// How the sidebar was when the workspace became a window of its own.
    private var sidebarWasCollapsed = false
    /// The window's toolbar, kept while the window goes without one.
    private var toolbar: NSToolbar?

    /// A workspace with one empty pane, or one made of a tab that arrives
    /// with its session running (`alone`: as a window of that only).
    init(adopting tab: SessionTab? = nil, standsAlone alone: Bool = false) {
        standsAlone = alone
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Toolbox"
        // The tabs are the panes' own, one for every session. The
        // system's window tabs would be a second row of them.
        window.tabbingMode = .disallowed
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
        // One filter, two fields: the sidebar's own and the toolbar's.
        sidebar.onFilterChange = { [weak self] text in
            guard let field = self?.searchItem.searchField, field.stringValue != text else { return }
            field.stringValue = text
        }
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

        paneVC.onLayoutChange = { [weak self] in self?.refresh() }
        paneVC.onContentChange = { [weak self] in self?.refresh() }
        paneVC.onEmptied = { [weak self] in self?.workspaceEmptied() }
        paneVC.onOpenConnection = { [weak self] connection, pane in self?.open(connection, in: pane) }
        paneVC.tabMenuProvider = { [weak self] pane, tab in self?.tabMenu(for: tab, in: pane) }
        paneVC.onCloseTabRequest = { [weak self] pane, tab in self?.close(tab, in: pane) }
        paneVC.onRenameTabRequest = { [weak self] tab in self?.rename(tab) }
        paneVC.onDetachTab = { [weak self] id, point in
            guard let self, let tab = self.paneVC.tabs.first(where: { $0.id == id }) else { return }
            self.detach(tab, at: point)
        }
        paneVC.tabFinder = { id in
            (NSApp.delegate as? AppDelegate)?.tab(id).map { ($0.0.paneVC, $0.1, $0.2) }
        }
        splitVC.sidebarToggled = { [weak self] in
            // A window of its session only has no sidebar to show by
            // itself: the whole workspace comes back, sidebar open.
            guard let self, self.standsAlone else { return false }
            self.sidebarWasCollapsed = false
            self.standsAlone = false
            return true
        }

        if let tab { paneVC.focusedPane.add(tab) }
        if alone { applyChrome() }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Where sessions go

    /// Where a new session goes when nobody chose a pane for it: a tab of
    /// the pane that has the focus, in the workspace it was asked for in.
    /// Never a new pane and never another workspace: putting sessions side
    /// by side is left to the user (drag a tab or a connection onto the
    /// edge of a pane, or split and open into the empty pane), and so is
    /// opening a second workspace.
    private func placeForNewSession() -> (workspace: WorkspaceWindowController, pane: PaneView) {
        // A window of its session only is not where sessions collect,
        // unless the user made room there (an empty pane). The next one
        // goes where it would from the workspace window in front, or into
        // a workspace window of its own when there is none.
        if standsAlone, !paneVC.focusedPane.tabs.isEmpty, let delegate = NSApp.delegate as? AppDelegate {
            if let home = delegate.frontWholeWorkspace { return home.placeForNewSession() }
            let workspace = delegate.newWorkspaceWindow()
            return (workspace, workspace.paneVC.focusedPane)
        }
        return (self, paneVC.focusedPane)
    }

    /// The same, with that workspace's window in front when it is another.
    private func placeInFront() -> (workspace: WorkspaceWindowController, pane: PaneView) {
        let place = placeForNewSession()
        if place.workspace !== self { place.workspace.window?.makeKeyAndOrderFront(nil) }
        return place
    }

    /// Puts a session into a pane, as a new tab that is showing.
    private func put(_ content: PaneContent, in pane: PaneView) {
        pane.add(SessionTab(content))
        paneVC.setFocus(pane.id, makeFirstResponder: true)
    }

    func matchSidebar(of other: WorkspaceWindowController) {
        guard let mine = splitVC.splitViewItems.first, let theirs = other.splitVC.splitViewItems.first else { return }
        window?.layoutIfNeeded()
        mine.isCollapsed = theirs.isCollapsed
        if !theirs.isCollapsed {
            splitVC.splitView.setPosition(theirs.viewController.view.frame.width, ofDividerAt: 0)
        }
        sidebar.adopt(other.sidebar.viewState)
    }

    // MARK: Tabs

    /// The tab a menu item is about and the pane it is in: an item of a
    /// tab's own menu names the tab, anything else means the tab showing
    /// in the pane that has the focus.
    private func target(of sender: Any?) -> (pane: PaneView, tab: SessionTab)? {
        if let named = (sender as? NSMenuItem)?.representedObject as? SessionTab {
            return paneVC.pane(holding: named).map { ($0, named) }
        }
        let pane = paneVC.focusedPane
        return pane.selectedTab.map { (pane, $0) }
    }

    /// Closes a tab, after a question when that interrupts something.
    func close(_ tab: SessionTab, in pane: PaneView, asking: Bool = true) {
        if asking, let warning = tab.content.closeWarning,
           !Prompts.confirm(title: "Close “\(tab.title)”?", message: warning, ok: "Close") {
            return
        }
        pane.close(tab)
    }

    /// File ▸ Close Tab, the toolbar's button and a tab's own menu. On a
    /// pane with no tab among others it closes the pane.
    @objc func closeTab(_ sender: Any?) {
        guard let (pane, tab) = target(of: sender) else {
            if paneVC.paneCount > 1 { paneVC.closePane(paneVC.focusedPane.id) }
            return
        }
        close(tab, in: pane)
    }

    /// File ▸ Close Pane: the pane that has the focus, with every tab in
    /// it.
    @objc func closePane(_ sender: Any?) {
        let pane = paneVC.focusedPane
        let warnings = pane.tabs.compactMap { $0.content.closeWarning }
        if !warnings.isEmpty {
            let message = warnings.count == 1 ? warnings[0] : "\(warnings.count) active sessions will be disconnected."
            guard Prompts.confirm(title: "Close pane?", message: message, ok: "Close") else { return }
        }
        paneVC.closePane(pane.id)
    }

    /// Also reached by double-clicking the tab. An empty name goes back to
    /// naming the tab after its session.
    private func rename(_ tab: SessionTab) {
        guard let entered = Prompts.askText(
            title: "Rename Tab",
            message: "Double-click a tab to rename it any time. Leave the name empty to have the tab named after its session.",
            initial: tab.title, ok: "Rename") else { return }
        let name = entered.trimmingCharacters(in: .whitespaces)
        // Confirming the automatic name unchanged does not pin it.
        if tab.customName == nil, name == tab.title { return }
        tab.customName = name.isEmpty ? nil : name
        paneVC.pane(holding: tab)?.refreshTabs()
    }

    @objc func renameTab(_ sender: Any?) {
        if let (_, tab) = target(of: sender) { rename(tab) }
    }

    // Named apart from NSWindow's own actions for the system's window tabs
    // (`selectNextTab:`, `selectPreviousTab:`), which every window has.
    @objc func showNextTab(_ sender: Any?) { paneVC.focusedPane.selectNeighbor(1) }
    @objc func showPreviousTab(_ sender: Any?) { paneVC.focusedPane.selectNeighbor(-1) }

    /// Pane ▸ Move Tab to New Pane on the Right, and Below, and the same
    /// in a tab's menu: what dragging the tab onto that edge of its pane
    /// does. The item's tag says which edge.
    @objc func moveTabToNewPane(_ sender: NSMenuItem) {
        guard let (pane, tab) = target(of: sender) else { return }
        paneVC.drop(tab.id, on: pane, .zone(sender.tag == 1 ? .bottom : .right))
    }

    @objc func moveTabToWorkspace(_ sender: NSMenuItem) {
        guard let (tab, workspace) = sender.representedObject as? (SessionTab, WorkspaceWindowController) else { return }
        workspace.paneVC.drop(tab.id, on: workspace.paneVC.focusedPane, .strip(Int.max))
    }

    /// The toolbar, the window's title, and whether this is still a window
    /// of one session only: after anything about the panes or their tabs
    /// changed.
    private func refresh() {
        guard let window else { return }
        window.toolbar?.validateVisibleItems()
        // More than one session is not a window of one session only.
        if standsAlone, paneVC.tabs.count > 1 { standsAlone = false }
        let title = paneVC.focusedPane.selectedTab?.title ?? "Toolbox"
        if window.title != title { window.title = title }
    }

    /// The last tab of the only pane was closed or moved away. A window
    /// that was only that session has no reason to stay; a workspace
    /// window does, as the place the next session goes.
    private func workspaceEmptied() {
        if standsAlone, !otherWorkspaces.isEmpty, editorSheet == nil {
            window?.close()
        } else {
            // The last workspace window there is: with its sidebar, to
            // open the next session from.
            standsAlone = false
        }
    }

    // MARK: A window of its own

    /// Whether a tab can be taken out to be a window of its own: it is
    /// not already all there is to such a window.
    private func canDetach(_ tab: SessionTab) -> Bool {
        !(standsAlone && paneVC.tabs.count == 1)
    }

    /// Makes a tab a window of its own that shows its session only: what
    /// dragging it out of every workspace window does (`screenPoint`:
    /// where it was let go) and Move Tab to New Window. The workspace it
    /// leaves keeps everything else.
    @discardableResult
    func detach(_ tab: SessionTab, at screenPoint: NSPoint? = nil) -> WorkspaceWindowController? {
        guard let pane = paneVC.pane(holding: tab), canDetach(tab),
              let delegate = NSApp.delegate as? AppDelegate, let window else { return nil }
        // The size its pane has now, so the session need not change size
        // for the move.
        let size = pane.frame.size
        let corner = screenPoint.map { NSPoint(x: $0.x - 60, y: $0.y + 14) }
            ?? NSPoint(x: window.frame.minX + 40, y: window.frame.maxY - 40)
        pane.release(tab)
        return delegate.newWorkspaceWindow(adopting: tab, standsAlone: true, contentSize: size, topLeft: corner)
    }

    @objc func detachTab(_ sender: Any?) {
        if let (_, tab) = target(of: sender) { detach(tab) }
    }

    /// Whether there is a workspace to go back to: this is a window of its
    /// session only, and a whole workspace window is open.
    private var canRejoinTabs: Bool {
        standsAlone && (NSApp.delegate as? AppDelegate)?.frontWholeWorkspace != nil
    }

    /// The way back without dragging: the window's session becomes the
    /// last tab of the focused pane of the workspace window in front, and
    /// the window goes.
    @objc func rejoinTabs(_ sender: Any?) {
        guard standsAlone, let home = (NSApp.delegate as? AppDelegate)?.frontWholeWorkspace else { return }
        for tab in paneVC.tabs {
            home.paneVC.drop(tab.id, on: home.paneVC.focusedPane, .strip(Int.max))
        }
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
    }

    /// What the window shows around its sessions, for `--snapshot`.
    var chromeDescription: String {
        let sidebarShown = splitVC.splitViewItems.first?.isCollapsed == false
        return "window=\(standsAlone ? "session only" : "whole") toolbar=\(window?.toolbar?.isVisible == true) "
            + "sidebar=\(sidebarShown)"
    }

    // MARK: Search

    /// The toolbar's search field: the sidebar's filter, at the other end
    /// of the window.
    private lazy var searchItem: NSSearchToolbarItem = {
        let item = NSSearchToolbarItem(itemIdentifier: Self.searchItemID)
        item.label = "Search"
        item.toolTip = "Show only the connections and credentials whose name, host, user or folder holds this"
        item.preferredWidthForSearchField = 240
        let field = item.searchField
        field.placeholderString = "Search"
        field.sendsSearchStringImmediately = true
        field.delegate = self
        return item
    }()

    /// What the toolbar's search field holds.
    var searchText: String { searchItem.searchField.stringValue }
    var searchField: NSSearchField { searchItem.searchField }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchItem.searchField else { return }
        searchChanged()
    }

    /// The field was emptied by its × or by Escape.
    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        guard sender === searchItem.searchField else { return }
        searchChanged()
    }

    private func searchChanged() {
        let text = searchItem.searchField.stringValue
        sidebar.setFilter(text)
        // What is searched for is found in the sidebar: it has to be there.
        if !text.isEmpty, let item = splitVC.splitViewItems.first, item.isCollapsed {
            item.isCollapsed = false
        }
    }

    /// Return and the down arrow go on into the list of what was found.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchItem.searchField,
              commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.moveDown(_:)) else { return false }
        return sidebar.takeKeyboardInList()
    }

    /// View ▸ Search Connections: the keyboard into the toolbar's field.
    @objc func searchConnections(_ sender: Any?) {
        guard !standsAlone else { return }
        searchItem.beginSearchInteraction()
    }

    // MARK: Connections

    /// Opens a connection as a tab of `target`, or where new sessions go.
    func open(_ connection: Connection, in target: PaneView? = nil) {
        if connection.kind.isFileTransfer {
            openFiles(connection, in: target)
            return
        }
        guard let pane = target else {
            let place = placeInFront()
            place.workspace.open(connection, in: place.pane)
            return
        }
        switch connection.kind {
        case .sftp, .ftp, .ftps:
            return
        case .ssh:
            let session = TerminalSessionView(connection: connection)
            put(session, in: pane)
            connect(session)
        case .rdp:
            let session = RdpSessionView(connection: connection)
            put(session, in: pane)
            connect(session)
        case .vnc:
            let session = VncSessionView(connection: connection)
            put(session, in: pane)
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

    /// Connects a session again where it is, in its tab: one that is over
    /// (cut off, ended by the host, failed) and one that is running (a
    /// host that has locked takes a new connection straight to the
    /// desktop). The connection is taken as it is saved now, and its
    /// credentials are found again as when it was opened: a session that
    /// is over keeps none.
    func reconnect(_ content: PaneContent, asking: Bool = true) {
        guard content.canReconnect else { return }
        if asking, let warning = content.reconnectWarning,
           !Prompts.confirm(title: "Reconnect “\(content.tabTitle)”?", message: warning, ok: "Reconnect") {
            return
        }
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

    /// Pane ▸ Reconnect and the item of a tab's menu: that tab is shown,
    /// and its session connected again.
    @objc func reconnectTab(_ sender: Any?) {
        guard let (pane, tab) = target(of: sender) else { return }
        pane.select(tab)
        paneVC.setFocus(pane.id, makeFirstResponder: true)
        reconnect(tab.content)
    }

    /// Opens a file browser: SFTP for SSH and SFTP connections, FTP or FTPS
    /// for those kinds.
    func openFiles(_ connection: Connection, in target: PaneView? = nil) {
        guard connection.kind.usesSsh || connection.kind.isFileTransfer else {
            Prompts.info(title: "File browsing needs SSH or FTP",
                         message: "This connection is \(connection.kind.label). Create a File Transfer connection for the host instead.")
            return
        }
        guard let pane = target else {
            let place = placeInFront()
            place.workspace.openFiles(connection, in: place.pane)
            return
        }
        let files = SftpPaneView(connection: connection)
        put(files, in: pane)
        connect(files)
    }

    /// Opens a terminal running the user's shell on this Mac.
    func openLocalTerminal(in target: PaneView? = nil) {
        guard let pane = target else {
            let place = placeInFront()
            place.workspace.openLocalTerminal(in: place.pane)
            return
        }
        put(LocalTerminalView(), in: pane)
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

    /// The connection behind the session showing in the focused pane, if
    /// any.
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

    /// Sessions that closing the window would interrupt.
    var sessionsToWarnAbout: Int {
        paneVC.sessionsToWarnAbout
    }

    /// Ends every session of the window.
    func terminateAll() {
        paneVC.terminateAll()
    }

    /// The menu of a tab: what a right-click on it brings up, and one
    /// anywhere in its session once that is over. Its items name the tab,
    /// which need not be the one showing in the pane that has the focus.
    private func tabMenu(for tab: SessionTab, in pane: PaneView) -> NSMenu {
        let menu = NSMenu()
        @discardableResult
        func add(_ title: String, _ action: Selector, tag: Int = 0) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = tab
            item.tag = tag
            menu.addItem(item)
            return item
        }
        // There for every session opened from a connection, and greyed out
        // while the session is on its way up.
        if Self.connection(of: tab.content) != nil {
            add("Reconnect", #selector(reconnectTab(_:)))
            menu.addItem(.separator())
        }
        add("Rename Tab…", #selector(renameTab(_:)))
        menu.addItem(.separator())
        add("Move to New Pane on the Right", #selector(moveTabToNewPane(_:)), tag: 0)
        add("Move to New Pane Below", #selector(moveTabToNewPane(_:)), tag: 1)
        add("Move to New Window", #selector(detachTab(_:)))
        let others = otherWorkspaces.filter { !$0.standsAlone }
        if !standsAlone, !others.isEmpty {
            let submenu = NSMenu(title: "Move to Workspace")
            for workspace in others {
                let item = NSMenuItem(title: workspace.window?.title ?? "Workspace",
                                      action: #selector(moveTabToWorkspace(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = (tab, workspace)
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
        menu.addItem(.separator())
        add("Close Tab", #selector(closeTab(_:)))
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

    /// Something to close: a tab, or an empty pane among others.
    private var canCloseTab: Bool {
        paneVC.focusedPane.selectedTab != nil || paneVC.paneCount > 1
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(closeTab(_:)): return target(of: menuItem) != nil || paneVC.paneCount > 1
        case #selector(closePane(_:)): return paneVC.paneCount > 1 || !paneVC.focusedPane.tabs.isEmpty
        case #selector(reconnectTab(_:)): return target(of: menuItem)?.tab.content.canReconnect ?? false
        case #selector(renameTab(_:)): return target(of: menuItem) != nil
        case #selector(rejoinTabs(_:)): return canRejoinTabs
        case #selector(detachTab(_:)): return target(of: menuItem).map { canDetach($0.tab) } ?? false
        case #selector(moveTabToNewPane(_:)):
            // Not a pane's only tab: nothing would be left beside the new
            // pane.
            return target(of: menuItem).map { $0.pane.tabs.count > 1 } ?? false
        case #selector(browseFiles(_:)): return focusedConnection.map { $0.kind.usesSsh || $0.kind.isFileTransfer } ?? false
        case #selector(focusNextPane(_:)), #selector(focusPreviousPane(_:)): return paneVC.paneCount > 1
        case #selector(showNextTab(_:)), #selector(showPreviousTab(_:)): return paneVC.focusedPane.tabs.count > 1
        case #selector(searchConnections(_:)): return !standsAlone
        default: return true
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case Self.closeTabItem: return canCloseTab
        case Self.browseFilesItem: return focusedConnection.map { $0.kind.usesSsh || $0.kind.isFileTransfer } ?? false
        default: return true
        }
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let live = sessionsToWarnAbout
        guard live > 0 else { return true }
        return Prompts.confirm(title: "Close “\(sender.title)”?",
                               message: "\(live) active session\(live == 1 ? "" : "s") will be disconnected.",
                               ok: "Close")
    }

    func windowWillClose(_ notification: Notification) {
        terminateAll()
        (NSApp.delegate as? AppDelegate)?.windowControllerDidClose(self)
    }

    // MARK: NSToolbarDelegate

    private static let newConnectionItem = NSToolbarItem.Identifier("newConnection")
    private static let localTerminalItem = NSToolbarItem.Identifier("localTerminal")
    private static let splitRightItem = NSToolbarItem.Identifier("splitRight")
    private static let splitDownItem = NSToolbarItem.Identifier("splitDown")
    private static let closeTabItem = NSToolbarItem.Identifier("closePane")
    private static let browseFilesItem = NSToolbarItem.Identifier("browseFiles")
    private static let searchItemID = NSToolbarItem.Identifier("searchConnections")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.newConnectionItem, Self.localTerminalItem, .flexibleSpace,
         Self.browseFilesItem, Self.splitRightItem, Self.splitDownItem, Self.closeTabItem, Self.searchItemID]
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
            return toolbarItem(id, symbol: "rectangle.split.2x1", label: "Split Right", action: #selector(splitRight(_:)),
                               help: "Split Right: an empty pane beside this one, to open a session in or drag a tab into")
        case Self.splitDownItem:
            return toolbarItem(id, symbol: "rectangle.split.1x2", label: "Split Down", action: #selector(splitDown(_:)),
                               help: "Split Down: an empty pane below this one, to open a session in or drag a tab into")
        case Self.closeTabItem:
            return toolbarItem(id, symbol: "xmark.rectangle", label: "Close Tab", action: #selector(closeTab(_:)))
        case Self.searchItemID:
            return searchItem
        default:
            return nil
        }
    }

    private func toolbarItem(_ id: NSToolbarItem.Identifier, symbol: String, label: String, action: Selector,
                             help: String? = nil) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.toolTip = help ?? label
        item.target = self
        item.action = action
        item.isBordered = true
        return item
    }
}
