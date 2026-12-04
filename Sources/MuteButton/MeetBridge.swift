import AppKit
import Foundation
import MuteButtonCore

/// Google Meet through the browser extension. The extension talks Native Messaging to MuteButtonHost,
/// which relays the same length-prefixed JSON frames over a Unix socket served here.
final class MeetBridge: MeetingAdapter, @unchecked Sendable {
    let tool = MeetingTool.meet
    static let socketURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MuteButton/meet.sock")
    static let browserBundleIDs = ["chrome": "com.google.Chrome", "edge": "com.microsoft.edgemac"]
    static let hostIdentifier = "jp.ex-ture.MuteButton.Host"
    // Rejections are logged at most once a minute (touched only on the accept queue).
    private var rejectedPeers = 0
    private var lastRejectionLog = Date.distantPast

    var onChange: (() -> Void)?

    private final class Connection {
        let id: Int
        let fd: Int32
        var source: DispatchSourceRead?
        var buffer = Data()
        var browser: String?  // set by the hello handshake; no requests before it
        init(id: Int, fd: Int32) {
            self.id = id
            self.fd = fd
        }
    }

    private typealias Reply = [String: Any]
    private let queue = DispatchQueue(label: "MuteButton.Meet")
    private var listenSource: DispatchSourceRead?
    private var connections: [Int: Connection] = [:]
    private var pending: [Int: (connection: Int, continuation: CheckedContinuation<Reply, Error>)] = [:]
    private var nextConnectionID = 1
    private var nextRequestID = 1

    /// Browsers whose extension is currently connected (e.g. ["chrome"]).
    var connectedBrowsers: [String] {
        queue.sync { connections.values.compactMap(\.browser).sorted() }
    }

    func start() {
        queue.async { self.listen() }
    }

