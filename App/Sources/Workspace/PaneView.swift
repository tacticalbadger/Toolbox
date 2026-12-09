import AppKit

/// Something that can live in a pane: a terminal, a file browser, an RDP
/// or VNC surface.
@MainActor
protocol PaneContent: AnyObject {
    var view: NSView { get }
    var title: String { get }
    var isLive: Bool { get }
    var onTitleChange: ((String) -> Void)? { get set }
    var onStateChange: (() -> Void)? { get set }
    var onFocus: (() -> Void)? { get set }
    /// The session is over. `true` for a clean end (sign-out, logout,
    /// closed by us), `false` after a failure worth leaving on screen.
    var onSessionEnded: ((Bool) -> Void)? { get set }
    /// A short name for the session's tab. The session's own title can be
    /// longer and change more often.
    var tabTitle: String { get }
    /// What closing the session would interrupt, as a sentence for the
    /// question that is asked first; `nil` closes without asking.
    var closeWarning: String? { get }
    /// Whether the session can be connected again where it is: it was
    /// opened from a connection, and it is running or it is over. Not while
    /// it is on its way up.
    var canReconnect: Bool { get }
    /// What connecting again would interrupt, as a sentence for the
    /// question that is asked first; `nil` reconnects without asking.
    var reconnectWarning: String? { get }
    func focus()
    func terminate()
}

extension PaneContent {
    var tabTitle: String { title }
    var closeWarning: String? { isLive ? "The session will be disconnected." : nil }
    var canReconnect: Bool { false }
    var reconnectWarning: String? { nil }

    /// The session is over and can be connected again: what a right-click
    /// anywhere in it is for.
    var awaitsReconnect: Bool { canReconnect && !isLive }
}

/// What a session says under the reason it ended.
let reconnectHint = "Right-click to reconnect."

/// Translucent highlight of where a drop would land.
final class DropOverlayView: NSView {
    var zone: DropZone? {
        didSet { isHidden = zone == nil; needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let zone else { return }
        let b = bounds
        let rect: NSRect
        switch zone {
        case .center: rect = b.insetBy(dx: b.width * 0.12, dy: b.height * 0.12)
        case .left: rect = NSRect(x: 0, y: 0, width: b.width / 2, height: b.height)
        case .right: rect = NSRect(x: b.width / 2, y: 0, width: b.width / 2, height: b.height)
        case .top: rect = NSRect(x: 0, y: 0, width: b.width, height: b.height / 2)
        case .bottom: rect = NSRect(x: 0, y: b.height / 2, width: b.width, height: b.height / 2)
        }
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 4, dy: 4), xRadius: 8, yRadius: 8)
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

/// Where a pane's sessions lie, one over the other. Each is given the
/// size of this view by its frame, not by constraints, and that is the
/// point: a constraint ties both ways, and a session's view that has a
/// width of its own in mind (the file browser's SwiftUI view has) would
/// pull its pane towards that width through it. A split view gives way to
/// such a pull whenever it works its panes out again: of three panes that
/// were to be thirds, the one with the file browser came out at the 208
/// points its content asks for. A frame says how big the session is and
/// carries nothing back.
private final class SessionStackView: NSView {
    var sessions: [NSView] = []

    override func layout() {
        super.layout()
        for view in sessions where view.frame != bounds {
            view.frame = bounds
        }
    }
}

/// One pane of a workspace's layout: a strip of tabs and, under it, the
/// session of the tab that is showing. The sessions of its other tabs lie
/// in the same place, hidden: they stay in the window, so that each keeps
/// the size, the screen and the window it is drawn for. A pane with no
/// tab says what it is for. Tabs and sidebar connections are dropped on
/// the strip, on an edge of the pane (a new pane there) and on its middle
/// (a tab of this pane).
final class PaneView: NSView {
    let id: UUID
    private(set) var tabs: [SessionTab] = []
    private(set) var selectedTab: SessionTab?
    /// The session that is showing.
    var content: PaneContent? { selectedTab?.content }

