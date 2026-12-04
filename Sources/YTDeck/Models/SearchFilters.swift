import Foundation

/// YouTube's search filters. They travel to YouTube as a small protobuf in the request's `params`
/// (the same value youtube.com puts in `&sp=`). Signed out, YouTube pads thin result sets with
/// older or longer videos, so `matches(_:)` re-checks each result locally.
struct SearchFilters: Codable, Equatable {
    enum UploadDate: Int, Codable, CaseIterable, Identifiable {
        case any = 0, hour = 1, today = 2, week = 3, month = 4, year = 5
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .any: return "Any time"
            case .hour: return "Last hour"
            case .today: return "Today"
            case .week: return "This week"
            case .month: return "This month"
            case .year: return "This year"
            }
        }
        var maxAge: TimeInterval? {
            switch self {
            case .any: return nil
            case .hour: return 3600
            case .today: return 86400
            case .week: return 7 * 86400
            case .month: return 31 * 86400
            case .year: return 366 * 86400
            }
        }
    }

    enum Kind: Int, Codable, CaseIterable, Identifiable {
        case all = 0, video = 1, channel = 2, playlist = 3, movie = 4
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .all: return "All"
            case .video: return "Videos"
            case .channel: return "Channels"
            case .playlist: return "Playlists"
            case .movie: return "Movies"
            }
        }
    }

    enum Duration: Int, Codable, CaseIterable, Identifiable {
        case any = 0, short = 1, long = 2, medium = 3
        static var ordered: [Duration] { [.any, .short, .medium, .long] }
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .any: return "Any length"
            case .short: return "Under 4 minutes"
            case .medium: return "4–20 minutes"
            case .long: return "Over 20 minutes"
            }
        }
        func contains(_ seconds: Int) -> Bool {
            switch self {
            case .any: return true
            case .short: return seconds < 240
            case .medium: return seconds >= 240 && seconds <= 1200
            case .long: return seconds > 1200
            }
        }
    }

    /// Feature flags; the raw value is the protobuf field number.
    enum Feature: Int, Codable, CaseIterable, Identifiable {
        case live = 8, k4 = 14, hd = 4, hdr = 25, subtitles = 5, creativeCommons = 6
        case vr360 = 15, vr180 = 26, threeD = 7, location = 23
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .live: return "Live"
            case .k4: return "4K"
            case .hd: return "HD"
            case .hdr: return "HDR"
            case .subtitles: return "Subtitles/CC"
            case .creativeCommons: return "Creative Commons"
            case .vr360: return "360°"
            case .vr180: return "VR180"
            case .threeD: return "3D"
            case .location: return "Location"
            }
        }
    }

    enum Sort: Int, Codable, CaseIterable, Identifiable {
        case relevance = 0, popularity = 3, newest = 100
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .relevance: return "Relevance"
            case .popularity: return "Popularity"
            case .newest: return "Upload date"
            }
        }
    }

    var uploadDate: UploadDate = .any
    var kind: Kind = .all
    var duration: Duration = .any
    var features: Set<Feature> = []
    var sort: Sort = .relevance

    var isDefault: Bool { self == SearchFilters() }

    /// The base64 protobuf for the `params` field, or nil when no filter is set.
    var params: String? {
        var inner = Data()
        if uploadDate != .any { inner += Self.field(1, uploadDate.rawValue) }
        if kind != .all { inner += Self.field(2, kind.rawValue) }
        if duration != .any { inner += Self.field(3, duration.rawValue) }
        for f in features.sorted(by: { $0.rawValue < $1.rawValue }) { inner += Self.field(f.rawValue, 1) }
        var outer = Data()
        // YouTube no longer honours its own "upload date" sort, so newest-first is done locally.
        if sort == .popularity { outer += Self.field(1, sort.rawValue) }
        if !inner.isEmpty { outer += Self.varint(2 << 3 | 2) + Self.varint(inner.count) + inner }
        return outer.isEmpty ? nil : outer.base64EncodedString()
    }

    func matches(_ v: Video) -> Bool {
        if let maxAge = uploadDate.maxAge, !features.contains(.live) {
            // Allow slack: YouTube's "3 days ago" style dates are rounded.
            guard let p = v.published, Date().timeIntervalSince(p) <= maxAge * 1.5 + 3600 else { return false }
        }
        if duration != .any, let d = v.duration, !duration.contains(d) { return false }
        if features.contains(.live), !v.isLive { return false }
        return true
    }

    private static func varint(_ value: Int) -> Data {
        var n = UInt64(value), out = Data()
        repeat {
            var b = UInt8(n & 0x7F)
            n >>= 7
            if n != 0 { b |= 0x80 }
            out.append(b)
        } while n != 0
        return out
    }

    private static func field(_ number: Int, _ value: Int) -> Data { varint(number << 3) + varint(value) }
}
