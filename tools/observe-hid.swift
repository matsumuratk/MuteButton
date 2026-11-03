import Foundation
import IOKit.hid
import AppKit

let gui = CommandLine.arguments.contains("--gui") || Bundle.main.bundleURL.pathExtension == "app"
var logView: NSTextView?
let logURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("diagnostics/button-events.log")
func emit(_ message: String) {
    print(message)
    if gui {
        logView?.textStorage?.append(NSAttributedString(string: message + "\n"))
        logView?.scrollToEndOfDocument(nil)
        if let data = (message + "\n").data(using: .utf8), let file = try? FileHandle(forWritingTo: logURL) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: data)
        }
    }
}
final class Controls: NSObject {
    @objc func permission() {
        let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        emit("Permission granted=\(granted). 許可後はアプリを終了して、もう一度開いてください。")
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }
}
let controls = Controls()
var window: NSWindow?
if gui {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let menu = NSMenu()
    let root = NSMenuItem()
    let submenu = NSMenu()
    submenu.addItem(withTitle: "診断を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    root.submenu = submenu
    menu.addItem(root)
    app.mainMenu = menu
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 460), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    w.title = "AB Shutter3 ボタン診断（ミュート操作は行いません）"
    let scroll = NSScrollView(frame: NSRect(x: 16, y: 64, width: 788, height: 380))
    scroll.autoresizingMask = [.width, .height]
    scroll.hasVerticalScroller = true
    let view = NSTextView(frame: scroll.bounds)
    view.isEditable = false
    view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    scroll.documentView = view
    logView = view
    w.contentView?.addSubview(scroll)
    let button = NSButton(title: "入力監視の設定を開く", target: controls, action: #selector(Controls.permission))
    button.frame = NSRect(x: 16, y: 16, width: 240, height: 32)
    w.contentView?.addSubview(button)
    w.center()
    w.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    window = w
    if !FileManager.default.fileExists(atPath: logURL.path) {
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
    }
    emit("--- 診断 v2（機器ID照合）開始 \(ISO8601DateFormatter().string(from: Date())) ---")
}

// Passive diagnostics: only the named remote; never seizes or remaps input.
setbuf(stdout, nil)
let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 9354, kIOHIDProductIDKey: 33382] as CFDictionary)

func property(_ device: IOHIDDevice, _ name: String) -> Any {
    IOHIDDeviceGetProperty(device, name as CFString) ?? "unknown"
}
func isRemote(_ device: IOHIDDevice) -> Bool {
    (IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue == 9354 &&
    (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue == 33382 &&
    (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) == "AB Shutter3"
}
IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, result, _, device in
    guard isRemote(device) else { return }
    emit("DEVICE result=\(result) product=\(property(device, kIOHIDProductKey)) vendor=\(property(device, kIOHIDVendorIDKey)) productID=\(property(device, kIOHIDProductIDKey)) transport=\(property(device, kIOHIDTransportKey))")
    if let elements = IOHIDDeviceCopyMatchingElements(device, nil, 0) as? [IOHIDElement] {
        for element in elements where IOHIDElementGetType(element).rawValue <= 4 {
            emit(String(format: "CAPABILITY page=0x%04X usage=0x%04X report=%d", IOHIDElementGetUsagePage(element), IOHIDElementGetUsage(element), IOHIDElementGetReportID(element)))
        }
    }
}, nil)
IOHIDManagerRegisterDeviceRemovalCallback(manager, { _, _, _, device in
    guard isRemote(device) else { return }
    emit("DISCONNECTED AB Shutter3")
}, nil)
IOHIDManagerRegisterInputValueCallback(manager, { _, result, _, value in
    let element = IOHIDValueGetElement(value)
    let device = IOHIDElementGetDevice(element)
    guard isRemote(device) else { return }
    let names: [UInt32: String] = [0xE9: "Volume Increment", 0xEA: "Volume Decrement", 0xE2: "Speaker Mute", 0x30: "Power"]
    let page = IOHIDElementGetUsagePage(element)
    let usage = IOHIDElementGetUsage(element)
    let name = page == 0x0C ? (names[usage] ?? "Consumer") : "Other"
    emit(String(format: "EVENT %@ source=AB_Shutter3 vendor=9354 productID=33382 result=%d page=0x%04X usage=0x%04X value=%ld report=%d name=%@", ISO8601DateFormatter().string(from: Date()), result, page, usage, IOHIDValueGetIntegerValue(value), IOHIDElementGetReportID(element), name))
}, nil)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
emit("INPUT_ACCESS rawValue=\(access.rawValue) (0=granted, 1=denied, 2=unknown)")
let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
emit(String(format: "OPEN result=0x%08X", UInt32(bitPattern: result)))
if result != kIOReturnSuccess {
    emit("入力監視の許可が必要です。下のボタンから ABShutterProbe を許可し、⌘Qで終了して再度開いてください。")
    if gui { NSApplication.shared.run() }
    exit(1)
}
emit("READY: AB Shutter3 の各ボタンを順番に押してください。CAPABILITY は対応一覧、EVENT が実際の押下です。")
if gui { NSApplication.shared.run() }
let duration = CommandLine.arguments.dropFirst().first.flatMap(Double.init) ?? 600
CFRunLoopRunInMode(CFRunLoopMode.defaultMode, duration, false)
IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
print("STOPPED")