    var onFocusRequest: (() -> Void)?
    /// A tab came, went, was shown or moved, or its name or its session's
    /// state changed.
    var onTabsChange: (() -> Void)?
    /// The pane's last tab was closed or moved away.
    var onEmptied: (() -> Void)?
    /// A tab's × was pressed. Closing it, after a question where one is
    /// due, is the workspace's business.
    var onCloseRequest: ((SessionTab) -> Void)?
    var onRenameRequest: ((SessionTab) -> Void)?
    var tabMenuProvider: ((SessionTab) -> NSMenu?)?
    /// Whether a tab let go there would be taken.
    var canDropTab: ((UUID, PaneDrop) -> Bool)?
    var onDropTab: ((UUID, PaneDrop) -> Void)?
    var onDropConnection: ((Connection, PaneDrop) -> Void)?
    /// A tab of this pane was dragged out of every workspace window.
    var onDetachTab: ((UUID, NSPoint) -> Void)?

    var isFocused = false {
        didSet { updateBorder() }
    }

    /// Whether to show which pane has the focus at all (pointless with a
    /// single pane).
    var showsFocusRing = false {
        didSet { updateBorder() }
    }

    let tabBar = SessionTabBar()
    private let body = SessionStackView()
    private let placeholder = NSTextField(wrappingLabelWithString: "No session\n\nDouble-click a connection in the sidebar, or drag one here.\nDrag a tab here to move its session to this side.\n⇧⌘T opens a terminal on this Mac.")
    private let dropOverlay = DropOverlayView()
    private var barHeight: NSLayoutConstraint?

    init(id: UUID) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 1

        placeholder.alignment = .center
        placeholder.textColor = .tertiaryLabelColor
        placeholder.font = NSFont.systemFont(ofSize: 13)
        // The words have no say in how wide the pane is. A wrapping label
        // left to itself can come to want a width of twenty thousand
        // points (one made while its pane had no size yet did), and a
        // split view gives way to that: the pane beside it, with a file
        // browser that is content with little, was squeezed to 215 points
        // where it was to have a third of the window. So the label is
        // told how wide it may want to be, presses for nothing, and is
        // only in the pane while the pane is empty.
        placeholder.preferredMaxLayoutWidth = 420
        placeholder.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        placeholder.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        for view in [tabBar, body, placeholder, dropOverlay] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        addSubview(body)
        addSubview(tabBar)
        addSubview(dropOverlay)
        dropOverlay.zone = nil
        tabBar.isHidden = true
        let height = tabBar.heightAnchor.constraint(equalToConstant: 0)
        barHeight = height
        NSLayoutConstraint.activate([
            height,
            tabBar.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            tabBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            tabBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            body.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            dropOverlay.topAnchor.constraint(equalTo: topAnchor),
            dropOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            dropOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            dropOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        tabBar.onSelect = { [weak self] id in
            guard let self, let tab = self.tab(id) else { return }
            if !self.isFocused { self.onFocusRequest?() }
            self.select(tab, takingKeyboard: true)
        }
        tabBar.onClose = { [weak self] id in
            guard let self, let tab = self.tab(id) else { return }
            self.onCloseRequest?(tab)
        }
        tabBar.onRename = { [weak self] id in
            guard let self, let tab = self.tab(id) else { return }
            self.onRenameRequest?(tab)
        }
        tabBar.menuProvider = { [weak self] id in
            guard let self, let tab = self.tab(id) else { return nil }
            return self.tabMenuProvider?(tab)
        }
        tabBar.onDrop = { [weak self] id, slot in self?.onDropTab?(id, .strip(slot)) }
        tabBar.onDropConnection = { [weak self] connection, slot in self?.onDropConnection?(connection, .strip(slot)) }
        tabBar.onDetach = { [weak self] id, point in self?.onDetachTab?(id, point) }

        registerForDraggedTypes([.sessionTab, .sidebarNode])
        updateBorder()
        showPlaceholder(true)
    }

    /// Puts the words of an empty pane in, or takes them out.
    private func showPlaceholder(_ shown: Bool) {
        guard shown != (placeholder.superview != nil) else { return }
        guard shown else {
            placeholder.removeFromSuperview()
            return
        }
        body.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor, constant: -40),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Tabs

    func tab(_ id: UUID) -> SessionTab? {
        tabs.first { $0.id == id }
    }

    func holds(_ tab: SessionTab) -> Bool {
        tabs.contains { $0 === tab }
    }

    private func keyboardIsInside(_ view: NSView) -> Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: view) == true
    }

