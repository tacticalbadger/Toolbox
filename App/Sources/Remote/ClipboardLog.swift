import Foundation

/// The log of clipboard sharing with remote desktops: what was announced,
/// asked for, handed over and refused, each line with its time. It is there
/// to find out afterwards why a paste did not arrive, on a host nobody can
/// reproduce the fault on.
///
/// It holds no text from any clipboard, no name of a file, no size of
/// anything and no name of a host: a session is a number that starts over
/// with every launch. Lines come from the core (`on_clipboard_trace`) and
/// from the pane, both made of fixed words and counts.
///
/// The file is `~/Library/Logs/Toolbox/remote-desktop-clipboard.log`; a
/// run against another store (`TOOLBOX_STORE_PATH`) writes beside that
/// store instead. Past half a megabyte it becomes
/// `remote-desktop-clipboard-previous.log` and a new one is begun.
enum ClipboardLog {
    static let url: URL = {
        if let store = ProcessInfo.processInfo.environment["TOOLBOX_STORE_PATH"], !store.isEmpty {
            return URL(fileURLWithPath: store).deletingLastPathComponent()
                .appendingPathComponent("remote-desktop-clipboard.log")
        }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Toolbox/remote-desktop-clipboard.log")
    }()

    private static let maximumSize = 512 * 1024
    private static let queue = DispatchQueue(label: "toolbox.clipboard-log", qos: .utility)
    // The rest is only touched on the queue.
    private static var handle: FileHandle?
    private static var size = 0
    private static var sessions = 0
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    /// The number the next session's lines carry.
    static func newSession() -> Int {
        queue.sync {
            sessions += 1
            return sessions
        }
    }

    /// Adds a line for `session`. Returns at once; the file is written on a
    /// queue of its own, in the order of the calls.
    static func write(_ session: Int, _ line: String) {
        let now = Date()
        queue.async {
            // One line each, whatever is handed in.
            let text = line.replacingOccurrences(of: "\n", with: " ").prefix(300)
            append("\(stamp.string(from: now)) s\(session) \(text)\n")
        }
    }

    /// Everything written so far is in the file when this returns.
    static func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    private static func append(_ entry: String) {
        guard let data = entry.data(using: .utf8) else { return }
        if handle == nil || size + data.count > maximumSize {
            open(startingOver: handle != nil)
        }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            size += data.count
        } catch {
            // A log that cannot be written is given up for this launch.
            try? handle.close()
            self.handle = nil
        }
    }

    private static func open(startingOver: Bool) {
        let files = FileManager.default
        try? handle?.close()
        handle = nil
        try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = (try? files.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if startingOver || existing > maximumSize {
            let previous = url.deletingLastPathComponent().appendingPathComponent("remote-desktop-clipboard-previous.log")
            try? files.removeItem(at: previous)
            try? files.moveItem(at: url, to: previous)
        }
        if !files.fileExists(atPath: url.path) {
            // For the user's eyes only, like the rest of what the app keeps.
            files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let opened = try? FileHandle(forWritingTo: url) else { return }
        size = Int((try? opened.seekToEnd()) ?? 0)
        handle = opened
    }
}
