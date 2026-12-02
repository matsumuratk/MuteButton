import Foundation
import MuteButtonCore

/// Updates the installed app from the Git checkout it was built from, by running `tools/update.sh`
/// there. The build script records the checkout, commit and branch in Info.plist; a build made
/// outside Git has none, and updating is disabled. All state is read and changed on the main thread.
final class Updater {
    struct Source {
        let directory: URL
        let commit: String
        let branch: String
        var script: String { directory.appendingPathComponent("tools/update.sh").path }
    }

    enum State {
        case disabled(String)
        case idle
        case checking
        case checked(UpdateCheck)
        case applying
        case failed(String)
    }

    let source: Source?
    private(set) var state: State
    private static let automaticKey = "autoUpdate"
    static let logURL = EventLog.directory.appendingPathComponent("update.log")
    static let checkTimeout: TimeInterval = 90

    var automatic: Bool {
        get { UserDefaults.standard.bool(forKey: Self.automaticKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.automaticKey) }
    }

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        guard let dir = info["MBSourceDir"] as? String, !dir.isEmpty,
              let commit = info["MBSourceCommit"] as? String, !commit.isEmpty,
              let branch = info["MBSourceBranch"] as? String, !branch.isEmpty else {
            source = nil
            state = .disabled("Git 管理外のビルド")
            return
        }
        let source = Source(directory: URL(fileURLWithPath: dir), commit: commit, branch: branch)
        guard FileManager.default.fileExists(atPath: source.script) else {
            self.source = nil
            state = .disabled("取得元が見つかりません: \(dir)")
            return
        }
        self.source = source
        state = .idle
    }

    var installedCommit: String { source.map { String($0.commit.prefix(7)) } ?? "—" }

    var busy: Bool {
        switch state {
        case .checking, .applying: return true
        default: return false
        }
    }

    var statusText: String {
        switch state {
        case .disabled(let reason): return "無効（\(reason)）"
        case .idle: return "未確認"
        case .checking: return "確認中…"
        case .applying: return "更新中…（ビルド後に再起動します）"
        case .failed(let message): return "失敗: \(message)"
        case .checked(let check):
            switch check.status {
            case .upToDate: return "最新です"
            case .available where check.dirty:
                return "新しい版が\(check.count)件あります（取得元に未コミットの変更があるため更新できません）"
            case .available: return "新しい版が\(check.count)件あります（\(check.remoteCommit.prefix(7))）"
            case .ahead: return "この版はリモートより新しいです"
            case .diverged: return "リモートと履歴が分かれているため更新できません"
            }
        }
    }

    var pending: UpdateCheck? {
        if case .checked(let check) = state, check.canApply { return check }
        return nil
    }

    /// Fetches the tracked branch and compares it with the installed commit.
    func check(completion: @escaping (UpdateCheck?) -> Void = { _ in }) {
        guard let source, !busy else { return completion(nil) }
        state = .checking
        run(source, ["--check", source.commit], timeout: Self.checkTimeout) { [weak self] status, output, errors in
            guard let self else { return }
            if status == 0, let check = UpdateCheck.parse(output) {
                self.state = .checked(check)
                EventLog.shared.write("update check status=\(check.status.rawValue) count=\(check.count) dirty=\(check.dirty ? 1 : 0)")
                completion(check)
            } else {
                let message = Self.summarise(errors) ?? "確認に失敗しました（終了コード \(status)）"
                self.state = .failed(message)
                EventLog.shared.write("update check failed status=\(status)")
                completion(nil)
            }
        }
    }

    /// Fast-forwards the checkout, builds and installs. `install.sh` quits this app and opens the new
    /// build, so the script runs detached with its output in update.log, never in a pipe to this process.
    func apply() {
        guard let source, let check = pending, !busy else { return }
        state = .applying
        EventLog.shared.write("update apply from=\(installedCommit) to=\(check.remoteCommit.prefix(7))")
        try? FileManager.default.createDirectory(at: EventLog.directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: Self.logURL.path) {
            FileManager.default.createFile(atPath: Self.logURL.path, contents: nil)
        }
        guard let log = try? FileHandle(forWritingTo: Self.logURL) else {
            state = .failed("update.log を開けません")
            return
        }
        _ = try? log.seekToEnd()
        let process = Self.process(source, ["--apply", source.branch])
        process.standardOutput = log
        process.standardError = log
        process.terminationHandler = { [weak self] finished in
            try? log.close()
            // Reached only when the script stopped before install.sh replaced this app.
            let status = finished.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                self.state = status == 0 ? .idle : .failed(Self.describeApplyFailure(status))
                EventLog.shared.write("update apply finished status=\(status)")
            }
        }
        do {
            try process.run()
        } catch {
            try? log.close()
            state = .failed("更新を開始できません: \(error.localizedDescription)")
        }
    }

    static func describeApplyFailure(_ status: Int32) -> String {
        switch status {
        case 3: return "取得元のブランチが切り替わっています"
        case 4: return "取得元に未コミットの変更があります"
        case 5: return "早送りで取り込めません"
        default: return "ビルドまたはインストールに失敗しました（update.log を参照）"
        }
    }

    /// The script's `error=` line if present, otherwise the last line of its error output.
    private static func summarise(_ errors: String) -> String? {
        let lines = errors.split(whereSeparator: \.isNewline).map(String.init)
        if let line = lines.first(where: { $0.hasPrefix("error=") }) { return String(line.dropFirst(6)) }
        return lines.last.map { String($0.prefix(120)) }
    }

    private static func process(_ source: Source, _ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [source.script] + arguments
        process.currentDirectoryURL = source.directory
        return process
    }

    private func run(_ source: Source, _ arguments: [String], timeout: TimeInterval,
                     completion: @escaping (Int32, String, String) -> Void) {
        let process = Self.process(source, arguments)
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        DispatchQueue.global(qos: .utility).async {
            do {
                try process.run()
            } catch {
                DispatchQueue.main.async { completion(-1, "", error.localizedDescription) }
                return
            }
            let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
            // Drain both pipes before waiting so a full pipe cannot block the script.
            var errors = ""
            let drained = DispatchGroup()
            DispatchQueue.global(qos: .utility).async(group: drained) {
                errors = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            }
            let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            drained.wait()
            process.waitUntilExit()
            timer.cancel()
            DispatchQueue.main.async { completion(process.terminationStatus, output, errors) }
        }
    }
}
