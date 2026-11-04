import Foundation

// Native Messaging host launched by Chrome / Edge. Relays length-prefixed JSON frames between the
// extension (stdin/stdout) and the MuteButton app (Unix socket). Stays alive while the app is not
// running so the extension's port, and with it the service worker, keeps going.

let socketPath = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/MuteButton/meet.sock").path
let lock = NSLock()
var socketFD: Int32 = -1
var lastHello: Data?
signal(SIGPIPE, SIG_IGN)

func readExactly(_ fd: Int32, _ count: Int) -> Data? {
    var data = Data(count: count)
    var offset = 0
    while offset < count {
        let n = data.withUnsafeMutableBytes { read(fd, $0.baseAddress! + offset, count - offset) }
        if n <= 0 { return nil }
        offset += n
    }
    return data
}

func readFrame(_ fd: Int32) -> Data? {
    guard let header = readExactly(fd, 4) else { return nil }
    let length = header.enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
    guard length < 1_048_576, let body = readExactly(fd, length) else { return nil }
    return header + body
}

func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
            if n <= 0 { return false }
            offset += n
        }
        return true
    }
}

func connectToApp() -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: socketPath.utf8.prefix($0.count - 1)) }
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    // Only relay to the real MuteButton app, not to whatever process grabbed the socket path.
    if result != 0 || !PeerCheck.peerIsSigned(fd: fd, identifier: "jp.ex-ture.MuteButton") {
        close(fd)
        return -1
    }
    return fd
}

// App → extension, reconnecting whenever the app restarts.
Thread.detachNewThread {
    while true {
        let fd = connectToApp()
        guard fd >= 0 else {
            Thread.sleep(forTimeInterval: 1)
            continue
        }
        lock.withLock {
            socketFD = fd
            // Replay the browser's hello so the app knows which browser this connection is.
            if let hello = lastHello { _ = writeAll(fd, hello) }
        }
        while let frame = readFrame(fd) {
            lock.withLock { _ = writeAll(STDOUT_FILENO, frame) }
        }
        lock.withLock { socketFD = -1 }
        close(fd)
    }
}

// Extension → app. When the browser closes stdin, exit.
while let frame = readFrame(STDIN_FILENO) {
    lock.withLock {
        if let json = try? JSONSerialization.jsonObject(with: frame.dropFirst(4)) as? [String: Any], json["type"] as? String == "hello" {
            lastHello = frame
        }
        if socketFD >= 0 { _ = writeAll(socketFD, frame) }
    }
}
exit(0)
