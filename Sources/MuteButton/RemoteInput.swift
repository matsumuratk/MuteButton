import Foundation
import IOKit.hid
import MuteButtonCore

/// Receives AB Shutter3 only, seizing it so its Volume Increment does not reach the OS.
final class RemoteInput {
    static let vendorID = 9354
    static let productID = 33382
    static let productName = "AB Shutter3"

    enum Suppression: Equatable {
        case none
        case seized
        case failed(IOReturn)
    }

    var onPress: (() -> Void)?
    var onChange: (() -> Void)?
    private(set) var connected = false
    private(set) var suppression: Suppression = .none
    private(set) var openResult: IOReturn = kIOReturnSuccess

    private var manager: IOHIDManager?
    private var detector = PressDetector(debounce: 0.2)

    static var accessGranted: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    static func requestAccess() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    func start() {
        stop()
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: Self.vendorID, kIOHIDProductIDKey: Self.productID] as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<RemoteInput>.fromOpaque(context).takeUnretainedValue().deviceAdded(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<RemoteInput>.fromOpaque(context).takeUnretainedValue().deviceRemoved(device)
        }, context)
        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            guard let context else { return }
            Unmanaged<RemoteInput>.fromOpaque(context).takeUnretainedValue().received(value)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        // The matching dictionary limits seizing to AB Shutter3; keyboards and other devices are untouched.
        openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        self.manager = manager
        onChange?()
    }

    func stop() {
        guard let manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = nil
        connected = false
        suppression = .none
        detector.reset()
        onChange?()
    }

    private static func isRemote(_ device: IOHIDDevice) -> Bool {
        (IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue == vendorID &&
            (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue == productID &&
            (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) == productName
    }

    private func deviceAdded(_ device: IOHIDDevice) {
        guard Self.isRemote(device) else { return }
        // The manager opens with seize; repeating it per device reports whether exclusivity was granted.
        let seize = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        if seize == kIOReturnSuccess {
            suppression = .seized
        } else {
            suppression = .failed(seize)
            // Still receive presses so the app works, but report that volume will also change.
            _ = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        connected = true
        detector.reset()
        EventLog.shared.write("remote connected suppression=\(suppression)")
        onChange?()
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        guard Self.isRemote(device) else { return }
        connected = false
        suppression = .none
        detector.reset()
        EventLog.shared.write("remote disconnected")
        onChange?()
    }

    private func received(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard Self.isRemote(IOHIDElementGetDevice(element)) else { return }
        let fired = detector.handle(
            usagePage: IOHIDElementGetUsagePage(element),
            usage: IOHIDElementGetUsage(element),
            value: IOHIDValueGetIntegerValue(value),
            at: ProcessInfo.processInfo.systemUptime
        )
        if fired { onPress?() }
    }
}
