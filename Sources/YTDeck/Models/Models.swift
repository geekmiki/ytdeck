import Foundation

struct Channel: Codable, Hashable, Identifiable {
    var id: String          // UC… channel id
    var name: String
    var thumbnail: String?

    var url: URL { URL(string: "https://www.youtube.com/channel/\(id)")! }
}

/// A named group of channels (a FreeTube "profile").
struct ChannelGroup: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var channelIDs: [String]
}

struct Video: Codable, Hashable, Identifiable {
    var id: String          // 11-char video id
    var title: String
    var channelID: String
    var channelName: String
    var published: Date?
    var duration: Int?      // seconds
    var views: Int?
    var isShort: Bool = false
    var isLive: Bool = false
    /// Set for scheduled live streams and premieres that haven't started; the start time when known.
    var upcoming: Date? = nil

    var isUpcoming: Bool { upcoming.map { $0 > Date().addingTimeInterval(-600) } ?? false }

    var watchURL: URL { URL(string: "https://www.youtube.com/watch?v=\(id)")! }
    var thumbnailURL: URL { URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg")! }
}

struct WatchEntry: Codable, Hashable {
    var videoID: String
    var title: String
    var channelID: String
    var channelName: String
    var watchedAt: Date
}

enum Format {
    static func duration(_ s: Int?) -> String? {
        guard let s, s > 0 else { return nil }
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    static func views(_ v: Int?) -> String? {
        guard let v else { return nil }
        switch v {
        case 1_000_000_000...: return String(format: "%.1fB views", Double(v) / 1e9)
        case 1_000_000...: return String(format: "%.1fM views", Double(v) / 1e6)
        case 1_000...: return String(format: "%.0fK views", Double(v) / 1e3)
        default: return "\(v) views"
        }
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    static func ago(_ d: Date?) -> String? {
        guard let d else { return nil }
        return relative.localizedString(for: d, relativeTo: Date())
    }
}
