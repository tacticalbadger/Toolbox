import AppKit

/// Testing aid behind `--demo-drop` and `--demo-drag-out`: what dragging a
/// tab or a sidebar connection ends in, without a mouse.
///
/// A drag cannot be made from a script (no Accessibility permission, and
/// a drag session goes by the real mouse). What can be done is all of it
/// from the moment the mouse is over a place: the view AppKit would hand
/// the drag to is found the way AppKit finds it (the deepest view under
/// that point that is registered for what is dragged), and is then asked
/// what a drag asks a view, with a stand-in for the drag: whether it takes
/// this, and to take it. So the parts of a pane (edges, middle, strip),
/// what each makes of a tab, and whether a session's own view gets in the
/// way are all run as they are for a real drop. What is not run is the
/// start of a drag (the press and the first movement of the mouse) and the
/// picture that follows the mouse.
@MainActor
enum DropCheck {
    /// What a drag hands the view it is over.
    private final class Drag: NSObject, NSDraggingInfo {
        let pasteboard: NSPasteboard
        let location: NSPoint
        weak var window: NSWindow?

        init(pasteboard: NSPasteboard, location: NSPoint, window: NSWindow) {
            self.pasteboard = pasteboard
            self.location = location
            self.window = window
        }

        var draggingDestinationWindow: NSWindow? { window }
        var draggingSourceOperationMask: NSDragOperation { .move }
        var draggingLocation: NSPoint { location }
        var draggedImageLocation: NSPoint { location }
        var draggedImage: NSImage? { nil }
        var draggingPasteboard: NSPasteboard { pasteboard }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 0 }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        var draggingFormation: NSDraggingFormation = .none
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                    classes classArray: [AnyClass],
                                    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                    using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func resetSpringLoading() {}
    }

    private static func pasteboard(_ text: String, as type: NSPasteboard.PasteboardType) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.dobbs.toolbox.drop-check"))
        pasteboard.clearContents()
        pasteboard.setString(text, forType: type)
        return pasteboard
    }

    /// The view a drag of that kind is handed to at a point of the window.
    private static func destination(at point: NSPoint, in window: NSWindow, for type: NSPasteboard.PasteboardType) -> NSView? {
        guard let root = window.contentView?.superview ?? window.contentView else { return nil }
        var view = root.hitTest(point)
        while let current = view {
            if current.registeredDraggedTypes.contains(type) { return current }
            view = current.superview
        }
        return nil
    }

    /// The point of the window that `place` of a pane means.
    private static func point(_ place: String, of pane: PaneView) -> NSPoint? {
        switch place {
        case "left": return pane.point(in: .left)
        case "right": return pane.point(in: .right)
        case "top": return pane.point(in: .top)
        case "bottom": return pane.point(in: .bottom)
        case "center": return pane.point(in: .center)
        // The end of the strip; a pane with no tab shows none, and its
        // middle is where a tab for it is dropped.
        case "strip": return pane.tabs.isEmpty ? pane.point(in: .center) : pane.tabBar.pointAtEnd
        default: return nil
        }
    }

    /// The panes of a workspace and the tabs of each, the one showing in
    /// each marked, the pane that has the focus in brackets.
    static func layout(of workspace: WorkspaceWindowController) -> String {
        let focused = workspace.paneVC.focusedPane
        return workspace.paneVC.panesInOrder.enumerated().map { index, pane in
            let tabs = pane.tabs.map { $0.title + ($0 === pane.selectedTab ? "*" : "") }.joined(separator: ", ")
            let text = "pane-\(index + 1): \(tabs.isEmpty ? "empty" : tabs)"
            return pane === focused ? "[\(text)]" : text
        }.joined(separator: " | ")
    }

    private static func play(_ pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType, on pane: PaneView,
                             at place: String, in workspace: WorkspaceWindowController) -> (taken: Bool, by: String, at: NSPoint)? {
        guard let window = workspace.window, let point = point(place, of: pane) else { return nil }
        workspace.window?.layoutIfNeeded()
        guard let view = destination(at: point, in: window, for: type) else { return (false, "no view", point) }
        let drag = Drag(pasteboard: pasteboard, location: point, window: window)
        let name = String(describing: Swift.type(of: view))
        if view.draggingEntered(drag).isEmpty {
            view.draggingExited(drag)
            return (false, name, point)
        }
        let done = view.performDragOperation(drag)
        view.draggingEnded(drag)
        return (done, name, point)
    }

    /// Lets a tab go on `place` of a pane, and says what became of it.
    static func drop(_ tab: SessionTab, on pane: PaneView, at place: String, paneNumber: Int,
                     in workspace: WorkspaceWindowController) {
        let before = layout(of: workspace)
        let source = (NSApp.delegate as? AppDelegate)?.tab(tab.id)?.1
        guard let result = play(pasteboard(tab.id.uuidString, as: .sessionTab), type: .sessionTab, on: pane, at: place,
                                in: workspace) else {
            NSLog("%@", "drop: no such place: \(place)")
            return
        }
        var refusal = ""
        if !result.taken, let window = workspace.window {
            // Nothing took it: that is the end of the drag at this point of
            // the screen, which over a workspace window means nothing.
            let windows = (NSApp.delegate as? AppDelegate)?.workspaces.count ?? 0
            source?.tabBar.tabLetGo(tab.id, at: window.convertPoint(toScreen: result.at))
            let after = (NSApp.delegate as? AppDelegate)?.workspaces.count ?? 0
            refusal = "; let go there: \(after == windows ? "it stays where it is" : "IT BECAME A WINDOW")"
        }
        // What an emptied pane does about itself happens a moment later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSLog("%@", "drop: tab \(tab.title) on pane \(paneNumber) \(place): "
                + "\(result.taken ? "taken" : "refused") by \(result.by)\(refusal); \(before)  ->  \(layout(of: workspace))")
        }
    }

    /// Lets a sidebar connection go on `place` of a pane.
    static func drop(_ connection: Connection, on pane: PaneView, at place: String, paneNumber: Int,
                     in workspace: WorkspaceWindowController) {
        let before = layout(of: workspace)
        guard let result = play(pasteboard("conn:\(connection.id)", as: .sidebarNode), type: .sidebarNode, on: pane,
                                at: place, in: workspace) else {
            NSLog("%@", "drop: no such place: \(place)")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSLog("%@", "drop: connection \(connection.name) on pane \(paneNumber) \(place): "
                + "\(result.taken ? "taken" : "refused") by \(result.by); \(before)  ->  \(layout(of: workspace))")
        }
    }

    /// Lets a tab go outside every workspace window, where nothing takes
    /// it: the end of a drag that makes the tab a window of its own.
    static func letGoOutside(_ tab: SessionTab, of pane: PaneView, in workspace: WorkspaceWindowController) {
        guard let window = workspace.window else { return }
        let windows = (NSApp.delegate as? AppDelegate)?.workspaces.count ?? 0
        pane.tabBar.tabLetGo(tab.id, at: NSPoint(x: window.frame.maxX + 300, y: window.frame.midY))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let after = (NSApp.delegate as? AppDelegate)?.workspaces.count ?? 0
            NSLog("%@", "drag-out: tab \(tab.title) let go outside every window: workspaces \(windows) -> \(after); "
                + "left behind: \(layout(of: workspace))")
        }
    }
}
