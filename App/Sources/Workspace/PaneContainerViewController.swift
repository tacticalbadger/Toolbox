import AppKit

/// An NSSplitView that lays its children out by stored fractions and
/// reports the fractions back when the user drags a divider.
final class PaneSplitView: NSSplitView {
    /// Indices from the root of the layout tree to this split.
    var path: [Int] = []
    var ratios: [CGFloat] = []
    var onRatiosChanged: (([Int], [CGFloat]) -> Void)?
    private var applied = false
    private var applying = false
    // A split view must not be its own delegate: AppKit's sidebar support
    // forwards respondsToSelector: to the delegate and recurses forever.
    private let resizeObserver = ResizeObserver()

    private final class ResizeObserver: NSObject, NSSplitViewDelegate {
        weak var owner: PaneSplitView?
        func splitViewDidResizeSubviews(_ notification: Notification) {
            owner?.handleResize()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        resizeObserver.owner = self
        delegate = resizeObserver
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        if !applied { apply() }
    }

    private func apply() {
        let count = arrangedSubviews.count
        let total = isVertical ? bounds.width : bounds.height
        guard total > 0, count > 1, ratios.count == count else { return }
        applied = true
        applying = true
        defer { applying = false }
        let usable = total - dividerThickness * CGFloat(count - 1)
        func settled() -> Bool {
            let sizes = arrangedSubviews.map { isVertical ? $0.frame.width : $0.frame.height }
            return zip(sizes, ratios).allSatisfy { abs($0 - usable * $1) <= 1.5 }
        }
        // As a rule there is nothing to do: the layout gives every pane
        // its size before it is put in here (see `build`), and a split
        // view starts out from the sizes its views come with. This is for
        // the times it had no size to go by yet. Moving one divider can
        // move the ones before it, so the places are set until they hold.
        for _ in 0 ..< 4 where !settled() {
            var position: CGFloat = 0
            for index in 0 ..< count - 1 {
                position += usable * ratios[index]
                setPosition(position + dividerThickness * CGFloat(index), ofDividerAt: index)
            }
        }
    }

    private func handleResize() {
        guard applied, !applying, arrangedSubviews.count > 1 else { return }
        let sizes = arrangedSubviews.map { isVertical ? $0.frame.width : $0.frame.height }
        let total = sizes.reduce(0, +)
        guard total > 0 else { return }
        let fractions = sizes.map { $0 / total }
        let changed = zip(fractions, ratios).contains { abs($0 - $1) > 0.002 }
        if changed || fractions.count != ratios.count {
            ratios = fractions
            onRatiosChanged?(path, fractions)
        }
    }
}

/// Owns a workspace's layout: the tree of panes and the views that render
/// it. Every pane has tabs of its own (see `PaneView`); this is where a
/// tab that is dropped somewhere gets to where it was dropped.
final class PaneContainerViewController: NSViewController {
    private(set) var tree: PaneTree
    private var panes: [UUID: PaneView] = [:]
    private(set) var focusedID: UUID
    var onLayoutChange: (() -> Void)?
    /// Opens a connection as a tab of a pane chosen by a drop.
    var onOpenConnection: ((Connection, PaneView) -> Void)?
    /// Builds the menu of a tab: what a right-click on it brings up, and
    /// one anywhere in its session once that is over.
    var tabMenuProvider: ((PaneView, SessionTab) -> NSMenu?)?
    /// A tab's × was pressed.
    var onCloseTabRequest: ((PaneView, SessionTab) -> Void)?
    var onRenameTabRequest: ((SessionTab) -> Void)?
    /// A tab was dragged out of every workspace window.
    var onDetachTab: ((UUID, NSPoint) -> Void)?
    /// A tab came, went, was shown or moved, or a session changed its
    /// title or started or stopped running.
    var onContentChange: (() -> Void)?
    /// The last tab of the workspace's only pane was closed or moved away:
    /// nothing is left in it.
    var onEmptied: (() -> Void)?
    /// Finds a tab wherever it is, in this workspace or another: a tab can
    /// be dragged from one window into another.
    var tabFinder: ((UUID) -> (PaneContainerViewController, PaneView, SessionTab)?)?
    private var clickMonitor: Any?

