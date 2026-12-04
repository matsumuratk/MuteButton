import Darwin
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

/// Identity of this executable on disk. An update replaces the app bundle; a host left running from the
/// old bundle can no longer prove its signature, so the app rejects it. Exiting closes the browser's port,
/// and the extension reconnects, which starts the host from the new bundle.
let executablePath: String? = {
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    return proc_pidpath(getpid(), &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
}()

func executableIdentity() -> (dev_t, ino_t)? {
    var info = stat()
    guard let executablePath, stat(executablePath, &info) == 0 else { return nil }
    return (info.st_dev, info.st_ino)
}
let launchedExecutable = executableIdentity()

func exitIfReplaced() {
    let current = executableIdentity()
    if launchedExecutable == nil || current == nil || current! != launchedExecutable! { exit(0) }
}

// App → extension, reconnecting whenever the app restarts.
Thread.detachNewThread {
    while true {
        exitIfReplaced()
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
        // The app closes connections it rejects right away; never reconnect in a tight loop.
        Thread.sleep(forTimeInterval: 1)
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
