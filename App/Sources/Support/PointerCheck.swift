import AppKit

/// Testing aid behind `--demo-pointer`: shows whether the shape a remote
/// desktop gives its pointer makes it to the Mac's cursor on screen.
///
/// The mouse is left where it is. The window of the first remote desktop
/// is moved instead, so that the mouse is over the pane a tenth of the way
/// across, then half way, then nine tenths, then a tenth again, and each
/// time the pane is told where the mouse now is, as a real move would. A
/// test server started with `--pointers` answers with two arrows, the
/// standard arrow, no pointer, and two arrows again (that last time by the
/// shape's place in the cache, which is how a desktop names every shape but
/// a new one). One log line per place, `pointer-check: …`, with what the
/// pane was told and the cursor the system is showing.
///
/// The app has to be in front for this to mean anything (the lines say
/// `active=` and `key=`): a cursor belongs to the app in front. What it
/// cannot show is the cursor taking the shape as a mouse comes into the
/// pane from outside, which needs a mouse that moves.
@MainActor
enum PointerCheck {
    static func run() {
        let panes = (NSApp.delegate as? AppDelegate)?.workspaces.flatMap { $0.paneVC.contents } ?? []
        guard let pane = panes.compactMap({ $0 as? RdpSessionView }).first, let window = pane.window else {
            NSLog("pointer-check: no remote desktop is open")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        pane.focus()
        visit([0.1, 0.5, 0.9, 0.1], pane: pane, window: window)
    }

    private static func visit(_ places: [CGFloat], pane: RdpSessionView, window: NSWindow) {
        guard let place = places.first else { return }
        let inWindow = pane.convert(NSPoint(x: pane.bounds.width * place, y: pane.bounds.height / 2), to: nil)
        let onScreen = window.convertPoint(toScreen: inWindow)
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: window.frame.minX + mouse.x - onScreen.x,
                                      y: window.frame.minY + mouse.y - onScreen.y))
        if let moved = NSEvent.mouseEvent(with: .mouseMoved, location: window.mouseLocationOutsideOfEventStream,
                                          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                          clickCount: 0, pressure: 0) {
            pane.mouseMoved(with: moved)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let shown = NSCursor.currentSystem
            let size = shown?.image.size ?? .zero
            let hotSpot = shown?.hotSpot ?? .zero
            // As an argument: the line holds a percent sign.
            NSLog("%@", "pointer-check: \(Int(place * 100))% across: active=\(NSApp.isActive) key=\(window.isKeyWindow) "
                + "pane \(pane.pointerDescription), "
                + "on screen \(Int(size.width))x\(Int(size.height)) hot spot \(Int(hotSpot.x)),\(Int(hotSpot.y)) "
                + "the pane's cursor=\(pane.showsItsCursor(shown))")
            visit(Array(places.dropFirst()), pane: pane, window: window)
        }
    }
}
