import Foundation

/// Turns raw HID values from AB Shutter3 into one event per physical press.
public struct PressDetector: Sendable {
    public static let usagePage: UInt32 = 0x0C
    public static let usage: UInt32 = 0xE9  // Volume Increment

    public var debounce: TimeInterval
    private var isDown = false
    private var lastPress: TimeInterval = -.infinity

    public init(debounce: TimeInterval = 0.2) {
        self.debounce = debounce
    }

    /// Returns true only on a 0 → 1 edge that is not within the debounce window.
    /// Array-element notifications (usage 0xFFFFFFFF) and other usages are ignored.
    public mutating func handle(usagePage: UInt32, usage: UInt32, value: Int, at time: TimeInterval) -> Bool {
        guard usagePage == Self.usagePage, usage == Self.usage else { return false }
        if value == 0 {
            isDown = false
            return false
        }
        guard !isDown else { return false }
        isDown = true
        guard time - lastPress >= debounce else { return false }
        lastPress = time
        return true
    }

    /// Call on disconnect so a press that never saw its release does not block the next one.
    public mutating func reset() {
        isDown = false
    }
}
