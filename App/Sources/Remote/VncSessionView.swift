import AppKit
import RoyalVNCKit

/// A VNC pane on RoyalVNCKit. Its framebuffer view does the drawing and the
/// input; this wrapper owns the connection, credentials and status.
final class VncSessionView: NSView, PaneContent, VNCConnectionDelegate {
    private(set) var connection: Connection

    private var vnc: VNCConnection?
    private var framebufferView: VNCCAFramebufferView?
    private var username = ""
    private var password = ""
    private var terminated = false
    /// The session is over (it failed, was cut off, or never got its
    /// credentials) and has not been started again.
    private var ended = false {
        // What the tab says about the session goes by this too.
        didSet { if ended != oldValue { onStateChange?() } }
    }
    private let status = NSTextField(wrappingLabelWithString: "")

    // MARK: PaneContent

    var view: NSView { self }
    private(set) var title: String {
        didSet { onTitleChange?(title) }
    }
    private(set) var isLive = false {
        didSet { onStateChange?() }
    }
    var onTitleChange: ((String) -> Void)?
    var onStateChange: (() -> Void)?
    var onFocus: (() -> Void)?
    var onSessionEnded: ((Bool) -> Void)?
    var canReconnect: Bool { !terminated && (isLive || ended) }
    private var wasConnected = false

    init(connection: Connection) {
        self.connection = connection
        self.title = connection.name
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        status.alignment = .center
        // Read against black or a darkened desktop, whatever the Mac's appearance.
        status.textColor = NSColor(white: 0.85, alpha: 1)
        status.translatesAutoresizingMaskIntoConstraints = false
        addSubview(status)
        NSLayoutConstraint.activate([
            status.centerXAnchor.constraint(equalTo: centerXAnchor),
            status.centerYAnchor.constraint(equalTo: centerYAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
        ])
        setStatus("Resolving credentials for \(connection.name)…")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        onFocus?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        onFocus?()
        super.mouseDown(with: event)
    }

    /// Called again after `prepareToReconnect`.
    func start(username: String, password: String) {
        guard !terminated else { return }
        ended = false
        self.username = username
        self.password = password
        let settings = VNCConnection.Settings(
            isDebugLoggingEnabled: false,
            hostname: connection.host,
            port: connection.port,
            isShared: true,
            isScalingEnabled: true,
            useDisplayLink: true,
            inputMode: .forwardKeyboardShortcutsIfNotInUseLocally,
            isClipboardRedirectionEnabled: true,
            colorDepth: .depth24Bit,
            frameEncodings: .default
        )
        let vnc = VNCConnection(settings: settings)
        vnc.delegate = self
        self.vnc = vnc
        setStatus("Connecting to \(connection.host)…")
        vnc.connect()
    }

    func cancelled() {
        setEnded("Cancelled")
    }

    func failed(_ message: String) {
        setEnded(message)
    }

    /// The session is over, with what to say about it.
    private func setEnded(_ text: String) {
        ended = true
        setStatus("\(text)\n\n\(reconnectHint)")
    }

    /// Ends the session as it is, without closing the pane, so that `start`
    /// can be called again as when the pane was opened. `connection` is the
    /// connection as it is saved now.
    func prepareToReconnect(as connection: Connection) {
        guard !terminated else { return }
        self.connection = connection
        title = connection.name
        // The old connection has nothing more to tell this pane.
        let old = vnc
        vnc = nil
        old?.delegate = nil
        old?.disconnect()
        framebufferView?.removeFromSuperview()
        framebufferView = nil
        isLive = false
        ended = false
        wasConnected = false
        password = ""
        setStatus("Resolving credentials for \(connection.name)…")
    }

    func focus() {
        window?.makeFirstResponder(framebufferView ?? self)
    }

    func terminate() {
        terminated = true
        vnc?.disconnect()
        isLive = false
        password = ""
    }

    private func setStatus(_ text: String) {
        status.stringValue = text
        status.isHidden = text.isEmpty
    }

    private func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
    }

    // MARK: VNCConnectionDelegate

    func connection(_ connection: VNCConnection, stateDidChange connectionState: VNCConnection.ConnectionState) {
        onMain { [self] in
            // News from a connection this pane has since replaced.
            guard connection === vnc else { return }
            switch connectionState.status {
            case .connecting:
                setStatus("Connecting to \(self.connection.host)…")
            case .connected:
                isLive = true
                wasConnected = true
                setStatus("")
            case .disconnecting:
                break
            case .disconnected:
                isLive = false
                // A reconnect finds the credentials again.
                password = ""
                framebufferView?.removeFromSuperview()
                framebufferView = nil
                if let error = connectionState.error {
                    setEnded("Disconnected: \(error.localizedDescription)")
                    if !terminated { onSessionEnded?(false) }
                } else if wasConnected {
                    // A clean end: the pane closes in a moment.
                    ended = true
                    setStatus("Session ended")
                    if !terminated { onSessionEnded?(true) }
                } else {
                    setEnded("Session ended")
                    if !terminated { onSessionEnded?(false) }
                }
                vnc = nil
            @unknown default:
                break
            }
        }
    }

    func connection(_ connection: VNCConnection, credentialFor authenticationType: VNCAuthenticationType,
                    completion: @escaping (VNCCredential?) -> Void) {
        onMain { [self] in
            if authenticationType.requiresUsername {
                completion(VNCUsernamePasswordCredential(username: username, password: password))
            } else if authenticationType.requiresPassword {
                completion(VNCPasswordCredential(password: password))
            } else {
                completion(nil)
            }
        }
    }

    func connection(_ connection: VNCConnection, didCreateFramebuffer framebuffer: VNCFramebuffer) {
        onMain { [self] in installFramebufferView(framebuffer, connection: connection) }
    }

    func connection(_ connection: VNCConnection, didResizeFramebuffer framebuffer: VNCFramebuffer) {
        onMain { [self] in installFramebufferView(framebuffer, connection: connection) }
    }

    func connection(_ connection: VNCConnection, didUpdateFramebuffer framebuffer: VNCFramebuffer,
                    x: UInt16, y: UInt16, width: UInt16, height: UInt16) {
        // The framebuffer view draws itself.
    }

    func connection(_ connection: VNCConnection, didUpdateCursor cursor: VNCCursor) {
        // The framebuffer view manages the cursor.
    }

    private func installFramebufferView(_ framebuffer: VNCFramebuffer, connection: VNCConnection) {
        guard connection === vnc else { return }
        framebufferView?.removeFromSuperview()
        let fbView = VNCCAFramebufferView(frame: bounds, framebuffer: framebuffer,
                                          connection: connection, connectionDelegate: self)
        fbView.autoresizingMask = [.width, .height]
        addSubview(fbView, positioned: .below, relativeTo: status)
        framebufferView = fbView
        if window?.firstResponder === self {
            window?.makeFirstResponder(fbView)
        }
    }
}
