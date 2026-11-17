import AppKit
import ApplicationServices
import MuteButtonCore

enum AX {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func children(_ element: AXUIElement, _ attribute: String = kAXChildrenAttribute) -> [AXUIElement] {
        (value(element, attribute) as? [AXUIElement]) ?? []
    }

    /// Every text a control exposes for its name, kept separate so each is classified on its own.
    static func labels(_ element: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
            .compactMap { string(element, $0) }
            .filter { !$0.isEmpty }
    }

    // Zoom toolbar buttons list themselves among their children, so every walk skips elements already seen.
    static func walkDepthFirst(_ element: AXUIElement, depth: Int = 0, budget: inout Int, seen: inout Set<AXUIElement>, visit: (AXUIElement, Int) -> Void) {
        guard budget > 0, depth < 80, seen.insert(element).inserted else { return }
        budget -= 1
        visit(element, depth)
        for child in children(element) {
            walkDepthFirst(child, depth: depth + 1, budget: &budget, seen: &seen, visit: visit)
        }
    }

    static func walkDepthFirst(_ root: AXUIElement, maxNodes: Int = 20000, visit: (AXUIElement, Int) -> Void) {
        var budget = maxNodes
        var seen: Set<AXUIElement> = []
        walkDepthFirst(root, budget: &budget, seen: &seen, visit: visit)
    }

    /// Breadth-first walk with node and depth limits so a huge web view cannot stall a press.
    static func walk(_ root: AXUIElement, maxNodes: Int = 6000, maxDepth: Int = 60, visit: (AXUIElement, Int) -> Bool) {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var seen: Set<AXUIElement> = [root]
        var index = 0
        while index < queue.count, index < maxNodes {
            let (element, depth) = queue[index]
            index += 1
            if !visit(element, depth) { return }
            if depth < maxDepth {
                queue += children(element).filter { seen.insert($0).inserted }.map { ($0, depth + 1) }
            }
        }
    }
}

/// Teams / Zoom desktop through Accessibility. A window counts as a joined meeting only when it
/// shows both a mic toggle and a leave control, which excludes home and pre-join screens.
final class AXMeetingAdapter: MeetingAdapter, @unchecked Sendable {
    let tool: MeetingTool
    private let bundleIDs: [String]
    private let queue: DispatchQueue
    // Accessed on `queue` only.
    private var windows: [String: AXUIElement] = [:]
    private var enabledPIDs: Set<pid_t> = []

    static let controlRoles: Set<String> = [kAXButtonRole, kAXCheckBoxRole, "AXToggle", kAXMenuButtonRole, kAXPopUpButtonRole]
    /// Teams 2 web content returns empty groups to the first query of a window and builds its tree
    /// afterwards, so windows are scanned ahead of time and an empty first result is rescanned once.
    static let enableDelay: TimeInterval = 1.5
    static let rescanDelay: TimeInterval = 1.0

    init(tool: MeetingTool, bundleIDs: [String]) {
        self.tool = tool
        self.bundleIDs = bundleIDs
        queue = DispatchQueue(label: "MuteButton.AX.\(tool.rawValue)")
    }

    func handles(bundleID: String?) -> Bool {
        bundleID.map(bundleIDs.contains) ?? false
    }

    private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    private var runningApps: [NSRunningApplication] {
        bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
    }

    /// Enables web accessibility and touches every window so its tree is built before the next press.
    /// Call at launch, when the app starts, and periodically (new meeting windows need it too).
    func prepare() {
        guard AXIsProcessTrusted() else { return }
        let apps = runningApps
        queue.async { [self] in
            for app in apps {
                enable(app.processIdentifier)
                for window in AX.children(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) {
                    _ = Self.scan(window)
                }
            }
        }
    }

