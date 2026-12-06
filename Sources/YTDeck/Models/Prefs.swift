import Foundation

/// UserDefaults keys shared by @AppStorage in views and by services.
enum PrefKey {
    static let maxHeight = "maxHeight"
    static let codec = "codec"
    static let preferHighFPS = "preferHighFPS"
    static let customFormat = "customFormat"
    static let hwdec = "hwdec"
    static let hideShorts = "hideShorts"
    static let hideWatched = "hideWatched"
    static let enrichWithYtdlp = "enrichWithYtdlp"
    static let prefetchOnHover = "prefetchOnHover"
    static let keepPlayerWarm = "keepPlayerWarm"
    static let refreshOnLaunch = "refreshOnLaunch"
    static let markWatchedOnPlay = "markWatchedOnPlay"
    static let mpvExtraArgs = "mpvExtraArgs"
    static let ytdlpExtraArgs = "ytdlpExtraArgs"
    static let mpvPath = "mpvPath"
    static let ytdlpPath = "ytdlpPath"
    static let cookiesBrowser = "cookiesBrowser"
    static let concurrency = "concurrency"
    static let tileSize = "tileSize"
    static let useFreeTubeHistory = "useFreeTubeHistory"
    static let miniStart = "mini.startInMini"
    static let miniCorner = "mini.corner"
    static let miniSize = "mini.size"
}

enum MiniCorner: String, CaseIterable, Identifiable {
    case topLeft = "top-left", topRight = "top-right", bottomLeft = "bottom-left", bottomRight = "bottom-right"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        }
    }
}

enum VideoCodec: String, CaseIterable, Identifiable {
    case any, avc1, vp9, av01
    var id: String { rawValue }
    var label: String {
        switch self {
        case .any: return "Any (best available)"
        case .avc1: return "H.264 (most compatible)"
        case .vp9: return "VP9"
        case .av01: return "AV1 (M3 and newer decode in hardware)"
        }
    }
}

enum Prefs {
    static let d = UserDefaults.standard

    static func registerDefaults() {
        d.register(defaults: [
            PrefKey.maxHeight: 1080,
            PrefKey.codec: VideoCodec.any.rawValue,
            PrefKey.preferHighFPS: true,
            PrefKey.customFormat: "",
            PrefKey.hwdec: true,
            PrefKey.hideShorts: true,
            PrefKey.hideWatched: false,
            PrefKey.enrichWithYtdlp: true,
            PrefKey.prefetchOnHover: true,
            PrefKey.keepPlayerWarm: true,
            PrefKey.refreshOnLaunch: true,
            PrefKey.markWatchedOnPlay: true,
            PrefKey.mpvExtraArgs: "",
            PrefKey.ytdlpExtraArgs: "",
            PrefKey.mpvPath: "",
            PrefKey.ytdlpPath: "",
            PrefKey.cookiesBrowser: "",
            PrefKey.concurrency: 8,
            PrefKey.tileSize: 280.0,
            PrefKey.useFreeTubeHistory: true,
        ])
        d.register(defaults: SponsorBlock.defaults)
        d.register(defaults: [PrefKey.miniStart: false, PrefKey.miniCorner: MiniCorner.bottomRight.rawValue, PrefKey.miniSize: 25])
    }

    static var miniStart: Bool { d.bool(forKey: PrefKey.miniStart) }
    static var miniCorner: String { MiniCorner(rawValue: d.string(forKey: PrefKey.miniCorner) ?? "")?.rawValue ?? MiniCorner.bottomRight.rawValue }
    static var miniSize: Int { min(60, max(10, d.integer(forKey: PrefKey.miniSize))) }

    /// A file shipped in the app's Resources, or in the source tree when run from `swift build`.
    static func resource(_ name: String) -> String? {
        let parts = name.split(separator: ".")
        if let p = Bundle.main.path(forResource: String(parts[0]), ofType: String(parts[1])) { return p }
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../Resources/\(name)").standardized.path
        return FileManager.default.fileExists(atPath: src) ? src : nil
    }

    static var maxHeight: Int { d.integer(forKey: PrefKey.maxHeight) }
    static var codec: VideoCodec { VideoCodec(rawValue: d.string(forKey: PrefKey.codec) ?? "") ?? .any }
    static var preferHighFPS: Bool { d.bool(forKey: PrefKey.preferHighFPS) }
    static var customFormat: String { (d.string(forKey: PrefKey.customFormat) ?? "").trimmingCharacters(in: .whitespaces) }
    static var hwdec: Bool { d.bool(forKey: PrefKey.hwdec) }
    static var hideShorts: Bool { d.bool(forKey: PrefKey.hideShorts) }
    static var enrichWithYtdlp: Bool { d.bool(forKey: PrefKey.enrichWithYtdlp) }
    static var prefetchOnHover: Bool { d.bool(forKey: PrefKey.prefetchOnHover) }
    static var keepPlayerWarm: Bool { d.bool(forKey: PrefKey.keepPlayerWarm) }
    static var refreshOnLaunch: Bool { d.bool(forKey: PrefKey.refreshOnLaunch) }
    static var markWatchedOnPlay: Bool { d.bool(forKey: PrefKey.markWatchedOnPlay) }
    static var mpvExtraArgs: [String] { splitArgs(d.string(forKey: PrefKey.mpvExtraArgs) ?? "") }
    static var ytdlpExtraArgs: [String] { splitArgs(d.string(forKey: PrefKey.ytdlpExtraArgs) ?? "") }
    static var cookiesBrowser: String { d.string(forKey: PrefKey.cookiesBrowser) ?? "" }
    static var useFreeTubeHistory: Bool { d.bool(forKey: PrefKey.useFreeTubeHistory) }
    static var concurrency: Int { max(1, d.integer(forKey: PrefKey.concurrency)) }

    /// The yt-dlp format selector built from the quality settings (unless overridden).
    static var formatSelector: String {
        if !customFormat.isEmpty { return customFormat }
        let h = maxHeight > 0 ? "[height<=\(maxHeight)]" : ""
        let c = codec == .any ? "" : "[vcodec^=\(codec.rawValue)]"
        var parts: [String] = []
        if !c.isEmpty { parts.append("bv*\(h)\(c)+ba") }
        parts.append("bv*\(h)+ba")
        parts.append("b\(h)")
        parts.append("b")
        return parts.joined(separator: "/")
    }

    /// Sort order for yt-dlp; puts high framerate ahead when wanted.
    static var formatSort: String? {
        var keys: [String] = []
        if maxHeight > 0 { keys.append("res:\(maxHeight)") }
        if preferHighFPS { keys.append("fps") }
        if codec != .any { keys.append("vcodec:\(codec == .avc1 ? "h264" : codec.rawValue)") }
        return keys.isEmpty || !customFormat.isEmpty ? nil : keys.joined(separator: ",")
    }

    /// Simple shell-like splitting honoring double and single quotes.
    static func splitArgs(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character? = nil, has = false
        for ch in s {
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch; has = true
            } else if ch.isWhitespace {
                if has || !cur.isEmpty { out.append(cur); cur = ""; has = false }
            } else {
                cur.append(ch)
            }
        }
        if has || !cur.isEmpty { out.append(cur) }
        return out
    }
}
