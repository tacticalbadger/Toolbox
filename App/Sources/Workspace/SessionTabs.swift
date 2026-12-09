import AppKit

extension NSPasteboard.PasteboardType {
    static let sessionTab = NSPasteboard.PasteboardType("com.dobbs.toolbox.session-tab")
}

/// One tab of a workspace: a layout of panes, as a rule with a single
/// session in it. Sessions get side by side inside a tab when the user
/// splits it.
@MainActor
final class SessionTab {
    let id = UUID()
    let paneVC = PaneContainerViewController()
    /// The name the user gave the tab. Without one it is named after the
    /// sessions in it.
    var customName: String?

    static let blankTitle = "New Tab"

    var title: String {
        customName ?? Self.title(for: paneVC.contents.map(\.tabTitle)) ?? Self.blankTitle
    }

    /// "web01", "web01, db02", "web01, db02 + 3".
    static func title(for sessions: [String]) -> String? {
        guard !sessions.isEmpty else { return nil }
        let shown = sessions.prefix(2).joined(separator: ", ")
        return sessions.count > 2 ? "\(shown) + \(sessions.count - 2)" : shown
    }

    /// Nothing in it and nothing split off: where the next session goes.
    var isBlank: Bool {
        paneVC.contents.isEmpty && paneVC.paneCount == 1
    }

    /// What the dot on the tab says about the sessions in it, which matters
    /// most for a tab that is not showing: all running, one of them over
    /// and to be reconnected, or neither (on its way up).
    enum Status: Equatable {
        case blank, running, waiting, over
    }

    var status: Status {
        let sessions = paneVC.contents
        if sessions.isEmpty { return .blank }
        if sessions.contains(where: { $0.awaitsReconnect }) { return .over }
        return sessions.allSatisfy { $0.isLive } ? .running : .waiting
    }
}

/// The strip of tabs above a workspace's sessions. A tab is shown by a
/// click, closed by its × or the middle mouse button, renamed by a
/// double-click, moved along the strip or into another workspace's by
/// dragging, and made a window of its own by dragging it out.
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
    var onNewTab: (() -> Void)?
    var menuProvider: ((UUID) -> NSMenu?)?
    /// A tab, this strip's or another workspace's, was dropped on the
    /// strip, to sit before the tab that is at that place now.
    var onDrop: ((UUID, Int) -> Void)?
    /// A tab of this strip was dragged away and let go where nothing takes
    /// tabs, at that point of the screen.
    var onDetach: ((UUID, NSPoint) -> Void)?

    private(set) var items: [Item] = []
    private(set) var selectedID: UUID?
    private var views: [UUID: TabItemView] = [:]
    private let scroll = NSScrollView()
    private let strip = NSView()
    private let addButton = NSButton()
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

        configure(addButton, symbol: "plus", label: "New Tab", action: #selector(newTabPressed))
        // Only while there are more tabs than fit.
        configure(moreButton, symbol: "chevron.down", label: "All Tabs", action: #selector(showAllTabs(_:)))
        moreButton.isHidden = true

        marker.wantsLayer = true
        marker.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        marker.layer?.cornerRadius = 1
        marker.isHidden = true
        addSubview(marker)

        registerForDraggedTypes([.sessionTab])
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Sessions")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func configure(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = label
        button.target = self
        button.action = action
        addSubview(button)
    }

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
        var room = max(bounds.width - button - 4, 0)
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
        addButton.frame = NSRect(x: bounds.width - button - 2, y: 0, width: button, height: bounds.height)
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

    @objc private func newTabPressed() {
        onNewTab?()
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
        // Let go over nothing, the tab becomes a window where it is; it
        // does not fly back to the strip first.
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // Nothing took the tab. Let go on the strip it came from, or just
        // off it, nothing was meant either.
        guard operation == [], let window,
              let text = session.draggingPasteboard.string(forType: .sessionTab), let id = UUID(uuidString: text) else { return }
        let home = window.convertToScreen(convert(bounds, to: nil)).insetBy(dx: 0, dy: -14)
        if home.contains(screenPoint) { return }
        onDetach?(id, screenPoint)
    }

    // MARK: Taking a tab that is dropped

    private func draggedTab(_ sender: NSDraggingInfo) -> UUID? {
        sender.draggingPasteboard.string(forType: .sessionTab).flatMap(UUID.init(uuidString:))
    }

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
        guard draggedTab(sender) != nil else {
            marker.isHidden = true
            return []
        }
        let x = convert(NSPoint(x: CGFloat(slot(sender)) * tabWidth, y: 0), from: strip).x
        marker.frame = NSRect(x: min(max(x - 1, 0), scroll.frame.maxX - 2), y: 4, width: 2, height: bounds.height - 8)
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
        guard let id = draggedTab(sender) else { return false }
        onDrop?(id, slot(sender))
        return true
    }
}