    /// Returns true when accessibility was newly enabled for `pid` (its tree may not be ready yet).
    @discardableResult
    private func enable(_ pid: pid_t) -> Bool {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 1.0)
        guard !enabledPIDs.contains(pid) else { return false }
        enabledPIDs.insert(pid)
        _ = enableWebAccessibility(appElement)
        return true
    }

    /// Asks Chromium-based content to build its accessibility tree. Electron honours
    /// AXManualAccessibility; Teams 2 (WebView2) rejects it (-25205) and only builds the tree for
    /// AXEnhancedUserInterface, which is otherwise set by assistive apps such as VoiceOver. Without
    /// another assistive app running, Teams keeps exposing empty groups. Zoom is native and needs neither.
    private func enableWebAccessibility(_ appElement: AXUIElement) -> (manual: AXError, enhanced: AXError?) {
        let manual = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard tool == .teams else { return (manual, nil) }
        return (manual, AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue))
    }

    func probe() async -> [MeetingCandidate] {
        guard AXIsProcessTrusted() else { return [] }
        let apps = runningApps
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return (try? await onQueue { [self] in
            windows.removeAll()
            if apps.map({ enable($0.processIdentifier) }).contains(true) {
                Thread.sleep(forTimeInterval: Self.enableDelay)
            }
            var found: [MeetingCandidate] = []
            for app in apps {
                let appElement = AXUIElementCreateApplication(app.processIdentifier)
                let focused = AX.element(appElement, kAXFocusedWindowAttribute)
                let appWindows = AX.children(appElement, kAXWindowsAttribute)
                var scans = appWindows.map(Self.scan)
                if tool == .teams, !appWindows.isEmpty, !scans.contains(where: \.inMeeting) {
                    // The first query may have only started building the tree (Teams web content only;
                    // Zoom is native, so it never pays this delay).
                    Thread.sleep(forTimeInterval: Self.rescanDelay)
                    scans = appWindows.map(Self.scan)
                }
                for (window, scan) in zip(appWindows, scans) {
                    guard scan.inMeeting else { continue }
                    let title = AX.string(window, kAXTitleAttribute) ?? ""
                    // The title is part of the identity so a reused window showing another meeting is not the same target.
                    let id = "\(tool.rawValue):\(app.processIdentifier):\(CFHash(window)):\(EventLog.anonymise(title))"
                    windows[id] = window
                    let isFront = app.processIdentifier == frontPID && focused.map { CFEqual($0, window) } == true
                    found.append(MeetingCandidate(id: id, tool: tool, title: title.isEmpty ? tool.displayName : title, isFrontmost: isFront))
                }
            }
            return found
        }) ?? []
    }

    func readMuteState(_ id: String) async throws -> MuteState {
        try await onQueue { [self] in
            let scan = Self.scan(try window(for: id))
            guard scan.inMeeting else { throw AdapterError.notInMeeting }
            return scan.state
        }
    }

    func setMuted(_ id: String, _ muted: Bool) async throws {
        try await onQueue { [self] in
            let scan = Self.scan(try window(for: id))
            guard scan.inMeeting else { throw AdapterError.notInMeeting }
            // Act only when every mic control agrees; never pick one of several conflicting controls.
            guard scan.state != .unknown, let control = scan.micControls.first else { throw AdapterError.controlNotFound }
            if scan.state == (muted ? .muted : .unmuted) { return }
            let result = AXUIElementPerformAction(control.element, kAXPressAction as CFString)
            if result == .apiDisabled { throw AdapterError.permissionDenied }
            guard result == .success else { throw AdapterError.actionFailed("ax-\(result.rawValue)") }
        }
    }

    private func window(for id: String) throws -> AXUIElement {
        guard AXIsProcessTrusted() else { throw AdapterError.permissionDenied }
        guard let window = windows[id] else { throw AdapterError.notInMeeting }
        let parts = id.split(separator: ":")
        guard parts.count == 4, let pid = pid_t(parts[1]) else { throw AdapterError.notInMeeting }
        // Confirm the window still belongs to the running app and still shows the same meeting.
        let current = AX.children(AXUIElementCreateApplication(pid), kAXWindowsAttribute)
        guard current.contains(where: { CFEqual($0, window) }),
              EventLog.anonymise(AX.string(window, kAXTitleAttribute) ?? "") == parts[3] else { throw AdapterError.notInMeeting }
        return window
    }

    struct MicControl {
        let element: AXUIElement
        let state: MuteState
    }

    struct Scan {
        var hasLeave = false
        var micControls: [MicControl] = []
        var inMeeting: Bool { hasLeave && !micControls.isEmpty }
        /// Conflicting mic controls in one window cannot be trusted.
        var state: MuteState {
            let unique = Set(micControls.map(\.state))
            return unique.count == 1 ? unique.first! : .unknown
        }
    }

    static func scan(_ window: AXUIElement) -> Scan {
        var scan = Scan()
        AX.walk(window) { element, _ in
            guard let role = AX.string(element, kAXRoleAttribute), controlRoles.contains(role) else { return true }
            let labels = AX.labels(element)
            if let state = ControlLabels.micState(fromLabels: labels) {
                scan.micControls.append(MicControl(element: element, state: state))
            } else if ControlLabels.isLeave(labels: labels) {
                scan.hasLeave = true
            }
            return true
        }
        return scan
    }

    /// Words worth keeping in the structure dump. Only control names are written, and within them
    /// every token without one of these words is masked, so participant and meeting names never reach disk.
    static let dumpKeywords = [
        "mute", "unmute", "mic", "audio", "leave", "end", "hang", "camera", "video", "share", "call", "meeting", "option",
        "ミュート", "マイク", "音声", "オーディオ", "退出", "終了", "切断", "カメラ", "ビデオ", "共有", "通話", "会議", "ミーティング",
    ]

    static func redact(_ label: String, role: String) -> String {
        guard controlRoles.contains(role) else { return label.isEmpty ? "" : "<\(label.count)>" }
        var out = ""
        var token = ""
        func flush() {
            let lower = token.lowercased()
            // Shortcut hints (⇧⌘A, Ctrl+Shift+M) stay readable.
            let shortcut = ["shift", "cmd", "ctrl", "alt", "option"].contains(lower) || token.count == 1 && token.first!.isASCII
            out += token.isEmpty || shortcut || dumpKeywords.contains(where: lower.contains) ? token : "*"
            token = ""
        }
        for character in label {
            if character.isWhitespace || character.isPunctuation || character.isSymbol || "()（）、。,".contains(character) {
                flush()
                out.append(character)
            } else {
                token.append(character)
            }
        }
        flush()
        return out
    }

    /// Writes a redacted control tree of each window for screen-structure investigation (plan step 3).
    func dump() -> String {
        var out = ""
        for app in runningApps {
            let pid = app.processIdentifier
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 2.0)
            let enableResult = queue.sync { enableWebAccessibility(appElement) }
            queue.sync { _ = enabledPIDs.insert(pid) }
            AX.children(appElement, kAXWindowsAttribute).forEach { _ = Self.scan($0) }
            Thread.sleep(forTimeInterval: Self.enableDelay)
            let version = app.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String } ?? "?"
            out += "# \(app.bundleIdentifier ?? "?") version=\(version) AXManualAccessibility=\(enableResult.manual.rawValue)"
                + (enableResult.enhanced.map { " AXEnhancedUserInterface=\($0.rawValue)" } ?? "") + "\n"
            for (index, window) in AX.children(appElement, kAXWindowsAttribute).enumerated() {
                let scan = Self.scan(window)
                out += "## window \(index) leave=\(scan.hasLeave) mic=\(scan.micControls.map(\.state.rawValue))\n"
                AX.walkDepthFirst(window) { element, depth in
                    let role = AX.string(element, kAXRoleAttribute) ?? "?"
                    let subrole = AX.string(element, kAXSubroleAttribute).map { "/\($0)" } ?? ""
                    let labels = AX.labels(element).map { Self.redact($0, role: role) }.joined(separator: " | ")
                    out += String(repeating: "  ", count: min(depth, 40)) + "\(role)\(subrole) [\(labels)]\n"
                }
            }
        }
        return out.isEmpty ? "# \(tool.displayName) is not running\n" : out
    }
}
