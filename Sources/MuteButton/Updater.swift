import AppKit
import Foundation
import MuteButtonCore
import Security

/// Updates the installed app from the latest GitHub release. The release build records the feed URL
/// in Info.plist (`MBUpdateFeed`); a development build has none, and updating is disabled.
///
/// Applying downloads the release DMG, checks that the app inside is signed with Developer ID by the
/// same team as this app and notarized, copies it next to this app, swaps the two bundles and relaunches.
/// Because the new build has the same signature, the Input Monitoring and Accessibility permissions stay.
/// All state is read and changed on the main thread.
final class Updater: @unchecked Sendable {
    enum State {
        case disabled(String)
        case idle
        case checking
        case checked(UpdateCheck)
        case installing(String)
        case failed(String)
    }

    struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static let bundleIdentifier = "jp.ex-ture.MuteButton"
    static let logURL = EventLog.directory.appendingPathComponent("update.log")
    static let checkTimeout: TimeInterval = 30
    private static let automaticKey = "autoUpdate"

    let feed: URL?
    let version: AppVersion?
    let build: String
    private let teamID: String?
    private(set) var state: State

    var automatic: Bool {
        get { UserDefaults.standard.bool(forKey: Self.automaticKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.automaticKey) }
    }

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        version = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
        build = info["CFBundleVersion"] as? String ?? "?"
        teamID = Self.signingTeam()
        let path = bundle.bundleURL.path
        guard let link = info["MBUpdateFeed"] as? String, let url = URL(string: link), version != nil else {
            feed = nil
            state = .disabled("開発用のビルド")
            return
        }
        feed = url
        if teamID == nil {
            state = .disabled("署名を確認できません")
        } else if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") {
            state = .disabled("アプリを「アプリケーション」フォルダに移してから起動してください")
        } else if !FileManager.default.isWritableFile(atPath: bundle.bundleURL.deletingLastPathComponent().path) {
            state = .disabled("インストール先に書き込めません")
        } else {
            state = .idle
        }
    }

    var enabled: Bool {
        if case .disabled = state { return false }
        return true
    }

    var busy: Bool {
        switch state {
        case .checking, .installing: return true
        default: return false
        }
    }

    var statusText: String {
        switch state {
        case .disabled(let reason): return "アップデート無効（\(reason)）"
        case .idle: return "未確認"
        case .checking: return "確認中…"
        case .installing(let step): return "更新中…（\(step)）"
        case .failed(let message): return "失敗: \(message)"
        case .checked(let check):
            switch check.status {
            case .upToDate: return "最新です"
            case .available: return "新しいバージョン \(check.release.version) があります"
            case .ahead: return "公開中の最新版（\(check.release.version)）より新しいバージョンです"
            }
        }
    }

    var pending: UpdateCheck? {
        if case .checked(let check) = state, check.canApply { return check }
        return nil
    }

    // MARK: - Check

    func check(completion: @escaping (UpdateCheck?) -> Void = { _ in }) {
        guard let feed, let version, enabled, !busy else { return completion(nil) }
        state = .checking
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.checkTimeout)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MuteButton/\(version)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let result: Result<UpdateCheck, Failure>
            if let error {
                result = .failure(Failure("通信できません（\(error.localizedDescription)）"))
            } else if status == 404 {
                result = .failure(Failure("公開されたリリースがありません"))
            } else if status != 200 {
                result = .failure(Failure("確認に失敗しました（HTTP \(status)）"))
            } else if let data, let release = ReleaseInfo.parse(data) {
                result = .success(UpdateCheck(installed: version, release: release))
            } else {
                result = .failure(Failure("リリースの情報を読み取れません"))
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let check):
                    self.state = .checked(check)
                    EventLog.shared.write("update check status=\(check.status.rawValue) latest=\(check.release.version)")
                    completion(check)
                case .failure(let failure):
                    self.state = .failed(failure.message)
                    EventLog.shared.write("update check failed http=\(status)")
                    completion(nil)
                }
            }
        }.resume()
    }

    // MARK: - Apply

    func apply() {
        guard let check = pending, let teamID, !busy else { return }
        let release = check.release
        let installed = Bundle.main.bundleURL
        state = .installing("ダウンロード")
        EventLog.shared.write("update apply from=\(version.map(String.init(describing:)) ?? "?") to=\(release.version)")
        Self.log("update to \(release.version) started (\(release.dmgURL.absoluteString))")
        Task.detached {
            do {
                try await Self.install(release, replacing: installed, teamID: teamID) { step in
                    DispatchQueue.main.async { self.state = .installing(step) }
                }
                await MainActor.run { Self.relaunch(oldBundleMovedTo: Self.oldURL(for: installed), app: installed) }
            } catch {
                let message = (error as? Failure)?.message ?? error.localizedDescription
                Self.log("failed: \(message)")
                await MainActor.run {
                    self.state = .failed(message)
                    EventLog.shared.write("update apply failed")
                }
            }
        }
    }

    private static func stagedURL(for app: URL) -> URL {
        app.deletingLastPathComponent().appendingPathComponent(".MuteButton-update.app")
    }

    private static func oldURL(for app: URL) -> URL {
        app.deletingLastPathComponent().appendingPathComponent(".MuteButton-old.app")
    }

    private static func install(_ release: ReleaseInfo, replacing app: URL, teamID: String,
                                progress: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        let work = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent("update", isDirectory: true)
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let (downloaded, response) = try await URLSession.shared.download(from: release.dmgURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure("ダウンロードに失敗しました（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        let dmg = work.appendingPathComponent("MuteButton.dmg")
        try fm.moveItem(at: downloaded, to: dmg)
        log("downloaded \((try? fm.attributesOfItem(atPath: dmg.path)[.size] as? Int) ?? 0) bytes")

        progress("検証")
        let mount = work.appendingPathComponent("mount", isDirectory: true)
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        let source = mount.appendingPathComponent("MuteButton.app")
        guard fm.fileExists(atPath: source.path) else { throw Failure("DMG に MuteButton.app がありません") }
        try verify(source, teamID: teamID, version: release.version)

        progress("インストール")
        let staged = stagedURL(for: app), old = oldURL(for: app)
        try? fm.removeItem(at: staged)
        try? fm.removeItem(at: old)
        try run("/usr/bin/ditto", [source.path, staged.path])
        try verify(staged, teamID: teamID, version: release.version)

        // The running bundle can be renamed; the process keeps its open executable.
        do {
            try fm.moveItem(at: app, to: old)
        } catch {
            try? fm.removeItem(at: staged)
            throw Failure("現在のアプリを移動できません（\(error.localizedDescription)）")
        }
        do {
            try fm.moveItem(at: staged, to: app)
        } catch {
            try? fm.moveItem(at: old, to: app)
            try? fm.removeItem(at: staged)
            throw Failure("新しいアプリを配置できません（\(error.localizedDescription)）")
        }
        log("installed \(release.version) at \(app.path)")
    }

    /// Requires a valid Developer ID signature by `teamID`, notarization, the app's identifier, and the release's version.
    static func verify(_ app: URL, teamID: String, version: AppVersion) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure("署名を読み取れません")
        }
        let text = """
            identifier "\(bundleIdentifier)" and anchor apple generic \
            and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
            and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
            and certificate leaf[subject.OU] = "\(teamID)" and notarized
            """
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure("署名の条件を作成できません")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else {
            throw Failure("署名または公証を確認できません（\(status)）")
        }
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let found = (info?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init), found == version else {
            throw Failure("DMG のバージョンがリリースと一致しません")
        }
    }

    /// Opens the new build after this process exits, then removes the old bundle.
    @MainActor private static func relaunch(oldBundleMovedTo old: URL, app: URL) {
        log("relaunching")
        EventLog.shared.write("update installed, relaunching")
        let script = #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; rm -rf "$2"; open "$3""#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier), old.path, app.path]
        do {
            try process.run()
        } catch {
            log("could not start relaunch helper: \(error.localizedDescription)")
        }
        NSApp.terminate(nil)
    }

    // MARK: - Helpers

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            log("\(URL(fileURLWithPath: tool).lastPathComponent) \(arguments.first ?? "") failed: \(output)")
            throw Failure("\(URL(fileURLWithPath: tool).lastPathComponent) が失敗しました（終了コード \(process.terminationStatus)）")
        }
        return output
    }

    private static func signingTeam() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static let logQueue = DispatchQueue(label: "MuteButton.update-log")

    static func log(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        logQueue.async {
            try? FileManager.default.createDirectory(at: EventLog.directory, withIntermediateDirectories: true)
            let data = Data("\(stamp) \(line)\n".utf8)
            if let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: logURL)
            }
        }
    }
}