    init() {
        let id = UUID()
        tree = .leaf(id)
        focusedID = id
        super.init(nibName: nil, bundle: nil)
        panes[id] = makePane(id)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        rebuild()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Clicking anywhere in a pane makes it the active one. SwiftTerm's
        // view takes first responder itself; this just keeps our bookkeeping
        // in step without subclassing it.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            // A right-click in a session that is over is for its tab's
            // menu, wherever in the session it lands: nothing is left in
            // there for it to mean.
            guard let (pane, menu) = self.clicked(event) else { return event }
            // Once this click is done with: the menu runs a loop of its own.
            DispatchQueue.main.async {
                NSMenu.popUpContextMenu(menu, with: event, for: pane)
            }
            return nil
        }
    }

    deinit {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
        }
    }

    /// Whether this layout is in a window and showing there: only then has
    /// it anything to do with the mouse and the keyboard.
    var isShowing: Bool {
        isViewLoaded && view.window != nil && !view.isHiddenOrHasHiddenAncestor
    }

    private func noteClick(_ event: NSEvent) {
        guard isShowing, let window = view.window, event.window === window else { return }
        for (id, pane) in panes where id != focusedID {
            let point = pane.convert(event.locationInWindow, from: nil)
            if pane.bounds.contains(point) {
                setFocus(id, makeFirstResponder: false)
                return
            }
        }
    }

    /// Takes note of a click, and for a right-click in a session that is
    /// over and can be connected again returns its pane and the menu to
    /// show in place of passing the click on. The pane is the focused one
    /// by then. A right-click on the strip of tabs is the strip's own.
    func clicked(_ event: NSEvent) -> (PaneView, NSMenu)? {
        noteClick(event)
        guard isShowing, event.type == .rightMouseDown, let window = view.window, event.window === window,
              window.attachedSheet == nil else { return nil }
        let pane = focusedPane
        guard let tab = pane.selectedTab, tab.content.awaitsReconnect,
              pane.sessionContains(event.locationInWindow),
              let menu = tabMenuProvider?(pane, tab) else { return nil }
        return (pane, menu)
    }

    var paneCount: Int { tree.leaves.count }

    /// The focused pane. Focus is repaired if it points at a pane that is
    /// gone; the tree always has at least one leaf and every leaf has a view.
    var focusedPane: PaneView {
        if let pane = panes[focusedID] { return pane }
        let fallback = tree.leaves.first ?? panes.keys.first!
        focusedID = fallback
        return panes[fallback]!
    }

    /// The panes, in the order of the layout.
    var panesInOrder: [PaneView] {
        tree.leaves.compactMap { panes[$0] }
    }

    /// Every tab of every pane, in the order of the layout.
    var tabs: [SessionTab] {
        panesInOrder.flatMap(\.tabs)
    }

    /// Every session of every pane, showing or not.
    var contents: [PaneContent] {
        tabs.map(\.content)
    }

    var liveSessionCount: Int {
        contents.filter { $0.isLive }.count
    }

    /// Sessions that closing the workspace would interrupt (an idle local
    /// shell is live, but nothing is lost by closing it).
    var sessionsToWarnAbout: Int {
        contents.filter { $0.closeWarning != nil }.count
    }

    /// Whether a pane is one of this layout's.
    func owns(_ pane: PaneView) -> Bool {
        panes[pane.id] === pane
    }

    /// The pane a tab is in.
    func pane(holding tab: SessionTab) -> PaneView? {
        panesInOrder.first { $0.holds(tab) }
    }

    @discardableResult
    func split(_ axis: SplitAxis) -> PaneView {
        insertPane(relativeTo: focusedID, side: axis == .horizontal ? .right : .bottom)
    }

    /// Adds an empty pane on `side` of `target` and focuses it.
    @discardableResult
    func insertPane(relativeTo target: UUID, side: PaneTree.Side) -> PaneView {
        let id = UUID()
        let pane = makePane(id)
        panes[id] = pane
        tree = tree.inserting(id, relativeTo: target, side: side)
        rebuild()
        setFocus(id, makeFirstResponder: true)
        return pane
    }

    /// Whether the keyboard is this layout's to place: it is in one of its
    /// panes, or nowhere (what it was in is gone). Not while the user is
    /// typing elsewhere in the window, as in the sidebar's filter: a
    /// session that ends by itself in that moment must not take the
    /// keyboard along, least of all into another session.
    private var keyboardIsOurs: Bool {
        guard isViewLoaded, let window = view.window else { return false }
        guard let responder = window.firstResponder as? NSView else { return true }
        return responder.isDescendant(of: view)
    }

    /// Closes a pane with every session in it. The last remaining pane is
    /// emptied, not removed, and the workspace is told that nothing is
    /// left in it.
    func closePane(_ id: UUID) {
        guard let pane = panes[id] else { return }
        let hadSessions = !pane.tabs.isEmpty
        let takingKeyboard = keyboardIsOurs
        pane.closeAll()
        if !remove(pane, takingKeyboard: takingKeyboard), hadSessions { onEmptied?() }
    }

    /// A pane's last tab was closed or moved away. A pane with nothing in
    /// it has no reason to stay beside others; the only pane does, as the
    /// place the next session goes. (An empty pane the user split off is
    /// another matter: it never had a tab to lose.)
    private func paneEmptied(_ pane: PaneView) {
        // Not from inside the click or the drop that emptied it, and only
        // if it is still empty by then.
        DispatchQueue.main.async { [weak self, weak pane] in
            guard let self, let pane, self.owns(pane), pane.tabs.isEmpty else { return }
            if !self.remove(pane, takingKeyboard: self.keyboardIsOurs) { self.onEmptied?() }
        }
    }

    /// Takes a pane out of the layout, unless it is the only one. Returns
    /// whether it was removed. The keyboard goes to the pane that is left
    /// with the focus only if it was this layout's to place before.
    @discardableResult
    private func remove(_ pane: PaneView, takingKeyboard: Bool) -> Bool {
        let id = pane.id
        guard tree.leaves.count > 1 else {
            setFocus(id, makeFirstResponder: takingKeyboard)
            return false
        }
        let order = tree.leaves
        let index = order.firstIndex(of: id) ?? 0
        tree = tree.removing(id) ?? .leaf(id)
        let remaining = tree.leaves
        // Decide where focus goes before the pane disappears: rebuild()
        // notifies the window, which validates its toolbar and asks for the
        // focused pane, so focus must never point at a removed pane.
        let next = focusedID == id ? remaining[min(index, remaining.count - 1)] : focusedID
        let focusMoved = next != focusedID
        focusedID = next
        panes[id] = nil
        pane.removeFromSuperview()
        rebuild()
        setFocus(next, makeFirstResponder: focusMoved && takingKeyboard)
        return true
    }

    func focusNeighbor(_ delta: Int) {
        let order = tree.leaves
        guard let index = order.firstIndex(of: focusedID), order.count > 1 else { return }
        setFocus(order[(index + delta + order.count) % order.count], makeFirstResponder: true)
    }

    func setFocus(_ id: UUID, makeFirstResponder: Bool) {
        guard let pane = panes[id] else { return }
        focusedID = id
        for (paneID, view) in panes {
            view.isFocused = paneID == id
        }
        if makeFirstResponder, isShowing {
            pane.focus()
        }
        onLayoutChange?()
    }

    /// Ends every session of every pane: the window is closing.
    func terminateAll() {
        panes.values.forEach { $0.closeAll() }
    }

    // MARK: Drops

    private func locate(_ id: UUID) -> (PaneContainerViewController, PaneView, SessionTab)? {
        for pane in panesInOrder {
            if let tab = pane.tab(id) { return (self, pane, tab) }
        }
        return tabFinder?(id)
    }

    /// Whether a tab let go on that part of a pane would be taken. A strip
    /// always takes one. The middle of a pane takes a tab of another pane.
    /// An edge takes any tab but the pane's only one: there would be
    /// nothing left beside the new pane.
    func canDrop(_ id: UUID, on target: PaneView, _ drop: PaneDrop) -> Bool {
        guard owns(target), let (_, source, _) = locate(id) else { return false }
        switch drop {
        case .strip: return true
        case .zone(.center): return source !== target
        case .zone: return !(source === target && target.tabs.count == 1)
        }
    }

    /// Puts a tab where it was dropped, its session running throughout: at
    /// that place of a pane's strip, into a pane (its middle), or into a
    /// new pane at that edge of one. This is all that dragging a tab ends
    /// in, and what the menu's ways of moving a tab call too.
    @discardableResult
    func drop(_ id: UUID, on target: PaneView, _ drop: PaneDrop) -> Bool {
        guard canDrop(id, on: target, drop), let (owner, source, tab) = locate(id) else { return false }
        let destination: PaneView
        switch drop {
        case .strip(let slot):
            if source === target {
                target.move(tab, to: slot)
                target.select(tab)
            } else {
                source.release(tab)
                target.add(tab, at: slot)
            }
            destination = target
        case .zone(let zone):
            if let side = zone.side {
                destination = insertPane(relativeTo: target.id, side: side)
            } else {
                destination = target
            }
            source.release(tab)
            destination.add(tab)
        }
        setFocus(destination.id, makeFirstResponder: true)
        // A tab that came from another window is followed there.
        if owner !== self { view.window?.makeKeyAndOrderFront(nil) }
        return true
    }

    /// A sidebar connection dropped on a pane: a tab of that pane, or of a
    /// new pane at the edge it was dropped on.
    private func dropConnection(_ connection: Connection, on target: PaneView, _ drop: PaneDrop) {
        var pane = target
        if case .zone(let zone) = drop, let side = zone.side {
            pane = insertPane(relativeTo: target.id, side: side)
        }
        onOpenConnection?(connection, pane)
    }

    // MARK: Building

    private func makePane(_ id: UUID) -> PaneView {
        let pane = PaneView(id: id)
        pane.onFocusRequest = { [weak self] in self?.setFocus(id, makeFirstResponder: false) }
        pane.onTabsChange = { [weak self] in self?.onContentChange?() }
        pane.onEmptied = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.paneEmptied(pane)
        }
        pane.onCloseRequest = { [weak self, weak pane] tab in
            guard let self, let pane else { return }
            self.onCloseTabRequest?(pane, tab)
        }
        pane.onRenameRequest = { [weak self] tab in self?.onRenameTabRequest?(tab) }
        pane.tabMenuProvider = { [weak self, weak pane] tab in
            guard let self, let pane else { return nil }
            return self.tabMenuProvider?(pane, tab)
        }
        pane.canDropTab = { [weak self, weak pane] tab, drop in
            guard let self, let pane else { return false }
            return self.canDrop(tab, on: pane, drop)
        }
        pane.onDropTab = { [weak self, weak pane] tab, drop in
            guard let self, let pane else { return }
            self.drop(tab, on: pane, drop)
        }
        pane.onDropConnection = { [weak self, weak pane] connection, drop in
            guard let self, let pane else { return }
            self.dropConnection(connection, on: pane, drop)
        }
        pane.onDetachTab = { [weak self] tab, point in self?.onDetachTab?(tab, point) }
        return pane
    }

    private func rebuild() {
        // Every pane is taken out and put back, the one with the keyboard
        // among them, and a view that leaves its window loses the
        // keyboard: it gets it back once it is in again. Without this,
        // a pane that went away somewhere else in the layout (its last
        // tab dragged off, a session that ended) left the session being
        // typed into without the keyboard.
        let window = view.window
        let keyboard = (window?.firstResponder as? NSView).flatMap { $0.isDescendant(of: view) ? $0 : nil }
        view.subviews.forEach { $0.removeFromSuperview() }
        let root = build(tree, path: [], size: view.bounds.size)
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        if let keyboard, keyboard.window === window, window?.firstResponder !== keyboard {
            window?.makeFirstResponder(keyboard)
        }
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: view.topAnchor),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let multiple = tree.leaves.count > 1
        panes.values.forEach { $0.showsFocusRing = multiple }
        onLayoutChange?()
    }

    /// The views for a part of the tree, each already of the size it is to
    /// have (`size`: the room this part gets; nothing while the layout has
    /// no size itself). A split view starts out from the sizes its views
    /// come with, and that is the one dependable way to say how its room
    /// is shared. Putting the dividers in place afterwards is not: with a
    /// new pane that comes in without a size, the split view scales the
    /// others to make room, and setting one divider moves another (four
    /// panes that were to be quarters came out 526, 2, 264 and 264 points
    /// wide, whatever the order the dividers were set in).
    private func build(_ node: PaneTree, path: [Int], size: NSSize) -> NSView {
        let sized = size.width > 0 && size.height > 0
        switch node {
        case .leaf(let id):
            let pane = panes[id]!
            pane.removeFromSuperview()
            pane.translatesAutoresizingMaskIntoConstraints = true
            if sized { pane.setFrameSize(size) }
            return pane
        case .split(let axis, let children, let ratios):
            let split = PaneSplitView()
            split.isVertical = axis == .horizontal
            split.dividerStyle = .thin
            if sized { split.setFrameSize(size) }
            split.path = path
            split.ratios = ratios
            split.onRatiosChanged = { [weak self] path, fractions in
                guard let self else { return }
                self.tree = self.tree.withRatios(fractions, atPath: path)
            }
            let along = axis == .horizontal ? size.width : size.height
            let usable = max(along - split.dividerThickness * CGFloat(children.count - 1), 0)
            for (index, child) in children.enumerated() {
                let share = sized && index < ratios.count ? (usable * ratios[index]).rounded() : 0
                let room = axis == .horizontal ? NSSize(width: share, height: size.height)
                    : NSSize(width: size.width, height: share)
                split.addArrangedSubview(build(child, path: path + [index], size: room))
            }
            return split
        }
    }
}