    /// Takes a tab in, at the end of the strip or before the tab at
    /// `slot`: a new session, or one that arrives from another pane or
    /// window with its session running. It is shown unless told not to.
    func add(_ tab: SessionTab, at slot: Int? = nil, showing: Bool = true) {
        guard !holds(tab) else { return }
        let content = tab.content
        content.onTitleChange = { [weak self] _ in self?.tabsChanged() }
        content.onStateChange = { [weak self] in self?.tabsChanged() }
        content.onFocus = { [weak self] in
            guard let self, !self.isFocused else { return }
            self.onFocusRequest?()
        }
        // A clean end (sign-out, logout) takes the tab with it after a
        // moment; a failure stays visible so the message can be read.
        content.onSessionEnded = { [weak self, weak tab] clean in
            guard clean else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                MainActor.assumeIsolated {
                    guard let self, let tab, self.holds(tab) else { return }
                    self.close(tab)
                }
            }
        }
        tabs.insert(tab, at: min(max(slot ?? tabs.count, 0), tabs.count))
        // Sized by its frame (see `SessionStackView`).
        let view = content.view
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = []
        view.frame = body.bounds
        body.addSubview(view)
        body.sessions.append(view)
        if showing || selectedTab == nil {
            select(tab)
        } else {
            tabsChanged()
        }
    }

    /// Shows a tab. The keyboard goes to its session when the tab was
    /// asked for (`takingKeyboard`), and also when it was in the session
    /// that stops showing: AppKit would leave it in a view that is hidden,
    /// and keys would go on to a session nobody sees.
    func select(_ tab: SessionTab, takingKeyboard: Bool = false) {
        guard holds(tab) else { return }
        let keyboardLeft = selectedTab.map { $0 !== tab && keyboardIsInside($0.content.view) } ?? false
        selectedTab = tab
        for other in tabs {
            other.content.view.isHidden = other !== tab
        }
        if takingKeyboard || keyboardLeft { tab.content.focus() }
        tabsChanged()
    }

    /// Shows the tab after the one showing (`-1`: the one before), round
    /// the end of the strip.
    func selectNeighbor(_ delta: Int) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === selectedTab }) else { return }
        select(tabs[(index + delta + tabs.count) % tabs.count], takingKeyboard: true)
    }

    /// Puts a tab of this pane before the tab that is at `slot` now.
    func move(_ tab: SessionTab, to slot: Int) {
        guard let from = tabs.firstIndex(where: { $0 === tab }) else { return }
        var to = min(max(slot, 0), tabs.count)
        if to > from { to -= 1 }
        guard to != from else { return }
        tabs.remove(at: from)
        tabs.insert(tab, at: to)
        tabsChanged()
    }

    /// Lets a tab go without touching its session: it is on its way to
    /// another pane or window, or its session is over already. The tab
    /// beside it is shown in its place. The keyboard goes there too when it
    /// was in the session that went, or is nowhere because that is gone
    /// already and this is the pane in focus; not when the user is typing
    /// elsewhere in the window.
    func release(_ tab: SessionTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        let content = tab.content
        let hadKeyboard = keyboardIsInside(content.view) || (isFocused && window?.firstResponder === window)
        tabs.remove(at: index)
        content.view.removeFromSuperview()
        body.sessions.removeAll { $0 === content.view }
        content.onTitleChange = nil
        content.onStateChange = nil
        content.onFocus = nil
        content.onSessionEnded = nil
        if selectedTab === tab {
            selectedTab = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)]
            for other in tabs {
                other.content.view.isHidden = other !== selectedTab
            }
            if hadKeyboard { focus() }
        }
        tabsChanged()
        if tabs.isEmpty { onEmptied?() }
    }

    /// Ends a tab's session and takes the tab out.
    func close(_ tab: SessionTab) {
        guard holds(tab) else { return }
        tab.content.terminate()
        release(tab)
    }

    /// Ends every session of the pane and takes its tabs out, without a
    /// word to anybody: the pane or its window is on its way out.
    func closeAll() {
        for tab in tabs {
            let content = tab.content
            content.onTitleChange = nil
            content.onStateChange = nil
            content.onFocus = nil
            content.onSessionEnded = nil
            content.terminate()
            content.view.removeFromSuperview()
        }
        body.sessions = []
        tabs = []
        selectedTab = nil
        tabsChanged()
    }

    private func tabsChanged() {
        tabBar.update(items: tabs.map { SessionTabBar.Item(id: $0.id, title: $0.title, status: $0.status) },
                      selected: selectedTab?.id)
        let any = !tabs.isEmpty
        tabBar.isHidden = !any
        barHeight?.constant = any ? SessionTabBar.height : 0
        showPlaceholder(!any)
        onTabsChange?()
    }

    /// A name or a state changed that the strip shows.
    func refreshTabs() {
        tabsChanged()
    }

    func focus() {
        if let content {
            content.focus()
        } else {
            window?.makeFirstResponder(self)
        }
    }

    /// Whether a point of the window is over the pane's session, not its
    /// strip of tabs.
    func sessionContains(_ pointInWindow: NSPoint) -> Bool {
        body.bounds.contains(body.convert(pointInWindow, from: nil))
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        if !isFocused { onFocusRequest?() }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        if !isFocused { onFocusRequest?() }
        super.mouseDown(with: event)
    }

    private func updateBorder() {
        let color: NSColor = (isFocused && showsFocusRing)
            ? NSColor.controlAccentColor.withAlphaComponent(0.8)
            : NSColor.separatorColor.withAlphaComponent(0.6)
        layer?.borderColor = color.cgColor
        // The strip says it too, and more visibly than a line a point wide.
        tabBar.isActive = isFocused || !showsFocusRing
    }

    // MARK: Accepting drops

    /// The part of the pane the mouse is over: an edge inside a quarter of
    /// the pane's size from it, the nearest when two apply, else the middle.
    func zone(at pointInWindow: NSPoint) -> DropZone {
        let p = convert(pointInWindow, from: nil)
        let b = bounds
        guard b.width > 0, b.height > 0 else { return .center }
        let fx = p.x / b.width
        let fy = p.y / b.height // 0 at the bottom; PaneView is not flipped
        let margin: CGFloat = 0.25
        let distances: [(DropZone, CGFloat)] = [(.left, fx), (.right, 1 - fx), (.bottom, fy), (.top, 1 - fy)]
        if let nearest = distances.min(by: { $0.1 < $1.1 }), nearest.1 < margin {
            return nearest.0
        }
        return .center
    }

    /// A point of the window that lies in that part of the pane: for the
    /// checks, which have no mouse to put there.
    func point(in zone: DropZone) -> NSPoint {
        let b = bounds
        let local: NSPoint
        switch zone {
        case .center: local = NSPoint(x: b.midX, y: b.midY)
        case .left: local = NSPoint(x: b.minX + b.width * 0.1, y: b.midY)
        case .right: local = NSPoint(x: b.maxX - b.width * 0.1, y: b.midY)
        case .top: local = NSPoint(x: b.midX, y: b.maxY - b.height * 0.1)
        case .bottom: local = NSPoint(x: b.midX, y: b.minY + b.height * 0.1)
        }
        return convert(local, to: nil)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let zone = zone(at: sender.draggingLocation)
        let pasteboard = sender.draggingPasteboard
        let taken: Bool
        if let id = pasteboard.draggedSessionTab {
            taken = canDropTab?(id, .zone(zone)) == true
        } else {
            taken = pasteboard.draggedConnection != nil
        }
        dropOverlay.zone = taken ? zone : nil
        return taken ? .move : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropOverlay.zone = nil
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        dropOverlay.zone = nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropOverlay.zone = nil
        let zone = zone(at: sender.draggingLocation)
        let pasteboard = sender.draggingPasteboard
        if let id = pasteboard.draggedSessionTab {
            guard canDropTab?(id, .zone(zone)) == true else { return false }
            onDropTab?(id, .zone(zone))
            return true
        }
        if let connection = pasteboard.draggedConnection {
            onDropConnection?(connection, .zone(zone))
            return true
        }
        return false
    }
}
