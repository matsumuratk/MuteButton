import AppKit
import ApplicationServices
import MuteButtonCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let remote = RemoteInput()
    private let feedback = FeedbackPlayer()
    private let output = AudioOutputMonitor()
    private let meet = MeetBridge()
    private let updater = Updater()
    private lazy var teams = AXMeetingAdapter(tool: .teams, bundleIDs: ["com.microsoft.teams2", "com.microsoft.teams"])
    private lazy var zoom = AXMeetingAdapter(tool: .zoom, bundleIDs: ["us.zoom.xos"])
    private lazy var coordinator = ActionCoordinator(adapters: [teams, zoom, meet])

    private var statusItem: NSStatusItem!
    private var processing = false
    private var confirmed: MuteState = .unknown
    private var target: MeetingCandidate?
    private var lastResult = "まだ操作していません"
    private var candidates: [MeetingCandidate] = []
    private var preferredID: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.quitIfAlreadyRunning() { return }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()

        remote.onPress = { [weak self] in self?.pressed() }
        remote.onChange = { [weak self] in self?.updateIcon() }
        output.onChange = { [weak self] in
            guard let self else { return }
            EventLog.shared.write("output changed")
            self.lastResult = "出力先が変わりました: \(self.output.currentDeviceName)"
        }
        output.start()
        BrowserIntegration.install()
        meet.start()

        teams.prepare()
        zoom.prepare()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            for adapter in [self.teams, self.zoom] where adapter.handles(bundleID: app.bundleIdentifier) {
                // Give the app time to open its windows before enabling web accessibility.
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { adapter.prepare() }
            }
        }

        // Keeps Teams meeting windows' accessibility trees built so a press does not hit an empty first scan.
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.teams.prepare()
            self?.zoom.prepare()
        }

        // Automatic updates: first check shortly after launch, then periodically.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstUpdateCheckDelay) { [weak self] in self?.automaticUpdateCheck() }
        Timer.scheduledTimer(withTimeInterval: Self.updateCheckInterval, repeats: true) { [weak self] _ in
            self?.automaticUpdateCheck()
        }

        if !RemoteInput.accessGranted { _ = RemoteInput.requestAccess() }
        remote.start()
        EventLog.shared.write("launch")
    }

    /// Only one instance may hold the remote and the Meet socket. A second launch (for example, opening the
    /// app again from the DMG) tells the user where the running one is and quits.
    private static func quitIfAlreadyRunning() -> Bool {
        let me = NSRunningApplication.current
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me.processIdentifier && !$0.isTerminated }
        guard let other = others.first else { return false }
        let alert = NSAlert()
        alert.messageText = "MuteButton は既に起動しています"
        alert.informativeText = "メニューバーのアイコンから操作してください。\n起動中のアプリ: \(other.bundleURL?.path ?? "—")"
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        NSApp.terminate(nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        remote.stop()  // releases the seized remote
    }

    // MARK: - Updates

    static let firstUpdateCheckDelay: TimeInterval = 60
    static let updateCheckInterval: TimeInterval = 6 * 60 * 60
    static let updateRetryDelay: TimeInterval = 10 * 60

    private func automaticUpdateCheck() {
        guard updater.automatic, updater.enabled else { return }
        updater.check { [weak self] check in
            if check?.canApply == true { self?.applyUpdateWhenIdle() }
        }
    }

    /// Installing quits and relaunches the app, so an automatic update waits until no meeting is joined.
    private func applyUpdateWhenIdle() {
        guard updater.automatic, updater.pending != nil else { return }
        installIfNoMeeting { [weak self] installed in
            if !installed { self?.retryUpdateLater() }
        }
    }

    private func retryUpdateLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.updateRetryDelay) { [weak self] in self?.applyUpdateWhenIdle() }
    }

    /// Starts the pending update only while no press is being handled and no meeting is joined.
    private func installIfNoMeeting(_ completion: @escaping (Bool) -> Void) {
        guard updater.pending != nil, !processing else { return completion(false) }
        Task {
            let meetings = await coordinator.probeAll()
            await MainActor.run {
                if meetings.isEmpty, !self.processing {
                    self.updater.apply()
                    completion(true)
                } else {
                    completion(false)
                }
            }
        }
    }

    // MARK: - URL commands

    /// `mutebutton://update/check` checks for an update, and `mutebutton://update/install` checks and installs
    /// it if one is available and no meeting is joined. The same as the menu items, for scripted testing.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { handle(url) }
    }

    private func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "mutebutton", url.host?.lowercased() == "update" else {
            return EventLog.shared.write("url ignored")
        }
        let command = url.path.lowercased()
        EventLog.shared.write("url command=update\(command)")
        switch command {
        case "/check":
            updater.check()
        case "/install":
            updater.check { [weak self] check in
                guard let self, check?.canApply == true else { return }
                self.installIfNoMeeting { installed in
                    if !installed {
                        self.lastResult = "会議中のためアップデートを延期しました"
                        EventLog.shared.write("update deferred reason=meeting-or-busy")
                    }
                }
            }
        default:
            EventLog.shared.write("url ignored")
        }
    }

    // MARK: - Press handling

    private func pressed() {
        guard !processing else {
            lastResult = "処理中のため押下を無視しました"
            return
        }
        processing = true
        updateIcon()
        Task {
            let outcome = await coordinator.handlePress()
            await MainActor.run { self.finish(outcome) }
        }
    }

    private func finish(_ outcome: Outcome) {
        processing = false
        switch outcome {
        case .busy:
            lastResult = "処理中のため押下を無視しました"
        case let .confirmed(state, meeting):
            confirmed = state
            target = meeting
            lastResult = "\(meeting.tool.displayName): \(state == .muted ? "ミュートON" : "ミュートOFF") を確認"
            feedback.play(state == .muted ? .muteOn : .muteOff)
            EventLog.shared.write("confirmed tool=\(meeting.tool.rawValue) target=\(EventLog.anonymise(meeting.id)) state=\(state.rawValue)")
        case let .failed(reason, meeting):
            confirmed = .unknown
            target = meeting
            if case let .ambiguous(list) = reason { candidates = list }
            lastResult = Self.describe(reason)
            if reason == .noMeeting, !AXIsProcessTrusted() {
                lastResult += "（アクセシビリティ未許可のため Teams / Zoom は検出対象外）"
            }
            feedback.play(.error)
            EventLog.shared.write("failed tool=\(meeting?.tool.rawValue ?? "-") target=\(meeting.map { EventLog.anonymise($0.id) } ?? "-") code=\(reason.code)")
        }
        updateIcon()
    }

    static func describe(_ reason: FailureReason) -> String {
        switch reason {
        case .noMeeting: return "参加中の会議が見つかりません"
        case .ambiguous(let list): return "対象が\(list.count)件あり決められません。メニューから選択してください"
        case .stateUnknown: return "マイク状態を読み取れません（操作していません）"
        case .meetingLeft: return "対象の会議が終了・退出しました"
        case .timeout: return "切替を確認できませんでした（ホストの制限などの可能性）"
        case .permission: return "アクセシビリティの許可が必要です"
        case .adapter(let code): return "操作に失敗しました（\(code)）"
        }
    }

    private func updateIcon() {
        let symbol: String
        if processing {
            symbol = "ellipsis.circle"
        } else if !remote.connected {
            symbol = "mic.badge.xmark"
        } else {
            switch confirmed {
            case .muted: symbol = "mic.slash.fill"
            case .unmuted: symbol = "mic.fill"
            case .unknown: symbol = "mic"
            }
        }
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "MuteButton")
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        teams.prepare()  // no-op once enabled; covers accessibility granted after launch
        zoom.prepare()
        let suppression: String
        switch remote.suppression {
        case .seized: suppression = "音量操作の抑止: 有効"
        case .failed(let code): suppression = String(format: "音量操作の抑止: 不可 (0x%08X)", UInt32(bitPattern: code))
        case .none: suppression = "音量操作の抑止: —"
        }
        info(menu, remote.connected ? "AB Shutter3: 接続中" : "AB Shutter3: 未接続")
        info(menu, suppression)
        info(menu, "入力監視: \(RemoteInput.accessGranted ? "許可済み" : "未許可")")
        info(menu, "アクセシビリティ: \(AXIsProcessTrusted() ? "許可済み" : "未許可")")
        let browsers = meet.connectedBrowsers
        info(menu, "Meet拡張: \(browsers.isEmpty ? "未接続" : browsers.joined(separator: ", "))")
        info(menu, "出力先: \(output.currentDeviceName)")
        menu.addItem(.separator())
        info(menu, "対象: \(target.map { "\($0.tool.displayName) — \($0.title)" } ?? "—")")
        let state = confirmed == .muted ? "ミュートON" : confirmed == .unmuted ? "ミュートOFF" : "不明"
        info(menu, "確認済みの状態: \(state)")
        info(menu, lastResult)
        menu.addItem(.separator())

        let choose = NSMenuItem(title: "操作対象を選択", action: nil, keyEquivalent: "")
        let chooseMenu = NSMenu()
        let auto = NSMenuItem(title: "自動", action: #selector(selectCandidate(_:)), keyEquivalent: "")
        auto.target = self
        auto.state = preferredID == nil ? .on : .off
        chooseMenu.addItem(auto)
        for candidate in candidates {
            let item = NSMenuItem(title: "\(candidate.tool.displayName) — \(candidate.title)", action: #selector(selectCandidate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = candidate.id
            item.state = preferredID == candidate.id ? .on : .off
            chooseMenu.addItem(item)
        }
        chooseMenu.addItem(.separator())
        chooseMenu.addItem(action("会議を再検出", #selector(refreshCandidates)))
        choose.submenu = chooseMenu
        menu.addItem(choose)

        let volume = NSMenuItem(title: "確認音の音量", action: nil, keyEquivalent: "")
        let volumeMenu = NSMenu()
        let slider = NSSlider(value: Double(feedback.volume), minValue: 0, maxValue: 1, target: self, action: #selector(volumeChanged(_:)))
        slider.frame = NSRect(x: 16, y: 4, width: 180, height: 24)
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 212, height: 32))
        holder.addSubview(slider)
        let sliderItem = NSMenuItem()
        sliderItem.view = holder
        volumeMenu.addItem(sliderItem)
        volumeMenu.addItem(action("「ミュートON」を再生", #selector(testOn)))
        volumeMenu.addItem(action("「ミュートOFF」を再生", #selector(testOff)))
        volumeMenu.addItem(action("エラー音を再生", #selector(testError)))
        volume.submenu = volumeMenu
        menu.addItem(volume)

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let update = NSMenuItem(title: "アップデート", action: nil, keyEquivalent: "")
        let updateMenu = NSMenu()
        info(updateMenu, "バージョン \(version)（ビルド \(updater.build)）")
        info(updateMenu, updater.statusText)
        if updater.enabled {
            updateMenu.addItem(.separator())
            let check = action("アップデートを確認", #selector(checkForUpdates))
            check.isEnabled = !updater.busy
            updateMenu.addItem(check)
            if let pending = updater.pending {
                updateMenu.addItem(action("バージョン \(pending.release.version) をインストールして再起動", #selector(installUpdate)))
            }
            let automatic = action("自動アップデート", #selector(toggleAutomaticUpdate))
            automatic.state = updater.automatic ? .on : .off
            updateMenu.addItem(automatic)
        }
        updateMenu.addItem(action("更新ログを表示", #selector(showUpdateLog)))
        update.submenu = updateMenu
        menu.addItem(update)

        let login = action("ログイン時に起動", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(action("入力監視の設定を開く", #selector(openInputMonitoring)))
        menu.addItem(action("アクセシビリティの許可を求める", #selector(requestAccessibility)))
        menu.addItem(action("ボタン入力を再接続", #selector(restartRemote)))
        menu.addItem(action("Meet 拡張をインストール…", #selector(showMeetExtension)))
        menu.addItem(action("Teams / Zoom の画面構造を記録", #selector(dumpAX)))
        menu.addItem(action("ログを表示", #selector(showLogs)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "MuteButton を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func info(_ menu: NSMenu, _ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func selectCandidate(_ sender: NSMenuItem) {
        preferredID = sender.representedObject as? String
        let id = preferredID
        Task { await coordinator.setPreferred(id) }
    }

    @objc private func refreshCandidates() {
        Task {
            let found = await coordinator.probeAll()
            await MainActor.run {
                self.candidates = found
                self.lastResult = "参加中の会議: \(found.count)件"
            }
        }
    }

    @objc private func volumeChanged(_ sender: NSSlider) {
        feedback.volume = sender.floatValue
    }

    @objc private func testOn() { feedback.play(.muteOn) }
    @objc private func testOff() { feedback.play(.muteOff) }
    @objc private func testError() { feedback.play(.error) }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            lastResult = "ログイン項目の変更に失敗: \(error.localizedDescription)"
        }
    }

    @objc private func checkForUpdates() {
        updater.check()
    }

    @objc private func installUpdate() {
        updater.apply()
    }

    @objc private func toggleAutomaticUpdate() {
        updater.automatic.toggle()
        if updater.automatic { automaticUpdateCheck() }
    }

    @objc private func showUpdateLog() {
        if FileManager.default.fileExists(atPath: Updater.logURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([Updater.logURL])
        } else {
            NSWorkspace.shared.open(EventLog.directory)
        }
    }

    @objc private func openInputMonitoring() {
        _ = RemoteInput.requestAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }

    @objc private func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    @objc private func restartRemote() {
        remote.start()
    }

    @objc private func showMeetExtension() {
        BrowserIntegration.install()
        let path = BrowserIntegration.extensionDirectory.path
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)

        let browser = BrowserIntegration.installedBrowser
        let name = browser?.name ?? "Chrome"
        let page = browser?.extensionsPage ?? "chrome://extensions"
        let alert = NSAlert()
        alert.messageText = "Meet 拡張を \(name) に追加する"
        alert.informativeText = """
            拡張のフォルダの場所をクリップボードにコピーしました。

            1. \(name) の拡張機能ページ（\(page)）で、右上の「デベロッパー モード」をオンにする
            2. 「パッケージ化されていない拡張機能を読み込む」をクリックする
            3. 開いた画面で ⌘⇧G を押し、⌘V で貼り付けて return を押す
            4. 「選択」をクリックする

            フォルダ: \(path)
            追加した拡張は「MuteButton Meet Bridge」と表示されます。
            """
        alert.addButton(withTitle: browser == nil ? "フォルダを表示" : "\(name) の拡張機能ページを開く")
        alert.addButton(withTitle: "閉じる")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let browser, let url = URL(string: page) {
            NSWorkspace.shared.open([url], withApplicationAt: browser.url, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([BrowserIntegration.extensionDirectory])
        }
    }

    @objc private func dumpAX() {
        guard AXIsProcessTrusted() else {
            lastResult = "アクセシビリティの許可が必要です"
            return requestAccessibility()
        }
        let teams = self.teams
        let zoom = self.zoom
        DispatchQueue.global(qos: .userInitiated).async {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let url = EventLog.directory.appendingPathComponent("ax-dump-\(stamp).txt")
            let text = teams.dump() + "\n" + zoom.dump()
            try? text.write(to: url, atomically: true, encoding: .utf8)
            DispatchQueue.main.async {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    @objc private func showLogs() {
        NSWorkspace.shared.open(EventLog.directory)
    }
}
