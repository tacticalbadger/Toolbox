import AppKit

extension NSPasteboard.PasteboardType {
    static let sessionTab = NSPasteboard.PasteboardType("com.dobbs.toolbox.session-tab")
}

extension NSPasteboard {
    /// The tab that is being dragged, if one is.
    var draggedSessionTab: UUID? {
        string(forType: .sessionTab).flatMap(UUID.init(uuidString:))
    }

    /// The connection that is being dragged out of the sidebar, if one is.
    @MainActor var draggedConnection: Connection? {
        let nodes = pasteboardItems?.compactMap { $0.string(forType: .sidebarNode) } ?? []
        for node in nodes {
            for prefix in ["conn:", "all-conn:"] where node.hasPrefix(prefix) {
                let id = String(node.dropFirst(prefix.count))
                if let connection = AppModel.shared.connections.first(where: { $0.id == id }) { return connection }
            }
        }
        return nil
    }
}

/// A session as a tab of a pane: the session, and the name the user gave
/// the tab if they gave it one.
@MainActor
final class SessionTab {
    let id = UUID()
    let content: PaneContent
    /// Without one the tab is named after its session.
    var customName: String?

    init(_ content: PaneContent) {
        self.content = content
    }

    var title: String {
        customName ?? content.tabTitle
    }

    /// What the dot on the tab says, which matters most for a tab that is
    /// not showing: running, over and to be reconnected, or neither (on
    /// its way up).
    enum Status: Equatable {
        case running, waiting, over
    }

    var status: Status {
        content.isLive ? .running : (content.awaitsReconnect ? .over : .waiting)
    }
}

/// Where on a pane something is dropped: on its strip of tabs, to sit
/// before the tab at that place, or on the pane itself, at an edge or in
/// the middle.
enum PaneDrop: Equatable {
    case strip(Int)
    case zone(DropZone)
}

/// The strip of tabs above a pane's sessions, and the only handle a
/// session has: its tab is clicked to show it, closed by its × or the
/// middle mouse button, renamed by a double-click, and dragged along the
/// strip, onto another pane's strip, onto a pane (an edge makes a new pane
/// there, the middle joins that pane) or out of the window to be a window
/// of its own.
final class SessionTabBar: NSView, NSDraggingSource {
    struct Item: Equatable {
        let id: UUID
        var title: String
        var status: SessionTab.Status
    }

    static let height: CGFloat = 30
    private static let narrowest: CGFloat = 120
    private static let widest: CGFloat = 220
    private static let buttonWidth: CGFloat = 28

    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onRename: ((UUID) -> Void)?
    var menuProvider: ((UUID) -> NSMenu?)?
    /// A tab, this strip's or another's, was dropped on the strip, to sit
    /// before the tab that is at that place now.
    var onDrop: ((UUID, Int) -> Void)?
    /// A connection from the sidebar was dropped on the strip.
    var onDropConnection: ((Connection, Int) -> Void)?
    /// A tab of this strip was dragged away and let go outside every
    /// workspace window, at that point of the screen.
    var onDetach: ((UUID, NSPoint) -> Void)?

    private(set) var items: [Item] = []
    private(set) var selectedID: UUID?
    /// Whether this is the strip of the pane that has the focus, where the
    /// next session opens and the keyboard's shortcuts apply. The tab
    /// showing there is marked more strongly than the one showing in any
    /// other pane.
    var isActive = true {
        didSet {
            guard isActive != oldValue else { return }
            views.values.forEach { $0.inActivePane = isActive }
        }
    }
    private var views: [UUID: TabItemView] = [:]
    private let scroll = NSScrollView()
    private let strip = NSView()
    private let moreButton = NSButton()
    private let marker = NSView()
    private var tabWidth: CGFloat = SessionTabBar.widest
    private var revealsSelection = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.documentView = strip
        addSubview(scroll)