    private func listen() {
        let path = Self.socketURL.path
        try? FileManager.default.createDirectory(at: Self.socketURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return EventLog.shared.write("meet socket failed errno=\(errno)") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8.prefix(buffer.count - 1))
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, Darwin.listen(fd, 4) == 0 else {
            close(fd)
            return EventLog.shared.write("meet bind failed errno=\(errno)")
        }
        chmod(path, 0o600)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.accept(on: fd) }
        source.resume()
        listenSource = source
    }

    private func accept(on listenFD: Int32) {
        let fd = Darwin.accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        guard PeerCheck.peerIsSigned(fd: fd, identifier: Self.hostIdentifier) else {
            rejectedPeers += 1
            if Date().timeIntervalSince(lastRejectionLog) >= 60 {
                EventLog.shared.write("meet rejected unsigned peer count=\(rejectedPeers)")
                lastRejectionLog = Date()
                rejectedPeers = 0
            }
            close(fd)
            return
        }
        // Non-blocking: a peer that stops reading must never stall this queue (and with it every timeout).
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let connection = Connection(id: nextConnectionID, fd: fd)
        nextConnectionID += 1
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.read(connection) }
        source.resume()
        connection.source = source
        connections[connection.id] = connection
        notify()
    }

    private func read(_ connection: Connection) {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(connection.fd, &chunk, chunk.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        guard count > 0 else { return drop(connection) }
        connection.buffer.append(contentsOf: chunk[0..<count])
        while connection.buffer.count >= 4 {
            let length = connection.buffer.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            guard length < 1_048_576 else { return drop(connection) }
            guard connection.buffer.count >= 4 + length else { break }
            let body = connection.buffer.subdata(in: connection.buffer.startIndex + 4 ..< connection.buffer.startIndex + 4 + length)
            connection.buffer.removeSubrange(connection.buffer.startIndex ..< connection.buffer.startIndex + 4 + length)
            if let message = try? JSONSerialization.jsonObject(with: body) as? Reply {
                handle(message, from: connection)
            }
        }
    }

    private func handle(_ message: Reply, from connection: Connection) {
        if message["type"] as? String == "hello" {
            let browser = message["browser"] as? String
            connection.browser = browser.flatMap { Self.browserBundleIDs[$0] == nil ? nil : $0 }
            return notify()
        }
        // A reply is accepted only from the connection its request was sent on.
        if let id = message["id"] as? Int, let waiting = pending[id], waiting.connection == connection.id {
            pending[id] = nil
            waiting.continuation.resume(returning: message)
        }
    }

    private func drop(_ connection: Connection) {
        connection.source?.cancel()
        close(connection.fd)
        connections[connection.id] = nil
        for (id, waiting) in pending where waiting.connection == connection.id {
            pending[id] = nil
            waiting.continuation.resume(throwing: AdapterError.disconnected)
        }
        notify()
    }

    private func notify() {
        DispatchQueue.main.async { self.onChange?() }
    }

    private func send(_ message: Reply, to connection: Connection) -> Bool {
        guard let body = try? JSONSerialization.data(withJSONObject: message) else { return false }
        var frame = Data((0..<4).map { UInt8(truncatingIfNeeded: body.count >> (8 * $0)) })
        frame.append(body)
        // Frames are small; if the socket buffer cannot take one whole frame the peer is stalled, so drop it.
        let complete = frame.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(connection.fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0, errno == EINTR { continue }
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
        if !complete { drop(connection) }
        return complete
    }

    private func request(_ connectionID: Int, _ payload: Reply, timeout: TimeInterval = 1.5) async throws -> Reply {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard let connection = connections[connectionID] else {
                    return continuation.resume(throwing: AdapterError.disconnected)
                }
                let id = nextRequestID
                nextRequestID += 1
                pending[id] = (connectionID, continuation)
                var message = payload
                message["id"] = id
                guard send(message, to: connection) else {
                    // drop() already failed this request if it was registered.
                    pending.removeValue(forKey: id)?.continuation.resume(throwing: AdapterError.disconnected)
                    return
                }
                queue.asyncAfter(deadline: .now() + timeout) { [self] in
                    pending.removeValue(forKey: id)?.continuation.resume(throwing: AdapterError.timeout)
                }
            }
        }
    }

    /// Candidate ids are meet:<connection>:<tab>:<session>. The session is generated by the content
    /// script each time the tab joins a call, so a new meeting in the same tab is a different target.
    private static func parse(_ id: String) throws -> (connection: Int, tab: Int, session: String) {
        let parts = id.split(separator: ":")
        guard parts.count == 4, let connection = Int(parts[1]), let tab = Int(parts[2]) else { throw AdapterError.notInMeeting }
        return (connection, tab, String(parts[3]))
    }

    func probe() async -> [MeetingCandidate] {
        let browsers = queue.sync { connections.compactMapValues(\.browser) }
        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        var found: [MeetingCandidate] = []
        for (connectionID, browser) in browsers {
            guard let reply = try? await request(connectionID, ["type": "probe"]),
                  let tabs = reply["tabs"] as? [Reply] else { continue }
            let browserIsFront = Self.browserBundleIDs[browser] == frontBundle
            for tab in tabs where tab["inCall"] as? Bool == true {
                guard let tabID = tab["tabId"] as? Int, let session = tab["session"] as? String,
                      !session.isEmpty, !session.contains(":") else { continue }
                found.append(MeetingCandidate(
                    id: "meet:\(connectionID):\(tabID):\(session)", tool: .meet,
                    title: tab["title"] as? String ?? "Google Meet",
                    isFrontmost: browserIsFront && tab["focused"] as? Bool == true
                ))
            }
        }
        return found
    }

    func readMuteState(_ id: String) async throws -> MuteState {
        let target = try Self.parse(id)
        let reply = try await request(target.connection, ["type": "read", "tabId": target.tab, "session": target.session])
        guard reply["error"] == nil, reply["inCall"] as? Bool == true else { throw AdapterError.notInMeeting }
        switch reply["muted"] as? Bool {
        case true?: return .muted
        case false?: return .unmuted
        case nil: return .unknown
        }
    }

    func setMuted(_ id: String, _ muted: Bool) async throws {
        let target = try Self.parse(id)
        let timeout: TimeInterval = 1.5
        // The content script refuses to click after this wall-clock time, so a late delivery never acts
        // after the app has already reported failure.
        let expiresAt = (Date().timeIntervalSince1970 + timeout - 0.3) * 1000
        let reply = try await request(
            target.connection,
            ["type": "set", "tabId": target.tab, "session": target.session, "muted": muted, "expiresAt": expiresAt],
            timeout: timeout
        )
        guard reply["inCall"] as? Bool != false, reply["error"] as? String != "tab-gone" else { throw AdapterError.notInMeeting }
        guard reply["ok"] as? Bool == true else {
            throw AdapterError.actionFailed(reply["error"] as? String ?? "meet")
        }
    }
}
