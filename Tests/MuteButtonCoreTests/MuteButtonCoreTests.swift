import XCTest
@testable import MuteButtonCore

final class PressDetectorTests: XCTestCase {
    func press(_ d: inout PressDetector, _ value: Int, _ t: TimeInterval, usage: UInt32 = 0xE9) -> Bool {
        d.handle(usagePage: 0x0C, usage: usage, value: value, at: t)
    }

    func testOnePressPerRisingEdge() {
        var d = PressDetector(debounce: 0.2)
        XCTAssertTrue(press(&d, 1, 0))
        XCTAssertFalse(press(&d, 0, 0.1))
        XCTAssertTrue(press(&d, 1, 0.5))
    }

    func testLongPressAndDuplicateNotificationsCountOnce() {
        var d = PressDetector(debounce: 0.2)
        XCTAssertTrue(press(&d, 1, 0))
        XCTAssertFalse(press(&d, 1, 0.05))
        XCTAssertFalse(press(&d, 1, 2.0))
        XCTAssertFalse(press(&d, 0, 2.1))
        XCTAssertTrue(press(&d, 1, 2.5))
    }

    func testArrayElementAndOtherUsagesIgnored() {
        var d = PressDetector()
        XCTAssertFalse(press(&d, 1, 0, usage: 0xFFFF_FFFF))
        XCTAssertFalse(press(&d, 1, 0, usage: 0xEA))
        XCTAssertFalse(d.handle(usagePage: 0x07, usage: 0xE9, value: 1, at: 0))
        XCTAssertTrue(press(&d, 1, 0))
    }

    func testBounceWithinDebounceIgnored() {
        var d = PressDetector(debounce: 0.2)
        XCTAssertTrue(press(&d, 1, 0))
        XCTAssertFalse(press(&d, 0, 0.02))
        XCTAssertFalse(press(&d, 1, 0.05))
        XCTAssertFalse(press(&d, 0, 0.06))
        XCTAssertTrue(press(&d, 1, 0.3))
    }

    func testResetAfterDisconnectWhilePressed() {
        var d = PressDetector(debounce: 0.2)
        XCTAssertTrue(press(&d, 1, 0))
        XCTAssertFalse(press(&d, 1, 1))
        d.reset()
        XCTAssertTrue(press(&d, 1, 2))
    }
}

final class ResolverTests: XCTestCase {
    let a = MeetingCandidate(id: "a", tool: .teams, title: "A", isFrontmost: false)
    let b = MeetingCandidate(id: "b", tool: .zoom, title: "B", isFrontmost: true)
    let c = MeetingCandidate(id: "c", tool: .meet, title: "C", isFrontmost: false)

    func testRules() {
        XCTAssertEqual(MeetingResolver.resolve([]), .none)
        XCTAssertEqual(MeetingResolver.resolve([a]), .target(a))
        XCTAssertEqual(MeetingResolver.resolve([a, b]), .target(b))
        XCTAssertEqual(MeetingResolver.resolve([a, c]), .ambiguous([a, c]))
        XCTAssertEqual(MeetingResolver.resolve([a, b, c], preferredID: "c"), .target(c))
        XCTAssertEqual(MeetingResolver.resolve([a, b], preferredID: "gone"), .target(b))
        let b2 = MeetingCandidate(id: "b2", tool: .meet, title: "B2", isFrontmost: true)
        XCTAssertEqual(MeetingResolver.resolve([b, b2]), .ambiguous([b, b2]))
    }
}

final class ControlLabelTests: XCTestCase {
    func testLabels() {
        XCTAssertEqual(ControlLabels.micState(fromLabel: "Unmute (⌘+Shift+M)"), .muted)
        XCTAssertEqual(ControlLabels.micState(fromLabel: "Mute (⌘+Shift+M)"), .unmuted)
        XCTAssertEqual(ControlLabels.micState(fromLabel: "Mute mic"), .unmuted)
        XCTAssertEqual(ControlLabels.micState(fromLabel: "Unmute audio"), .muted)
        XCTAssertEqual(ControlLabels.micState(fromLabel: "オーディオのミュート解除"), .muted)
        XCTAssertEqual(ControlLabels.micState(fromLabel: "マイクをミュート"), .unmuted)
        XCTAssertEqual(ControlLabels.micState(fromLabel: "ミュート"), .unmuted)
        XCTAssertEqual(ControlLabels.micState(fromLabel: "Turn on microphone"), .muted)
        XCTAssertNil(ControlLabels.micState(fromLabel: "Mute all participants"))
        XCTAssertNil(ControlLabels.micState(fromLabel: "Mute notifications"))
        XCTAssertNil(ControlLabels.micState(fromLabel: "Mute speaker"))
        XCTAssertNil(ControlLabels.micState(fromLabel: "Audio settings"))
        XCTAssertNil(ControlLabels.micState(fromLabel: "Mute chat"))
        XCTAssertTrue(ControlLabels.isLeave("Leave (⌘+Shift+H)"))
        XCTAssertTrue(ControlLabels.isLeave("退出"))
        XCTAssertFalse(ControlLabels.isLeave("Camera"))
    }

