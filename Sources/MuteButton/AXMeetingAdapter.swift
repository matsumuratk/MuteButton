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

    /// Every text a control exposes for its name, joined so label rules can match any of them.
    static func label(_ element: AXUIElement) -> String {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
            .compactMap { string(element, $0) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
    }

    static func walkDepthFirst(_ element: AXUIElement, depth: Int = 0, budget: inout Int, visit: (AXUIElement, Int) -> Void) {
        guard budget > 0, depth < 80 else { return }
        budget -= 1
        visit(element, depth)
        for child in children(element) {
            walkDepthFirst(child, depth: depth + 1, budget: &budget, visit: visit)
        }
    }

    static func walkDepthFirst(_ root: AXUIElement, maxNodes: Int = 20000, visit: (AXUIElement, Int) -> Void) {
        var budget = maxNodes
        walkDepthFirst(root, budget: &budget, visit: visit)
    }

    /// Breadth-first walk with node and depth limits so a huge web view cannot stall a press.
    static func walk(_ root: AXUIElement, maxNodes: Int = 6000, maxDepth: Int = 60, visit: (AXUIElement, Int) -> Bool) {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var index = 0
        while index < queue.count, index < maxNodes {
            let (element, depth) = queue[index]
            index += 1
            if !visit(element, depth) { return }
            if depth < maxDepth {
                queue += children(element).map { ($0, depth + 1) }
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
    private var windows: [String: AXUIElement] = [:]  // accessed on `queue` only

    static let controlRoles: Set<String> = [kAXButtonRole, kAXCheckBoxRole, "AXToggle", kAXMenuButtonRole, kAXPopUpButtonRole]

    init(tool: MeetingTool, bundleIDs: [String]) {
        self.tool = tool
        self.bundleIDs = bundleIDs
        queue = DispatchQueue(label: "MuteButton.AX.\(tool.rawValue)")
    }

    private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    private var runningApps: [NSRunningApplication] {
        bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
    }

    func probe() async -> [MeetingCandidate] {
        guard AXIsProcessTrusted() else { return [] }
        let apps = runningApps
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return (try? await onQueue { [self] in
            windows.removeAll()
            var found: [MeetingCandidate] = []
            for app in apps {
                let appElement = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(appElement, 1.0)
                // Electron/Chromium-based builds only expose their tree when asked.
                AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                let focused = AX.element(appElement, kAXFocusedWindowAttribute)
                for window in AX.children(appElement, kAXWindowsAttribute) {
                    let scan = Self.scan(window)
                    guard scan.hasLeave, !scan.micStates.isEmpty else { continue }
                    let id = "\(tool.rawValue):\(app.processIdentifier):\(CFHash(window))"
                    windows[id] = window
                    let isFront = app.processIdentifier == frontPID && focused.map { CFEqual($0, window) } == true
                    found.append(MeetingCandidate(
                        id: id, tool: tool,
                        title: AX.string(window, kAXTitleAttribute) ?? tool.displayName,
                        isFrontmost: isFront
                    ))
                }
            }
            return found
        }) ?? []
    }

    func readMuteState(_ id: String) async throws -> MuteState {
        try await onQueue { [self] in
            let scan = Self.scan(try window(for: id))
            guard scan.hasLeave, !scan.micStates.isEmpty else { throw AdapterError.notInMeeting }
            return Self.combined(scan.micStates.map(\.state))
        }
    }

    func setMuted(_ id: String, _ muted: Bool) async throws {
        try await onQueue { [self] in
            let scan = Self.scan(try window(for: id))
            guard scan.hasLeave else { throw AdapterError.notInMeeting }
            guard let control = scan.micStates.first else { throw AdapterError.controlNotFound }
            if control.state == (muted ? .muted : .unmuted) { return }
            let result = AXUIElementPerformAction(control.element, kAXPressAction as CFString)
            if result == .apiDisabled { throw AdapterError.permissionDenied }
            guard result == .success else { throw AdapterError.actionFailed("ax-\(result.rawValue)") }
        }
    }

    private func window(for id: String) throws -> AXUIElement {
        guard AXIsProcessTrusted() else { throw AdapterError.permissionDenied }
        guard let window = windows[id] else { throw AdapterError.notInMeeting }
        let parts = id.split(separator: ":")
        guard parts.count == 3, let pid = pid_t(parts[1]) else { throw AdapterError.notInMeeting }
        // Confirm the window still belongs to the running app before trusting the cached element.
        let current = AX.children(AXUIElementCreateApplication(pid), kAXWindowsAttribute)
        guard current.contains(where: { CFEqual($0, window) }) else { throw AdapterError.notInMeeting }
        return window
    }

    struct MicControl {
        let element: AXUIElement
        let state: MuteState
    }

    struct Scan {
        var hasLeave = false
        var micStates: [MicControl] = []
    }

    static func scan(_ window: AXUIElement) -> Scan {
        var scan = Scan()
        AX.walk(window) { element, _ in
            guard let role = AX.string(element, kAXRoleAttribute), controlRoles.contains(role) else { return true }
            let label = AX.label(element)
            if let state = ControlLabels.micState(fromLabel: label) {
                scan.micStates.append(MicControl(element: element, state: state))
            } else if ControlLabels.isLeave(label) {
                scan.hasLeave = true
            }
            return true
        }
        return scan
    }

    /// Conflicting mic controls in one window cannot be trusted.
    static func combined(_ states: [MuteState]) -> MuteState {
        let unique = Set(states)
        return unique.count == 1 ? unique.first! : .unknown
    }

    /// Writes the control tree of each window for screen-structure investigation (plan step 3).
    func dump() -> String {
        var out = ""
        for app in runningApps {
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appElement, 2.0)
            AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            out += "# \(app.bundleIdentifier ?? "?") pid=\(app.processIdentifier) version=\(app.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String } ?? "?")\n"
            let roots = AX.children(appElement, kAXWindowsAttribute) + [AX.element(appElement, kAXMenuBarAttribute)].compactMap { $0 }
            for root in roots {
                let scan = Self.scan(root)
                out += "## \(AX.string(root, kAXRoleAttribute) ?? "?") title=\(AX.string(root, kAXTitleAttribute) ?? "") leave=\(scan.hasLeave) mic=\(scan.micStates.map(\.state.rawValue))\n"
                AX.walkDepthFirst(root) { element, depth in
                    let role = AX.string(element, kAXRoleAttribute) ?? "?"
                    let subrole = AX.string(element, kAXSubroleAttribute).map { "/\($0)" } ?? ""
                    let value = AX.value(element, kAXValueAttribute).map { " value=\(String(describing: $0).prefix(40))" } ?? ""
                    let label = AX.label(element)
                    out += String(repeating: "  ", count: min(depth, 40)) + "\(role)\(subrole) [\(label)]\(value)\n"
                }
            }
        }
        return out.isEmpty ? "# \(tool.displayName) is not running\n" : out
    }
}