/// One tab of the strip: a dot for how its sessions are, its name, and a ×
/// while the mouse is over it or it is the one showing.
private final class TabItemView: NSView {
    var item: SessionTabBar.Item {
        didSet { if item != oldValue { refresh() } }
    }
    var isSelected = false {
        didSet { if isSelected != oldValue { refresh() } }
    }
    private weak var bar: SessionTabBar?
    private let label = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private var labelLeading: NSLayoutConstraint?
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

        let leading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12)
        labelLeading = leading
        labelBeforeClose = label.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -4)
        labelToEdge = label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10)
        NSLayoutConstraint.activate([
            leading,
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

    private var dotColor: NSColor? {
        switch item.status {
        case .blank: return nil
        case .running: return .systemGreen
        case .waiting: return .systemGray
        case .over: return .systemOrange
        }
    }

    private func refresh() {
        label.stringValue = item.title
        label.textColor = isSelected ? .labelColor : .secondaryLabelColor
        labelLeading?.constant = dotColor == nil ? 12 : 25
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
            NSColor.labelColor.withAlphaComponent(isSelected ? 0.13 : 0.06).setFill()
            NSBezierPath(roundedRect: shape, xRadius: 6, yRadius: 6).fill()
        }
        if let dotColor {
            dotColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: shape.minX + 9, y: bounds.midY - 3.5, width: 7, height: 7)).fill()
        }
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

/// The view a workspace's sessions are in. A tab dragged here from another
/// workspace joins this one; that is also how a tab gets into a window
/// that shows its sessions only, which has no strip to drop it on.
private final class SessionAreaView: NSView {
    weak var owner: SessionAreaViewController?
    let overlay = DropOverlayView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.sessionTab])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func tabToTake(_ sender: NSDraggingInfo) -> UUID? {
        guard let id = sender.draggingPasteboard.string(forType: .sessionTab).flatMap(UUID.init(uuidString:)),
              owner?.acceptsTab?(id) == true else { return nil }
        return id
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard tabToTake(sender) != nil else {
            overlay.zone = nil
            return []
        }
        overlay.zone = .center
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        overlay.zone = nil
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        overlay.zone = nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        overlay.zone = nil
        guard let id = tabToTake(sender) else { return false }
        owner?.onDropTab?(id)
        return true
    }
}

/// The part of a workspace beside the sidebar: the strip of tabs and, under
/// it, the layout of the tab that is showing. The layouts of the other tabs
/// lie in the same place, hidden. They stay in the window so that their
/// sessions keep the size, the screen and the window they are drawn for,
/// as a tab of a window that is not in front does.
final class SessionAreaViewController: NSViewController {
    let tabBar = SessionTabBar()
    private let content = NSView()
    private var barHeight: NSLayoutConstraint?
    /// Whether a tab dragged over the sessions would be taken: one of
    /// another workspace.
    var acceptsTab: ((UUID) -> Bool)?
    var onDropTab: ((UUID) -> Void)?

    /// Not for a window that shows a single tab's sessions only.
    var showsTabBar = true {
        didSet {
            guard showsTabBar != oldValue else { return }
            loadViewIfNeeded()
            tabBar.isHidden = !showsTabBar
            barHeight?.constant = showsTabBar ? SessionTabBar.height : 0
        }
    }

    override func loadView() {
        let root = SessionAreaView()
        root.owner = self
        let overlay = root.overlay
        for child in [content, tabBar, overlay] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        overlay.zone = nil
        let height = tabBar.heightAnchor.constraint(equalToConstant: showsTabBar ? SessionTabBar.height : 0)
        barHeight = height
        tabBar.isHidden = !showsTabBar
        NSLayoutConstraint.activate([
            height,
            tabBar.topAnchor.constraint(equalTo: root.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            overlay.topAnchor.constraint(equalTo: content.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        view = root
    }

    /// Takes a tab's layout in, not showing yet.
    func add(_ layout: NSViewController) {
        loadViewIfNeeded()
        addChild(layout)
        let child = layout.view
        child.isHidden = true
        child.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: content.topAnchor),
            child.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            child.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    /// Lets a tab's layout go: closed, or on its way to another window.
    func remove(_ layout: NSViewController) {
        layout.view.removeFromSuperview()
        layout.removeFromParent()
    }

    func show(_ layout: NSViewController) {
        for child in children {
            child.view.isHidden = child !== layout
        }
    }
}