        // Only while there are more tabs than fit.
        moreButton.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "All Tabs")
        moreButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        moreButton.isBordered = false
        moreButton.contentTintColor = .secondaryLabelColor
        moreButton.toolTip = "All Tabs"
        moreButton.target = self
        moreButton.action = #selector(showAllTabs(_:))
        moreButton.isHidden = true
        addSubview(moreButton)

        marker.wantsLayer = true
        marker.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        marker.layer?.cornerRadius = 1
        marker.isHidden = true
        addSubview(marker)

        registerForDraggedTypes([.sessionTab, .sidebarNode])
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Sessions")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Takes the tabs as they are now. Views of tabs that stay are kept: a
    /// tab is shown by the press of the mouse that may go on to drag it.
    func update(items newItems: [Item], selected: UUID?) {
        guard newItems != items || selected != selectedID else { return }
        if selected != selectedID || newItems.count != items.count { revealsSelection = true }
        let ids = Set(newItems.map(\.id))
        for (id, view) in views where !ids.contains(id) {
            view.removeFromSuperview()
            views[id] = nil
        }
        for item in newItems {
            let view: TabItemView
            if let existing = views[item.id] {
                view = existing
            } else {
                view = TabItemView(item: item, bar: self)
                view.inActivePane = isActive
                strip.addSubview(view)
                views[item.id] = view
            }
            view.item = item
            view.isSelected = item.id == selected
        }
        items = newItems
        selectedID = selected
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let button = Self.buttonWidth
        var room = bounds.width
        let count = CGFloat(max(items.count, 1))
        let crowded = count * Self.narrowest > room
        moreButton.isHidden = !crowded
        if crowded { room = max(room - button, 0) }
        tabWidth = min(Self.widest, max(Self.narrowest, (room / count).rounded(.down)))
        scroll.frame = NSRect(x: 0, y: 0, width: room, height: bounds.height)
        strip.frame = NSRect(x: 0, y: 0, width: max(room, tabWidth * count), height: bounds.height)
        for (index, item) in items.enumerated() {
            views[item.id]?.frame = NSRect(x: CGFloat(index) * tabWidth, y: 0, width: tabWidth, height: bounds.height)
        }
        moreButton.frame = NSRect(x: room, y: 0, width: button, height: bounds.height)
        if revealsSelection, let selectedID, let view = views[selectedID] {
            revealsSelection = false
            strip.scrollToVisible(view.frame)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    @objc private func showAllTabs(_ sender: NSButton) {
        let menu = NSMenu()
        for item in items {
            let entry = NSMenuItem(title: item.title, action: #selector(pickedFromAllTabs(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = item.id
            entry.state = item.id == selectedID ? .on : .off
            menu.addItem(entry)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
    }

    @objc private func pickedFromAllTabs(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onSelect?(id)
    }

    // MARK: Dragging a tab away

    fileprivate func beginDrag(of view: TabItemView, with event: NSEvent) {
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(view.item.id.uuidString, forType: .sessionTab)
        let dragItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        dragItem.setDraggingFrame(view.bounds, contents: view.picture())
        let session = view.beginDraggingSession(with: [dragItem], event: event, source: self)
        // Let go outside every window, the tab becomes a window where it
        // is; it does not fly back to the strip first.
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard operation == [], let id = session.draggingPasteboard.draggedSessionTab else { return }
        tabLetGo(id, at: screenPoint)
    }

    /// A dragged tab was let go where nothing took it. Outside every
    /// workspace window that makes it a window of its own. Over one,
    /// nothing was meant: there a tab is dropped on a strip or on a pane,
    /// and a drop that those refuse is not a wish for another window.
    func tabLetGo(_ id: UUID, at screenPoint: NSPoint) {
        let overWorkspace = NSApp.windows.contains {
            $0.isVisible && $0.windowController is WorkspaceWindowController && $0.frame.contains(screenPoint)
        }
        if !overWorkspace { onDetach?(id, screenPoint) }
    }

    /// A point of the window just past the last tab, where a drop means
    /// "at the end": for the checks, which have no mouse to put there.
    var pointAtEnd: NSPoint {
        let x = min(CGFloat(items.count) * tabWidth + 6, max(scroll.frame.maxX - 6, 0))
        return convert(NSPoint(x: x, y: bounds.midY), to: nil)
    }

    // MARK: Taking what is dropped on the strip

    /// The place among the tabs that a drop at the mouse would mean: before
    /// the tab whose left half it is over, after the last one otherwise.
    private func slot(_ sender: NSDraggingInfo) -> Int {
        let x = strip.convert(sender.draggingLocation, from: nil).x
        return min(items.count, max(0, Int((x / max(tabWidth, 1)).rounded())))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pasteboard = sender.draggingPasteboard
        guard pasteboard.draggedSessionTab != nil || pasteboard.draggedConnection != nil else {
            marker.isHidden = true
            return []
        }
        let x = convert(NSPoint(x: CGFloat(slot(sender)) * tabWidth, y: 0), from: strip).x
        marker.frame = NSRect(x: min(max(x - 1, 0), max(scroll.frame.maxX - 2, 0)), y: 4, width: 2, height: bounds.height - 8)
        marker.isHidden = false
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        marker.isHidden = true
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        marker.isHidden = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        marker.isHidden = true
        let pasteboard = sender.draggingPasteboard
        if let id = pasteboard.draggedSessionTab {
            onDrop?(id, slot(sender))
            return true
        }
        if let connection = pasteboard.draggedConnection {
            onDropConnection?(connection, slot(sender))
            return true
        }
        return false
    }
}

/// One tab of the strip: a dot for how its session is, its name, and a ×
/// while the mouse is over it or it is the one showing.
private final class TabItemView: NSView {
    var item: SessionTabBar.Item {
        didSet { if item != oldValue { refresh() } }
    }
    var isSelected = false {
        didSet { if isSelected != oldValue { refresh() } }
    }
    var inActivePane = true {
        didSet { if inActivePane != oldValue { refresh() } }
    }
    private weak var bar: SessionTabBar?
    private let label = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    /// The name ends before the × while there is one, and at the tab's
    /// edge otherwise: a narrow tab has little room for a name as it is.
    private var labelBeforeClose: NSLayoutConstraint?
    private var labelToEdge: NSLayoutConstraint?
    private var hovering = false {
        didSet { if hovering != oldValue { refresh() } }
    }
    private var downPoint: NSPoint?
    private var trackingArea: NSTrackingArea?

    init(item: SessionTabBar.Item, bar: SessionTabBar) {
        self.item = item
        self.bar = bar
        super.init(frame: .zero)

        label.font = NSFont.systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)

        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")
        closeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        closeButton.isBordered = false
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = "Close tab"
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)

        labelBeforeClose = label.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -4)
        labelToEdge = label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 25),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilitySubrole(NSAccessibility.Subrole(rawValue: "AXTabButton"))
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var dotColor: NSColor {
        switch item.status {
        case .running: return .systemGreen
        case .waiting: return .systemGray
        case .over: return .systemOrange
        }
    }

    private func refresh() {
        label.stringValue = item.title
        label.textColor = isSelected && inActivePane ? .labelColor : .secondaryLabelColor
        let closable = isSelected || hovering
        closeButton.isHidden = !closable
        labelToEdge?.isActive = !closable
        labelBeforeClose?.isActive = closable
        toolTip = item.title
        setAccessibilityLabel(item.title)
        setAccessibilityValue(isSelected)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = bounds.insetBy(dx: 2, dy: 3)
        if isSelected || hovering {
            NSColor.labelColor.withAlphaComponent(isSelected ? (inActivePane ? 0.15 : 0.07) : 0.06).setFill()
            NSBezierPath(roundedRect: shape, xRadius: 6, yRadius: 6).fill()
        }
        if isSelected && inActivePane {
            // The tab the keyboard's shortcuts are about.
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: shape.minX + 8, y: shape.minY, width: shape.width - 16, height: 2),
                         xRadius: 1, yRadius: 1).fill()
        }
        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: shape.minX + 9, y: bounds.midY - 3.5, width: 7, height: 7)).fill()
    }

    /// The tab as it looks, for the picture that follows the mouse.
    func picture() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// Everything but the × is the tab: its name does not take the mouse.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === closeButton || hit.isDescendant(of: closeButton) ? hit : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let id = item.id
        if event.clickCount == 2 {
            downPoint = nil
            // Once the click is done with: the question runs a loop of its
            // own.
            DispatchQueue.main.async { [weak bar] in bar?.onRename?(id) }
            return
        }
        downPoint = event.locationInWindow
        bar?.onSelect?(id)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 5 else { return }
        downPoint = nil
        bar?.beginDrag(of: self, with: event)
    }

    override func mouseUp(with event: NSEvent) {
        downPoint = nil
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            bar?.onClose?(item.id)
        } else {
            super.otherMouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        bar?.menuProvider?(item.id)
    }

    override func accessibilityPerformPress() -> Bool {
        bar?.onSelect?(item.id)
        return true
    }

    @objc private func closePressed() {
        bar?.onClose?(item.id)
    }
}
