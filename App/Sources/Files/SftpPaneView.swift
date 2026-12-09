import AppKit
import Combine
import SwiftUI

/// A file browser (SFTP, FTP or FTPS) living in a workspace pane.
final class SftpPaneView: NSView, PaneContent {
    private(set) var connection: Connection
    let model: SftpModel
    private var terminated = false
    /// On its way up: credentials are being found, or the connection made.
    private var starting = true {
        // What the tab says about the session goes by this too.
        didSet { if starting != oldValue { onStateChange?() } }
    }

    private let host: NSHostingView<SftpBrowserView>
    private var cancellable: AnyCancellable?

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
    /// Also while it is connected: a file session that has gone quiet shows
    /// it only when the next folder fails to load.
    var canReconnect: Bool { !terminated && !starting }

    init(connection: Connection) {
        self.connection = connection
        self.model = SftpModel(connection: connection)
        self.title = "Files · \(connection.name)"
        self.host = NSHostingView(rootView: SftpBrowserView(model: model))
        super.init(frame: .zero)
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: topAnchor),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        cancellable = model.$isConnected.sink { [weak self] connected in
            self?.isLive = connected
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        onFocus?()
        super.mouseDown(with: event)
    }

    /// Called again after `prepareToReconnect`, like `startFtp`.
    func start(username: String, auth: SshAuth) {
        starting = true
        Task {
            await model.connect(username: username, auth: auth)
            starting = false
        }
    }

    func startFtp(username: String, password: String, secure: Bool) {
        starting = true
        Task {
            await model.connectFtp(username: username, password: password, secure: secure)
            starting = false
        }
    }

    func cancelled() {
        starting = false
        model.status = "Cancelled"
    }

    func failed(_ message: String) {
        starting = false
        model.status = message
    }

    /// Drops the session without closing the browser, so that `start` or
    /// `startFtp` can be called again as when the pane was opened.
    /// `connection` is the connection as it is saved now.
    func prepareToReconnect(as connection: Connection) {
        guard !terminated else { return }
        self.connection = connection
        title = "Files · \(connection.name)"
        starting = true
        model.prepareToReconnect(as: connection)
    }

    func focus() {
        window?.makeFirstResponder(host)
    }

    func terminate() {
        terminated = true
        model.disconnect()
    }
}
