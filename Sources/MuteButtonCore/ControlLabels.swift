import Foundation

/// Label rules for meeting toolbar controls (Japanese / English).
/// A mic button labelled "Unmute" means the mic is currently muted, and vice versa.
public enum ControlLabels {
    static let micContext = ["mic", "audio", "マイク", "オーディオ", "shift+m", "shift+a", "⇧m", "⇧a"]
    static let excluded = [
        "speaker", "スピーカー", "video", "ビデオ", "camera", "カメラ", "everyone", "全員", "all participants",
        "participant", "参加者", "notification", "通知", "chat", "チャット", "settings", "設定", "option", "オプション",
    ]
    static let unmuteWords = ["unmute", "ミュート解除", "ミュートを解除", "ミュートの解除", "turn on microphone", "マイクをオンにする"]
    static let muteWords = ["mute", "ミュート", "turn off microphone", "マイクをオフにする"]
    static let leaveWords = ["leave", "end meeting", "hang up", "退出", "ミーティングを終了", "会議を終了", "通話を終了"]

    /// The mic state implied by a control label, or nil when the label is not a mic toggle.
    public static func micState(fromLabel raw: String) -> MuteState? {
        let label = raw.lowercased()
        guard !label.isEmpty, !excluded.contains(where: label.contains) else { return nil }
        if unmuteWords.contains(where: label.contains) {
            return isMicLabel(label) ? .muted : nil
        }
        if muteWords.contains(where: label.contains) {
            return isMicLabel(label) ? .unmuted : nil
        }
        return nil
    }

    /// Classifies each accessibility attribute separately, then combines them conservatively:
    /// any excluded attribute or any disagreement disqualifies the control.
    public static func micState(fromLabels labels: [String]) -> MuteState? {
        let present = labels.map { $0.lowercased() }.filter { !$0.isEmpty }
        guard !present.contains(where: { label in excluded.contains(where: label.contains) }) else { return nil }
        let states = Set(present.compactMap { micState(fromLabel: $0) })
        guard let state = states.first else { return nil }
        return states.count == 1 ? state : .unknown
    }

    public static func isLeave(labels: [String]) -> Bool {
        labels.contains(where: isLeave)
    }

    public static func isLeave(_ raw: String) -> Bool {
        let label = raw.lowercased()
        return leaveWords.contains(where: label.contains)
    }

    private static func isMicLabel(_ label: String) -> Bool {
        if micContext.contains(where: label.contains) { return true }
        // Bare "Mute" / "Unmute" / "ミュート" / "ミュート解除" buttons, optionally followed by a shortcut hint.
        let head = label.split(whereSeparator: { "(（".contains($0) }).first.map(String.init) ?? label
        let bare = head.trimmingCharacters(in: .whitespaces)
        return ["mute", "unmute", "ミュート", "ミュート解除", "ミュートを解除"].contains(bare)
    }
}
