import Foundation

/// A dotted numeric version such as `1.2.3`. A leading `v` (as in Git tags) is ignored.
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespaces)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...4).contains(parts.count), parts.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
        self.parts = parts.map { $0! }
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        for i in 0..<max(lhs.parts.count, rhs.parts.count) {
            let l = i < lhs.parts.count ? lhs.parts[i] : 0
            let r = i < rhs.parts.count ? rhs.parts[i] : 0
            if l != r { return l < r }
        }
        return false
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }

    public var description: String { parts.map(String.init).joined(separator: ".") }
}

/// The latest published release, read from the GitHub `releases/latest` API.
public struct ReleaseInfo: Equatable, Sendable {
    public var version: AppVersion
    public var tag: String
    public var dmgURL: URL
    public var dmgSize: Int
    public var notes: String

    public init(version: AppVersion, tag: String, dmgURL: URL, dmgSize: Int, notes: String) {
        self.version = version
        self.tag = tag
        self.dmgURL = dmgURL
        self.dmgSize = dmgSize
        self.notes = notes
    }

    /// Returns nil for drafts, pre-releases, tags that are not versions, and releases without a DMG.
    public static func parse(_ data: Data) -> ReleaseInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["draft"] as? Bool != true, json["prerelease"] as? Bool != true,
              let tag = json["tag_name"] as? String, let version = AppVersion(tag),
              let assets = json["assets"] as? [[String: Any]] else { return nil }
        for asset in assets {
            guard let name = asset["name"] as? String, name.lowercased().hasSuffix(".dmg"),
                  let link = asset["browser_download_url"] as? String, let url = URL(string: link),
                  url.scheme == "https" else { continue }
            return ReleaseInfo(version: version, tag: tag, dmgURL: url, dmgSize: asset["size"] as? Int ?? 0,
                               notes: json["body"] as? String ?? "")
        }
        return nil
    }
}

/// Compares the installed version with the latest release.
public struct UpdateCheck: Equatable, Sendable {
    public enum Status: String, Sendable {
        case upToDate = "up-to-date"
        case available
        /// The installed build is newer than the latest release (for example, a release not published yet).
        case ahead
    }

    public var status: Status
    public var release: ReleaseInfo

    public init(installed: AppVersion, release: ReleaseInfo) {
        self.release = release
        if release.version > installed {
            status = .available
        } else if release.version < installed {
            status = .ahead
        } else {
            status = .upToDate
        }
    }

    public var canApply: Bool { status == .available }
}