    func testAttributesClassifiedSeparately() {
        // Joined, "Mute | Mute" would fail the bare-label rule.
        XCTAssertEqual(ControlLabels.micState(fromLabels: ["Mute", "Mute"]), .unmuted)
        XCTAssertEqual(ControlLabels.micState(fromLabels: ["Unmute", "", "toolbar-btn-7"]), .muted)
        XCTAssertEqual(ControlLabels.micState(fromLabels: ["Mute", "Unmute (⌘+Shift+M)"]), .unknown)
        XCTAssertNil(ControlLabels.micState(fromLabels: ["Mute", "Mute all participants"]))
        XCTAssertNil(ControlLabels.micState(fromLabels: ["Share", "share-button"]))
        XCTAssertTrue(ControlLabels.isLeave(labels: ["", "退出"]))
    }
}

final class FakeAdapter: MeetingAdapter, @unchecked Sendable {
    let tool: MeetingTool = .teams
    let lock = NSLock()
    var candidates: [MeetingCandidate]
    var states: [MuteState]  // returned in order; last repeats
    var applyOnSet: MuteState?
    var setCalls: [Bool] = []
    var readError: AdapterError?
    var setDelay: UInt64 = 0
    var readDelay: UInt64 = 0

    init(candidates: [MeetingCandidate], states: [MuteState], applyOnSet: MuteState? = nil) {
        self.candidates = candidates
        self.states = states
        self.applyOnSet = applyOnSet
    }

    func probe() async -> [MeetingCandidate] { lock.withLock { candidates } }

    func readMuteState(_ id: String) async throws -> MuteState {
        if readDelay > 0 { try? await Task.sleep(nanoseconds: readDelay) }
        return try lock.withLock {
            if let readError { throw readError }
            return states.count > 1 ? states.removeFirst() : states[0]
        }
    }

    func setMuted(_ id: String, _ muted: Bool) async throws {
        if setDelay > 0 { try? await Task.sleep(nanoseconds: setDelay) }
        lock.withLock {
            setCalls.append(muted)
            if let applyOnSet { states = [applyOnSet] }
        }
    }
}

final class CoordinatorTests: XCTestCase {
    let meeting = MeetingCandidate(id: "m", tool: .teams, title: "M", isFrontmost: false)

    func coordinator(_ adapter: FakeAdapter) -> ActionCoordinator {
        ActionCoordinator(adapters: [adapter], pollInterval: 0.1, confirmTimeout: 0.3, sleep: { _ in })
    }

    func testUnmutedBecomesMuted() async {
        let adapter = FakeAdapter(candidates: [meeting], states: [.unmuted], applyOnSet: .muted)
        let outcome = await coordinator(adapter).handlePress()
        XCTAssertEqual(outcome, .confirmed(.muted, meeting))
        XCTAssertEqual(adapter.setCalls, [true])
    }

    func testMutedBecomesUnmuted() async {
        let adapter = FakeAdapter(candidates: [meeting], states: [.muted], applyOnSet: .unmuted)
        let outcome = await coordinator(adapter).handlePress()
        XCTAssertEqual(outcome, .confirmed(.unmuted, meeting))
        XCTAssertEqual(adapter.setCalls, [false])
    }

    func testUnknownStateDoesNothing() async {
        let adapter = FakeAdapter(candidates: [meeting], states: [.unknown])
        let outcome = await coordinator(adapter).handlePress()
        XCTAssertEqual(outcome, .failed(.stateUnknown, meeting))
        XCTAssertTrue(adapter.setCalls.isEmpty)
    }

