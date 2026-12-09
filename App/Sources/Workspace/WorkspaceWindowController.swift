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
/// the sessions, each in a tab of the strip above them. Sessions open as
/// tabs of the workspace they were asked for in; another workspace is
/// another window, and the user's to ask for.
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
    NSMenuItemValidation, NSToolbarItemValidation, NSSearchFieldDelegate {
    private let splitVC = WorkspaceSplitViewController()
    private let area = SessionAreaViewController()
    private(set) var sidebar: SidebarOutlineController!
    private var editorSheet: NSWindow?

    /// The tabs, in the order of the strip. There is always one: with no
    /// session open it is a blank tab, where the next session goes.
    private(set) var tabs: [SessionTab] = []
    /// The tab that is showing.
    private(set) var selectedTab: SessionTab
    /// The pane layout of the tab that is showing.
    var paneVC: PaneContainerViewController { selectedTab.paneVC }

    /// Whether this workspace is a tab that was taken out of a strip to be
    /// a window of its own (dragged out, or Window ▸ Move Tab to New
    /// Window). Such a window is its sessions under a plain title bar: no
    /// sidebar, no toolbar, no strip of tabs. It is a whole workspace again
    /// once a second tab joins it, once its sessions are gone, and when the
    /// sidebar is asked for (View ▸ Toggle Sidebar).
    private(set) var standsAlone = false {
        didSet {
            if standsAlone != oldValue { applyChrome() }
        }
    }
    /// How the sidebar was when the workspace became a window of its own.
    private var sidebarWasCollapsed = false
    /// The window's toolbar, kept while the window goes without one.
    private var toolbar: NSToolbar?

    /// A workspace with a blank tab, or one made of a tab that arrives
    /// with its sessions running (`alone`: as a window of those only).
    init(adopting tab: SessionTab? = nil, standsAlone alone: Bool = false) {
        let first = tab ?? SessionTab()
        selectedTab = first
        standsAlone = alone
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Toolbox"
        // The tabs are the workspace's own, one for every session. The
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
        let content = NSSplitViewItem(viewController: area)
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

        let strip = area.tabBar
        strip.onSelect = { [weak self] id in
            guard let self, let tab = self.tab(id) else { return }
            self.select(tab)
        }
        strip.onClose = { [weak self] id in
            guard let self, let tab = self.tab(id) else { return }
            self.close(tab)
        }
        strip.onRename = { [weak self] id in
            guard let self, let tab = self.tab(id) else { return }
            self.rename(tab)
        }
        strip.onNewTab = { [weak self] in self?.newTab(nil) }
        strip.menuProvider = { [weak self] id in
            guard let self, let tab = self.tab(id) else { return nil }
            return self.tabMenu(for: tab)
        }
        strip.onDrop = { [weak self] id, slot in self?.tabDropped(id, at: slot) }
        strip.onDetach = { [weak self] id, point in
            guard let self, let tab = self.tab(id) else { return }
            self.detach(tab, at: point)
        }
        area.acceptsTab = { [weak self] id in
            guard let self else { return false }
            return self.tab(id) == nil && (NSApp.delegate as? AppDelegate)?.tab(id) != nil
        }
        area.onDropTab = { [weak self] id in self?.tabDropped(id, at: nil) }
        splitVC.sidebarToggled = { [weak self] in
            // A window of its sessions only has no sidebar to show by
            // itself: the whole workspace comes back, sidebar open.
            guard let self, self.standsAlone else { return false }
            self.sidebarWasCollapsed = false
            self.standsAlone = false
            return true
        }

        install(first)
        area.show(first.paneVC)
        if alone { applyChrome() }
        refreshTitles()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Where sessions go

    /// Where a new session goes when nobody chose a pane for it: an empty
    /// pane of the tab that is showing, else a blank tab of this workspace,
    /// else a new tab at the end of its strip. Never another workspace, and
    /// never a split: putting sessions side by side is left to the user
    /// (Split Right or Down and open into the empty pane, drop a connection
    /// on a pane's edge, or move a pane to another tab), and so is opening
    /// a second workspace.
    private func placeForNewSession() -> (workspace: WorkspaceWindowController, pane: PaneView) {
        if let pane = paneVC.emptyPane { return (self, pane) }
        // A window of its sessions only is not where sessions collect. The
        // next one goes where it would from the workspace window in front,
        // or into a workspace window of its own when there is none.
        if standsAlone, let delegate = NSApp.delegate as? AppDelegate {
            if let home = delegate.frontWholeWorkspace { return home.placeForNewSession() }
            let workspace = delegate.newWorkspaceWindow()
            return (workspace, workspace.paneVC.focusedPane)
        }
        let tab = tabs.first { $0.isBlank } ?? addTab()
        select(tab)
        return (self, tab.paneVC.focusedPane)
    }

    /// The same, with that workspace's window in front when it is another.
    private func placeInFront() -> (workspace: WorkspaceWindowController, pane: PaneView) {
        let place = placeForNewSession()
        if place.workspace !== self { place.workspace.window?.makeKeyAndOrderFront(nil) }
        return place
    }

    /// Puts a session into a pane, showing the pane's tab.
    private func put(_ content: PaneContent, in pane: PaneView) {
        if let tab = tab(of: pane), tab !== selectedTab { select(tab, takingKeyboard: false) }
        pane.setContent(content)
        layout(of: pane).setFocus(pane.id, makeFirstResponder: true)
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

    private func tab(_ id: UUID) -> SessionTab? {
        tabs.first { $0.id == id }
    }

    private func tab(of pane: PaneView) -> SessionTab? {
        tabs.first { $0.paneVC.owns(pane) }
    }

    /// The layout a pane is part of: its tab's.
    private func layout(of pane: PaneView) -> PaneContainerViewController {
        tab(of: pane)?.paneVC ?? paneVC
    }

    private func holds(_ tab: SessionTab) -> Bool {
        tabs.contains { $0 === tab }
    }

    /// The tab a menu item is about (an item of a tab's own menu names
    /// it), else the one that is showing.
    private func tab(for sender: Any?) -> SessionTab {
        ((sender as? NSMenuItem)?.representedObject as? SessionTab).flatMap { holds($0) ? $0 : nil } ?? selectedTab
    }

    /// Takes a tab into the strip: a new one, or one that arrives from
    /// another workspace with its sessions running.
    private func install(_ tab: SessionTab, at index: Int? = nil) {
        let layout = tab.paneVC
        layout.onLayoutChange = { [weak self] in
            self?.window?.toolbar?.validateVisibleItems()
            self?.refreshTitles()
        }
        layout.onContentChange = { [weak self] in self?.refreshTitles() }
        layout.onEmptied = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.tabEmptied(tab)
        }
        layout.onOpenConnection = { [weak self] connection, pane in self?.open(connection, in: pane) }
        layout.contextMenuProvider = { [weak self] pane in self?.paneMenu(for: pane) }
        tabs.insert(tab, at: min(max(index ?? tabs.count, 0), tabs.count))
        area.add(layout)
    }

    /// Takes a tab out of the strip without touching its sessions: it was
    /// closed (they are over by then) or is on its way to another window.
    /// The tab beside it is shown in its place, and a blank one when it
    /// was the last.
    private func remove(_ tab: SessionTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        let layout = tab.paneVC
        // In the tab that goes, or nowhere because what it was in is gone
        // already: then it is the next tab's. Not when the user is typing
        // elsewhere in the window, in the sidebar's filter for one.
        let hadKeyboard = keyboardIsInside(layout.view) || window?.firstResponder === window
        tabs.remove(at: index)
        area.remove(layout)
        layout.onLayoutChange = nil
        layout.onContentChange = nil
        layout.onEmptied = nil
        layout.onOpenConnection = nil
        layout.contextMenuProvider = nil
        if tabs.isEmpty { install(SessionTab()) }
        if selectedTab === tab {
            let next = tabs[min(index, tabs.count - 1)]
            selectedTab = next
            area.show(next.paneVC)
            if hadKeyboard { next.paneVC.focusedPane.focus() }
        }
        window?.toolbar?.validateVisibleItems()
        refreshTitles()
    }

    private func keyboardIsInside(_ view: NSView) -> Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: view) == true
    }

    /// Shows a tab. The keyboard goes to its session when the tab was
    /// asked for (`takingKeyboard`), and also when it was in the session
    /// that is no longer showing: it does not stay behind in there.
    func select(_ tab: SessionTab, takingKeyboard: Bool = true) {
        guard holds(tab) else { return }
        let keyboardLeft = tab !== selectedTab && keyboardIsInside(selectedTab.paneVC.view)
        selectedTab = tab
        area.show(tab.paneVC)
        if takingKeyboard || keyboardLeft { tab.paneVC.focusedPane.focus() }
        window?.toolbar?.validateVisibleItems()
        refreshTitles()
    }

    /// A blank tab at the end of the strip, not showing yet.
    @discardableResult
    private func addTab() -> SessionTab {
        let tab = SessionTab()
        install(tab)
        // More than one tab is not a window of one tab's sessions.
        standsAlone = false
        refreshTitles()
        return tab
    }

    /// File ▸ New Tab and the strip's "+": a blank tab, showing. From a
    /// window of its sessions only it goes where sessions go from there.
    @objc func newTab(_ sender: Any?) {
        if standsAlone, let home = (NSApp.delegate as? AppDelegate)?.frontWholeWorkspace {
            home.newTab(sender)
            home.window?.makeKeyAndOrderFront(nil)
            return
        }
        select(tabs.first { $0.isBlank } ?? addTab())
    }

    /// Closes a tab with every session in it, after a question when that
    /// interrupts something.
    func close(_ tab: SessionTab, asking: Bool = true) {
        guard holds(tab) else { return }
        let warnings = tab.paneVC.closeWarnings
        if asking, !warnings.isEmpty {
            let message = warnings.count == 1 ? warnings[0] : "\(warnings.count) active sessions will be disconnected."
            guard Prompts.confirm(title: "Close “\(tab.title)”?", message: message, ok: "Close") else { return }
        }
        tab.paneVC.terminateAll()
        if tabs.count == 1, standsAlone, !otherWorkspaces.isEmpty {
            window?.close()
        } else {
            remove(tab)
            if tabs.count == 1 { standsAlone = false }
        }
    }

    @objc func closeTab(_ sender: Any?) { close(tab(for: sender)) }

    /// Also reached by double-clicking the tab. An empty name goes back to
    /// naming the tab after its sessions.
    private func rename(_ tab: SessionTab) {
        guard let entered = Prompts.askText(
            title: "Rename Tab",
            message: "Double-click a tab to rename it any time. Leave the name empty to have the tab named after its sessions.",
            initial: tab.title, ok: "Rename") else { return }
        let name = entered.trimmingCharacters(in: .whitespaces)
        // Confirming the automatic name unchanged does not pin it.
        if tab.customName == nil, name == tab.title { return }
        tab.customName = name.isEmpty ? nil : name
        refreshTitles()
    }

    @objc func renameTab(_ sender: Any?) { rename(tab(for: sender)) }

    // Named apart from NSWindow's own actions for the system's window tabs
    // (`selectNextTab:`, `selectPreviousTab:`), which every window has.
    @objc func showNextTab(_ sender: Any?) { selectNeighbor(1) }
    @objc func showPreviousTab(_ sender: Any?) { selectNeighbor(-1) }

    private func selectNeighbor(_ delta: Int) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === selectedTab }) else { return }
        select(tabs[(index + delta + tabs.count) % tabs.count])
    }

    /// The strip and the window's title, from the tabs as they are now.
    private func refreshTitles() {
        area.tabBar.update(items: tabs.map { SessionTabBar.Item(id: $0.id, title: $0.title, status: $0.status) },
                           selected: selectedTab.id)
        area.showsTabBar = !(standsAlone && tabs.count == 1)
        guard let window else { return }
        let unnamed = selectedTab.customName == nil && selectedTab.paneVC.contents.isEmpty
        let title = unnamed ? "Toolbox" : selectedTab.title
        if window.title != title { window.title = title }
    }

    /// A tab's last session was closed or moved away. A tab with nothing
    /// in it has no reason to stay next to others, nor has a window that
    /// was only its sessions; the only tab of a workspace does, as the
    /// place the next session goes.
    private func tabEmptied(_ tab: SessionTab) {
        // Not from inside the click or the move that emptied it, and only if
        // it is still empty by then.
        DispatchQueue.main.async { [weak self, weak tab] in
            guard let self, let tab, self.holds(tab), tab.isBlank else { return }
            if self.tabs.count > 1 {
                self.remove(tab)
            } else if self.standsAlone, !self.otherWorkspaces.isEmpty, self.editorSheet == nil {
                self.window?.close()
            } else {
                // The last workspace window there is: with its sidebar, to
                // open the next session from.
                self.standsAlone = false
            }
        }
    }

    /// A tab let go on the strip (`slot`: before the tab at that place) or
    /// on the sessions: this workspace's own changes its place, another
    /// workspace's moves here.
    private func tabDropped(_ id: UUID, at slot: Int?) {
        if let mine = tab(id) {
            if let slot { reorder(mine, to: slot) }
            return
        }
        guard let (owner, tab) = (NSApp.delegate as? AppDelegate)?.tab(id) else { return }
        owner.move(tab, to: self, at: slot)
    }

    private func reorder(_ tab: SessionTab, to slot: Int) {
        guard let from = tabs.firstIndex(where: { $0 === tab }) else { return }
        var to = min(max(slot, 0), tabs.count)
        if to > from { to -= 1 }
        guard to != from else { return }
        tabs.remove(at: from)
        tabs.insert(tab, at: to)
        refreshTitles()
    }

    /// Moves a tab into another workspace, its sessions running.
    func move(_ tab: SessionTab, to target: WorkspaceWindowController, at slot: Int? = nil) {
        guard holds(tab) else { return }
        if target === self {
            reorder(tab, to: slot ?? tabs.count)
            return
        }
        remove(tab)
        target.adopt(tab, at: slot)
        // A window of its sessions only that gave them away has nothing
        // left to show.
        if standsAlone, tabs.count == 1, tabs[0].isBlank, !otherWorkspaces.isEmpty {
            window?.close()
        }
    }

    /// Takes in a tab from another workspace and shows it.
    private func adopt(_ tab: SessionTab, at slot: Int?) {
        // A blank tab that was all there was makes way for it.
        let blank = tabs.count == 1 && tabs[0].isBlank ? tabs[0] : nil
        install(tab, at: slot)
        select(tab)
        if let blank { remove(blank) }
        if tabs.count > 1 { standsAlone = false }
        refreshTitles()
        window?.makeKeyAndOrderFront(nil)
    }

    @objc func moveTabToWorkspace(_ sender: NSMenuItem) {
        guard let (tab, target) = sender.representedObject as? (SessionTab, WorkspaceWindowController) else { return }
        move(tab, to: target)
    }

    // MARK: A window of its own

    /// Whether a tab can be taken out to be a window of its own: it has a
    /// session, and it is not already all there is to such a window.
    private func canDetach(_ tab: SessionTab) -> Bool {
        !tab.paneVC.contents.isEmpty && !(standsAlone && tabs.count == 1)
    }

    /// Makes a tab a window of its own that shows its sessions only: what
    /// dragging it out of the strip does (`screenPoint`: where it was let
    /// go) and Window ▸ Move Tab to New Window. The workspace it leaves
    /// keeps everything else, down to a blank tab when it was the last.
    @discardableResult
    func detach(_ tab: SessionTab, at screenPoint: NSPoint? = nil) -> WorkspaceWindowController? {
        guard holds(tab), canDetach(tab), let delegate = NSApp.delegate as? AppDelegate, let window else { return nil }
        // The size its sessions have now, so nothing in them has to change
        // size for the move.
        let size = tab.paneVC.view.frame.size
        let corner = screenPoint.map { NSPoint(x: $0.x - 60, y: $0.y + 14) }
            ?? NSPoint(x: window.frame.minX + 40, y: window.frame.maxY - 40)
        remove(tab)
        return delegate.newWorkspaceWindow(adopting: tab, standsAlone: true, contentSize: size, topLeft: corner)
    }

    @objc func detachTab(_ sender: Any?) { detach(tab(for: sender)) }

    /// Whether there is a strip to go back to: this is a window of its
    /// sessions only, and a whole workspace window is open.
    private var canRejoinTabs: Bool {
        standsAlone && (NSApp.delegate as? AppDelegate)?.frontWholeWorkspace != nil
    }

    /// The way back for a window that has no tab to drag: its sessions
    /// become the last tab of the workspace window in front, and the
    /// window goes.
    @objc func rejoinTabs(_ sender: Any?) {
        guard standsAlone, let home = (NSApp.delegate as? AppDelegate)?.frontWholeWorkspace else { return }
        for tab in tabs where !tab.isBlank { move(tab, to: home) }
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
        area.showsTabBar = !(standsAlone && tabs.count == 1)
    }

    /// What the window shows around its sessions, for `--snapshot`.
    var chromeDescription: String {
        let sidebarShown = splitVC.splitViewItems.first?.isCollapsed == false
        return "window=\(standsAlone ? "sessions only" : "whole") toolbar=\(window?.toolbar?.isVisible == true) "
            + "sidebar=\(sidebarShown) tabBar=\(area.showsTabBar)"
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

    /// Opens a connection in `target`, or where new sessions go.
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
        layout(of: pane).setFocus(pane.id, makeFirstResponder: true)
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

    /// Sessions that closing the window would interrupt, in all its tabs.
    var sessionsToWarnAbout: Int {
        tabs.reduce(0) { $0 + $1.paneVC.sessionsToWarnAbout }
    }

    /// Ends every session of every tab.
    func terminateAll() {
        tabs.forEach { $0.paneVC.terminateAll() }
    }

    /// Moves a pane's session into another tab, of this workspace or
    /// another, keeping it running: beside what is there.
    func movePane(_ pane: PaneView, to target: SessionTab) {
        guard let home = (NSApp.delegate as? AppDelegate)?.workspace(holding: target) else { return }
        let from = layout(of: pane)
        guard from !== target.paneVC else { return }
        // Shown first: a layout that is showing takes the keyboard for what
        // arrives in it.
        home.select(target, takingKeyboard: false)
        guard let content = from.lift(pane) else { return }
        target.paneVC.adopt(content)
        home.window?.makeKeyAndOrderFront(nil)
    }

    @objc func movePaneToNewTab(_ sender: Any?) {
        let pane = paneVC.focusedPane
        guard canMoveToNewTab else { return }
        movePane(pane, to: addTab())
    }

    /// A session that already has its tab to itself gains nothing from a
    /// new one.
    private var canMoveToNewTab: Bool {
        paneVC.focusedPane.content != nil && paneVC.paneCount > 1
    }

    @objc func movePaneToTab(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SessionTab else { return }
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
        if canMoveToNewTab {
            let toNew = NSMenuItem(title: "Move to New Tab", action: #selector(movePaneToNewTab(_:)), keyEquivalent: "")
            toNew.target = self
            menu.addItem(toNew)
        }
        let others = ((NSApp.delegate as? AppDelegate)?.workspaces ?? []).flatMap(\.tabs).filter { $0 !== selectedTab }
        if !others.isEmpty {
            let submenu = NSMenu(title: "Move to Tab")
            for tab in others {
                let item = NSMenuItem(title: tab.title, action: #selector(movePaneToTab(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = tab
                submenu.addItem(item)
            }
            let parent = NSMenuItem(title: "Move to Tab", action: nil, keyEquivalent: "")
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

    /// The menu of a tab in the strip. Its items name the tab, which need
    /// not be the one that is showing.
    private func tabMenu(for tab: SessionTab) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = tab
            menu.addItem(item)
        }
        // For the session of a tab that has one; in a tab that was split,
        // each pane's own menu has it.
        if tab.paneVC.contents.count == 1, Self.connection(of: tab.paneVC.contents.first) != nil {
            add("Reconnect", #selector(reconnectTab(_:)))
            menu.addItem(.separator())
        }
        add("Rename Tab…", #selector(renameTab(_:)))
        add("Move Tab to New Window", #selector(detachTab(_:)))
        let others = otherWorkspaces.filter { !$0.standsAlone }
        if !others.isEmpty {
            let submenu = NSMenu(title: "Move Tab to Workspace")
            for workspace in others {
                let item = NSMenuItem(title: workspace.window?.title ?? "Workspace",
                                      action: #selector(moveTabToWorkspace(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = (tab, workspace)
                submenu.addItem(item)
            }
            let parent = NSMenuItem(title: "Move Tab to Workspace", action: nil, keyEquivalent: "")
            parent.submenu = submenu
            menu.addItem(parent)
        }
        menu.addItem(.separator())
        add("Close Tab", #selector(closeTab(_:)))
        return menu
    }

    /// The pane of a tab's one session.
    private func onlySession(of tab: SessionTab) -> PaneView? {
        let filled = tab.paneVC.panesInOrder.filter { $0.content != nil }
        return filled.count == 1 ? filled[0] : nil
    }

    @objc func reconnectTab(_ sender: Any?) {
        let tab = tab(for: sender)
        guard let pane = onlySession(of: tab) else { return }
        select(tab)
        reconnect(pane)
    }

    // MARK: Actions (menu + toolbar)

    @objc func newConnection(_ sender: Any?) { edit(nil) }
    @objc func newCredential(_ sender: Any?) { editCredential(nil) }
    @objc func newProvider(_ sender: Any?) { editProvider(nil) }
    @objc func splitRight(_ sender: Any?) { paneVC.split(.horizontal) }
    @objc func splitDown(_ sender: Any?) { paneVC.split(.vertical) }
    @objc func focusNextPane(_ sender: Any?) { paneVC.focusNeighbor(1) }
    @objc func focusPreviousPane(_ sender: Any?) { paneVC.focusNeighbor(-1) }

    /// Closes the focused pane, and with its last one the tab. A blank tab
    /// among others is closed as a whole.
    @objc func closePane(_ sender: Any?) {
        if selectedTab.isBlank {
            if tabs.count > 1 { remove(selectedTab) }
            return
        }
        let pane = paneVC.focusedPane
        if let warning = pane.content?.closeWarning,
           !Prompts.confirm(title: "Close pane?", message: warning, ok: "Close") {
            return
        }
        paneVC.closePane(pane.id)
    }

    private var canClosePane: Bool {
        paneVC.focusedPane.content != nil || paneVC.paneCount > 1 || tabs.count > 1
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(closePane(_:)): return canClosePane
        case #selector(closeTab(_:)): return !(tabs.count == 1 && tab(for: menuItem).isBlank)
        case #selector(reconnectPane(_:)): return paneVC.focusedPane.content?.canReconnect ?? false
        case #selector(reconnectTab(_:)): return onlySession(of: tab(for: menuItem))?.content?.canReconnect ?? false
        case #selector(rejoinTabs(_:)): return canRejoinTabs
        case #selector(detachTab(_:)): return canDetach(tab(for: menuItem))
        case #selector(browseFiles(_:)): return focusedConnection.map { $0.kind.usesSsh || $0.kind.isFileTransfer } ?? false
        case #selector(movePaneToNewTab(_:)): return canMoveToNewTab
        case #selector(movePaneToTab(_:)): return paneVC.focusedPane.content != nil
        case #selector(focusNextPane(_:)), #selector(focusPreviousPane(_:)): return paneVC.paneCount > 1
        case #selector(showNextTab(_:)), #selector(showPreviousTab(_:)): return tabs.count > 1
        case #selector(searchConnections(_:)): return !standsAlone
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
    private static let closePaneItem = NSToolbarItem.Identifier("closePane")
    private static let browseFilesItem = NSToolbarItem.Identifier("browseFiles")
    private static let searchItemID = NSToolbarItem.Identifier("searchConnections")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.newConnectionItem, Self.localTerminalItem, .flexibleSpace,
         Self.browseFilesItem, Self.splitRightItem, Self.splitDownItem, Self.closePaneItem, Self.searchItemID]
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
        case Self.searchItemID:
            return searchItem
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
