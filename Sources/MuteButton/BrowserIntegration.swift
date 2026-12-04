import AppKit

/// Sets up the Google Meet bridge for the installed app: registers the Native Messaging host with Chrome
/// and Edge, and keeps an unpacked copy of the Meet extension where the browser's file dialog can open it.
/// Run at every launch so a moved or updated app points the browsers at its current location.
enum BrowserIntegration {
    static let hostName = "com.mutebutton.meet"
    static let extensionDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MuteButton/MeetExtension", isDirectory: true)

    private static let browserDirectories = [
        "Library/Application Support/Google/Chrome",
        "Library/Application Support/Microsoft Edge",
    ]

    struct Browser {
        let name: String
        let url: URL
        let extensionsPage: String
    }

    /// Chrome if installed, otherwise Edge.
    static var installedBrowser: Browser? {
        let candidates = [("Chrome", "com.google.Chrome", "chrome://extensions"),
                          ("Edge", "com.microsoft.edgemac", "edge://extensions")]
        for (name, id, page) in candidates {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                return Browser(name: name, url: url, extensionsPage: page)
            }
        }
        return nil
    }

    static var bundledExtension: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("MeetExtension", isDirectory: true)
    }

    static var extensionID: String? {
        bundledExtension.flatMap { try? String(contentsOf: $0.appendingPathComponent("EXTENSION_ID"), encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The app is running from a mounted DMG or from App Translocation, not from where it was installed.
    static var runningFromTemporaryLocation: Bool {
        let path = Bundle.main.bundleURL.path
        return path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }

    /// Does nothing when the app runs from a temporary location, so the browsers keep pointing at the installed app.
    static func install() {
        guard !runningFromTemporaryLocation else { return }
        registerHost()
        copyExtension()
    }

    private static func registerHost() {
        guard let extensionID, let host = Bundle.main.url(forAuxiliaryExecutable: "MuteButtonHost") else { return }
        let manifest: [String: Any] = [
            "name": hostName,
            "description": "MuteButton Meet bridge",
            "path": host.path,
            "type": "stdio",
            "allowed_origins": ["chrome-extension://\(extensionID)/"],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        for browser in browserDirectories {
            let base = home.appendingPathComponent(browser, isDirectory: true)
            guard FileManager.default.fileExists(atPath: base.path) else { continue }
            let dir = base.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
            let file = dir.appendingPathComponent("\(hostName).json")
            if (try? Data(contentsOf: file)) == data { continue }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
                EventLog.shared.write("native host registered browser=\(base.lastPathComponent)")
            } catch {
                EventLog.shared.write("native host registration failed browser=\(base.lastPathComponent)")
            }
        }
    }

    /// Replaces the copy when the bundled extension differs, so an update also updates the extension files.
    /// Chrome picks up the new files the next time it reloads the extension.
    private static func copyExtension() {
        guard let source = bundledExtension, FileManager.default.fileExists(atPath: source.path) else { return }
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: source.path)) ?? []).sorted()
        let unchanged = names.allSatisfy { name in
            let a = try? Data(contentsOf: source.appendingPathComponent(name))
            let b = try? Data(contentsOf: extensionDirectory.appendingPathComponent(name))
            return a != nil && a == b
        } && ((try? fm.contentsOfDirectory(atPath: extensionDirectory.path)) ?? []).sorted() == names
        if unchanged { return }
        do {
            try fm.createDirectory(at: extensionDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: extensionDirectory)
            try fm.copyItem(at: source, to: extensionDirectory)
            EventLog.shared.write("meet extension copied")
        } catch {
            EventLog.shared.write("meet extension copy failed")
        }
    }
}