    func testExternalChangeToDesiredIsConfirmedWithoutFlippingBack() async {
        let adapter = FakeAdapter(candidates: [meeting], states: [.unmuted, .muted])
        let outcome = await coordinator(adapter).handlePress()
        XCTAssertEqual(outcome, .confirmed(.muted, meeting))
        XCTAssertTrue(adapter.setCalls.isEmpty)
    }

    func testTimeoutSendsToggleOnlyOnce() async {
        let adapter = FakeAdapter(candidates: [meeting], states: [.unmuted])  // host blocks the change
        let outcome = await coordinator(adapter).handlePress()
        XCTAssertEqual(outcome, .failed(.timeout, meeting))
        XCTAssertEqual(adapter.setCalls, [true])
    }

    func testTargetFixedWhenStateChangesDuringWait() async {
        // unmuted → (set) → still unmuted → muted: desired stays muted
        let adapter = FakeAdapter(candidates: [meeting], states: [.unmuted, .unmuted, .unmuted, .muted])
        let outcome = await coordinator(adapter).handlePress()
        XCTAssertEqual(outcome, .confirmed(.muted, meeting))
        XCTAssertEqual(adapter.setCalls, [true])
    }

    func testMeetingLeft() async {
        let adapter = FakeAdapter(candidates: [meeting], states: [.unmuted])
        adapter.readError = .notInMeeting
        let outcome = await coordinator(adapter).handlePress()
        XCTAssertEqual(outcome, .failed(.meetingLeft, meeting))
    }

    func testNoMeetingAndAmbiguous() async {
        let none = FakeAdapter(candidates: [], states: [.unmuted])
        let noneOutcome = await coordinator(none).handlePress()
        XCTAssertEqual(noneOutcome, .failed(.noMeeting, nil))

        let other = MeetingCandidate(id: "n", tool: .teams, title: "N", isFrontmost: false)
        let two = FakeAdapter(candidates: [meeting, other], states: [.unmuted])
        let twoOutcome = await coordinator(two).handlePress()
        XCTAssertEqual(twoOutcome, .failed(.ambiguous([meeting, other]), nil))
        XCTAssertTrue(two.setCalls.isEmpty)
    }

    func testPreferredResolvesAmbiguity() async {
        let other = MeetingCandidate(id: "n", tool: .teams, title: "N", isFrontmost: false)
        let adapter = FakeAdapter(candidates: [meeting, other], states: [.muted], applyOnSet: .unmuted)
        let c = coordinator(adapter)
        await c.setPreferred("n")
        let outcome = await c.handlePress()
        XCTAssertEqual(outcome, .confirmed(.unmuted, other))
    }

    func testConcurrentPressIsBusyNotQueued() async {
        let adapter = FakeAdapter(candidates: [meeting], states: [.unmuted], applyOnSet: .muted)
        adapter.setDelay = 200_000_000
        let c = coordinator(adapter)
        async let first = c.handlePress()
        try? await Task.sleep(nanoseconds: 50_000_000)
        let second = await c.handlePress()
        let firstOutcome = await first
        XCTAssertEqual(second, .busy)
        XCTAssertEqual(firstOutcome, .confirmed(.muted, meeting))
        XCTAssertEqual(adapter.setCalls, [true])
    }

    func testConfirmationDeadlineIncludesReadTime() async {
        // Each read takes 0.2s and keeps returning the old state; the 0.3s deadline must still hold.
        let adapter = FakeAdapter(candidates: [meeting], states: [.unmuted])
        let c = ActionCoordinator(adapters: [adapter], pollInterval: 0.05, confirmTimeout: 0.3, readTimeout: 1)
        adapter.readDelay = 200_000_000
        let start = Date()
        let outcome = await c.handlePress()
        XCTAssertEqual(outcome, .failed(.timeout, meeting))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.2)  // two pre-reads (0.4s) + ~0.3s confirmation
        XCTAssertEqual(adapter.setCalls, [true])
    }

    func testHungReadTimesOut() async {
        let adapter = FakeAdapter(candidates: [meeting], states: [.unmuted])
        adapter.readDelay = 5_000_000_000
        let c = ActionCoordinator(adapters: [adapter], readTimeout: 0.2)
        let outcome = await c.handlePress()
        XCTAssertEqual(outcome, .failed(.timeout, meeting))
        XCTAssertTrue(adapter.setCalls.isEmpty)
    }
}

final class UpdateCheckTests: XCTestCase {
    private func release(tag: String = "v1.2.0", draft: Bool = false, prerelease: Bool = false,
                         assets: String = #"[{"name":"MuteButton-1.2.0.dmg","size":123,"browser_download_url":"https://github.com/x/y/releases/download/v1.2.0/MuteButton-1.2.0.dmg"}]"#) -> Data {
        Data(#"{"tag_name":"\#(tag)","draft":\#(draft),"prerelease":\#(prerelease),"body":"notes","assets":\#(assets)}"#.utf8)
    }

    func testVersionOrdering() {
        XCTAssertLessThan(AppVersion("0.9.9")!, AppVersion("0.10.0")!)
        XCTAssertLessThan(AppVersion("1.2")!, AppVersion("v1.2.1")!)
        XCTAssertEqual(AppVersion("1.2")!, AppVersion("1.2.0")!)
        XCTAssertNil(AppVersion("1.2-beta"))
        XCTAssertNil(AppVersion(""))
        XCTAssertNil(AppVersion("1..2"))
    }

    func testParsesLatestRelease() {
        let info = ReleaseInfo.parse(release())
        XCTAssertEqual(info?.version, AppVersion("1.2.0"))
        XCTAssertEqual(info?.dmgURL.lastPathComponent, "MuteButton-1.2.0.dmg")
        XCTAssertEqual(info?.dmgSize, 123)
    }

    func testRejectsUnusableReleases() {
        XCTAssertNil(ReleaseInfo.parse(release(draft: true)))
        XCTAssertNil(ReleaseInfo.parse(release(prerelease: true)))
        XCTAssertNil(ReleaseInfo.parse(release(tag: "latest")))
        XCTAssertNil(ReleaseInfo.parse(release(assets: #"[{"name":"MuteButton.zip","browser_download_url":"https://x/y.zip"}]"#)))
        XCTAssertNil(ReleaseInfo.parse(release(assets: #"[{"name":"a.dmg","browser_download_url":"http://x/a.dmg"}]"#)))
        XCTAssertNil(ReleaseInfo.parse(Data("not json".utf8)))
    }

    func testOnlyNewerReleaseCanApply() {
        let info = ReleaseInfo.parse(release())!
        XCTAssertEqual(UpdateCheck(installed: AppVersion("1.1.9")!, release: info).status, .available)
        XCTAssertTrue(UpdateCheck(installed: AppVersion("1.1.9")!, release: info).canApply)
        XCTAssertEqual(UpdateCheck(installed: AppVersion("1.2")!, release: info).status, .upToDate)
        XCTAssertEqual(UpdateCheck(installed: AppVersion("1.3.0")!, release: info).status, .ahead)
        XCTAssertFalse(UpdateCheck(installed: AppVersion("1.3.0")!, release: info).canApply)
    }
}

final class LogFileTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("LogFileTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func testAppendsUntilLimit() {
        let log = LogFile(url: dir.appendingPathComponent("events.log"), maxBytes: 10, keep: 2)
        log.append("abcd\n")
        log.append("efgh\n")
        XCTAssertEqual(read(log.url), "abcd\nefgh\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.rotatedURL(1).path))
    }

    func testRotatesAndKeepsGenerations() {
        let log = LogFile(url: dir.appendingPathComponent("events.log"), maxBytes: 10, keep: 2)
        for line in ["1111111\n", "2222222\n", "3333333\n", "4444444\n"] { log.append(line) }
        XCTAssertEqual(log.rotatedURL(1).lastPathComponent, "events.1.log")
        XCTAssertEqual(read(log.url), "4444444\n")
        XCTAssertEqual(read(log.rotatedURL(1)), "3333333\n")
        XCTAssertEqual(read(log.rotatedURL(2)), "2222222\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.rotatedURL(3).path))
    }

    func testOversizedLineIsStillWritten() {
        let log = LogFile(url: dir.appendingPathComponent("events.log"), maxBytes: 4, keep: 1)
        log.append("0123456789\n")
        XCTAssertEqual(read(log.url), "0123456789\n")
        log.append("x\n")
        XCTAssertEqual(read(log.url), "x\n")
        XCTAssertEqual(read(log.rotatedURL(1)), "0123456789\n")
    }

    func testKeepZeroDiscardsOldLog() {
        let log = LogFile(url: dir.appendingPathComponent("events.log"), maxBytes: 4, keep: 0)
        log.append("aaaa\n")
        log.append("b\n")
        XCTAssertEqual(read(log.url), "b\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.rotatedURL(1).path))
    }
}
