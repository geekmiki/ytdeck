import Foundation

struct ChannelInfo: Codable, Hashable {
    var id: String
    var name: String
    var avatar: String?
    var banner: String?
    var subscribers: String?    // "21.5M subscribers"
    var videoCount: String?     // "1.8K videos"
    var description: String?
}

struct PlaylistInfo: Codable, Hashable, Identifiable {
    var id: String              // PL… / OL… / UU…
    var title: String
    var channelID: String = ""
    var channelName: String = ""
    var thumbnail: String?
    var videoCount: String?     // "19 videos"
    var description: String?
    var url: URL { URL(string: "https://www.youtube.com/playlist?list=\(id)")! }
}

/// A page of results plus the token for the next page, if any.
struct VideoPage {
    var videos: [Video]
    var channels: [ChannelInfo] = []
    var playlists: [PlaylistInfo] = []
    var continuation: String?
}

enum ChannelTab: String, CaseIterable, Identifiable {
    case videos, shorts, live
    var id: String { rawValue }
    var label: String { self == .live ? "Live" : rawValue.capitalized }
    /// Tab selector for the browse endpoint.
    var params: String {
        switch self {
        case .videos: return "EgZ2aWRlb3PyBgQKAjoA"
        case .shorts: return "EgZzaG9ydHPyBgUKA5oBAA=="
        case .live: return "EgdzdHJlYW1z8gYECgJ6AA=="
        }
    }
}

/// Calls YouTube's own web client API (the one youtube.com uses, signed out) for search,
/// channel pages and related videos. Responses are large nested JSON; we pull out video items
/// wherever they appear rather than relying on the exact page layout, which changes often.
enum InnerTube {
    private static let client: [String: Any] = [
        "clientName": "WEB", "clientVersion": "2.20251201.01.00", "hl": "en", "gl": "US",
    ]

    static func post(_ endpoint: String, _ body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var b = body
        b["context"] = ["client": client]
        req.httpBody = try JSONSerialization.data(withJSONObject: b)
        let (data, resp) = try await FeedService.session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw ProcessError(message: "YouTube returned HTTP \(http.statusCode)")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProcessError(message: "Unexpected response from YouTube")
        }
        return obj
    }

    // MARK: Endpoints

    static func search(_ query: String, params: String? = nil, continuation: String? = nil) async throws -> VideoPage {
        var request: [String: Any] = ["query": query]
        if let params { request["params"] = params }
        let root = try await post("search", continuation.map { ["continuation": $0] } ?? request)
        let body: Any = continuation == nil ? (root["contents"] ?? [:]) : (root["onResponseReceivedCommands"] ?? [:])
        var videos = collect("videoRenderer", in: body).compactMap(parseVideoRenderer)
        videos += collect("lockupViewModel", in: body).compactMap { parseLockup($0) }
        let channels = collect("channelRenderer", in: body).compactMap(parseChannelRenderer)
        let playlists = collect("lockupViewModel", in: body).compactMap(parsePlaylistLockup)
        return VideoPage(videos: dedupe(videos), channels: channels, playlists: playlists, continuation: nextToken(in: body))
    }

    static func related(_ videoID: String) async throws -> [Video] {
        let root = try await post("next", ["videoId": videoID])
        let secondary = ((root["contents"] as? [String: Any])?["twoColumnWatchNextResults"] as? [String: Any])?["secondaryResults"] ?? [:]
        return collect("lockupViewModel", in: secondary).compactMap { parseLockup($0) }
    }

    /// One page of a channel tab. The first call (no continuation) also returns the channel's header.
    static func channel(_ id: String, tab: ChannelTab, continuation: String? = nil) async throws -> (ChannelInfo?, VideoPage) {
        let root = try await post("browse", continuation.map { ["continuation": $0] } ?? ["browseId": id, "params": tab.params])
        let body: Any = continuation == nil ? (root["contents"] ?? [:]) : (root["onResponseReceivedActions"] ?? [:])
        let info = continuation == nil ? parseChannelHeader(root, id: id) : nil
        var videos: [Video]
        if tab == .shorts {
            videos = collect("shortsLockupViewModel", in: body).compactMap(parseShort)
        } else {
            videos = collect("lockupViewModel", in: body).compactMap { parseLockup($0) }
            videos += collect("videoRenderer", in: body).compactMap(parseVideoRenderer)
        }
        // Items on a channel page belong to that channel even when the byline lists collaborators.
        let name = info?.name
        for i in videos.indices {
            videos[i].channelID = id
            if let name { videos[i].channelName = name }
        }
        return (info, VideoPage(videos: dedupe(videos), continuation: nextToken(in: body)))
    }

    /// One page of a playlist. The first call (no continuation) also returns its header.
    static func playlist(_ id: String, continuation: String? = nil) async throws -> (PlaylistInfo?, VideoPage) {
        let root = try await post("browse", continuation.map { ["continuation": $0] } ?? ["browseId": "VL" + id])
        let body: Any = continuation == nil ? (root["contents"] ?? [:]) : (root["onResponseReceivedActions"] ?? [:])
        var videos = collect("lockupViewModel", in: body).compactMap { parseLockup($0) }
        videos += collect("playlistVideoRenderer", in: body).compactMap(parseVideoRenderer)
        var info: PlaylistInfo?
        if continuation == nil, let md = (root["metadata"] as? [String: Any])?["playlistMetadataRenderer"] as? [String: Any] {
            let header = root["header"] ?? [:]
            var owner = "", ownerID = ""
            if let raw = try? JSONSerialization.data(withJSONObject: header), let hs = String(data: raw, encoding: .utf8) {
                if let r = hs.range(of: #"UC[\w-]{22}"#, options: .regularExpression) { ownerID = String(hs[r]) }
            }
            for part in collect("metadataParts", in: header) {
                if let t = text(part["text"]), t.hasPrefix("by ") { owner = String(t.dropFirst(3)) }
            }
            if owner.isEmpty { owner = videos.first.map(\.channelName) ?? "" }
            info = PlaylistInfo(id: id, title: md["title"] as? String ?? id, channelID: ownerID, channelName: owner,
                                thumbnail: videos.first.map { $0.thumbnailURL.absoluteString },
                                videoCount: nil, description: md["description"] as? String)
            if let raw = try? JSONSerialization.data(withJSONObject: header), let hs = String(data: raw, encoding: .utf8),
               let r = hs.range(of: #""content":"[\d,.]+[KM]? videos""#, options: .regularExpression) {
                info?.videoCount = String(hs[r]).components(separatedBy: "\"").dropLast().last
            }
        }
        return (info, VideoPage(videos: dedupe(videos), continuation: nextToken(in: body)))
    }

    // MARK: Parsing

    static func parsePlaylistLockup(_ it: [String: Any]) -> PlaylistInfo? {
        guard it["contentType"] as? String == "LOCKUP_CONTENT_TYPE_PLAYLIST", let id = it["contentId"] as? String,
              let md = (it["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any] else { return nil }
        let rows = (((md["metadata"] as? [String: Any])?["contentMetadataViewModel"] as? [String: Any])?["metadataRows"] as? [[String: Any]]) ?? []
        let parts = rows.flatMap { r in ((r["metadataParts"] as? [[String: Any]]) ?? []).compactMap { text($0["text"]) } }
        let thumb = collect("thumbnailViewModel", in: it["contentImage"] ?? [:]).first
            .flatMap { ((($0["image"] as? [String: Any])?["sources"] as? [[String: Any]])?.last?["url"] as? String) }
        let count = collect("thumbnailBadgeViewModel", in: it["contentImage"] ?? [:]).compactMap { $0["text"] as? String }
            .first { $0.contains("video") || $0.contains("lesson") || $0.contains("episode") }
        let owner = parts.first { $0 != "Playlist" && !$0.contains("View full playlist") && !$0.hasPrefix("Updated") } ?? ""
        return PlaylistInfo(id: id, title: text(md["title"]) ?? id, channelID: firstChannelID(in: md), channelName: owner,
                            thumbnail: thumb, videoCount: count)
    }

    static func collect(_ key: String, in node: Any) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func walk(_ n: Any) {
            if let d = n as? [String: Any] {
                for (k, v) in d {
                    if k == key, let o = v as? [String: Any] { out.append(o) } else { walk(v) }
                }
            } else if let a = n as? [Any] {
                a.forEach(walk)
            }
        }
        walk(node)
        return out
    }

    private static func dedupe(_ v: [Video]) -> [Video] {
        var seen = Set<String>()
        return v.filter { seen.insert($0.id).inserted }
    }

    private static func nextToken(in node: Any) -> String? {
        // The token sits at continuationEndpoint.continuationCommand, or deeper inside a
        // commandExecutorCommand on playlist pages.
        // Newer playlist pages use a view model with an "on item shown" trigger instead.
        if let item = collect("continuationItemRenderer", in: node).last,
           let t = collect("continuationCommand", in: item).first?["token"] as? String { return t }
        return tokens(in: node).last
    }

    /// Every continuationCommand token in the tree, including nested ones that collect() skips.
    private static func tokens(in node: Any) -> [String] {
        var out: [String] = []
        func walk(_ n: Any) {
            if let d = n as? [String: Any] {
                if let c = d["continuationCommand"] as? [String: Any], let t = c["token"] as? String { out.append(t) }
                d.values.forEach(walk)
            } else if let a = n as? [Any] { a.forEach(walk) }
        }
        walk(node)
        return out
    }

    private static func text(_ o: Any?) -> String? {
        guard let d = o as? [String: Any] else { return nil }
        if let s = d["simpleText"] as? String { return s }
        if let s = d["content"] as? String { return s }
        if let runs = d["runs"] as? [[String: Any]] { return runs.compactMap { $0["text"] as? String }.joined() }
        return nil
    }

    private static func firstChannelID(in o: Any) -> String {
        guard let raw = try? JSONSerialization.data(withJSONObject: o), let s = String(data: raw, encoding: .utf8),
              let r = s.range(of: #"UC[\w-]{22}"#, options: .regularExpression) else { return "" }
        return String(s[r])
    }

    static func parseLockup(_ it: [String: Any]) -> Video? {
        guard it["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO", let id = it["contentId"] as? String,
              let md = (it["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any] else { return nil }
        let rows = (((md["metadata"] as? [String: Any])?["contentMetadataViewModel"] as? [String: Any])?["metadataRows"] as? [[String: Any]]) ?? []
        let parts = rows.flatMap { r in
            ((r["metadataParts"] as? [[String: Any]]) ?? []).compactMap { text($0["text"]) }
        }
        // Rows mix the byline with "1.2M views" / "3 days ago"; on channel pages there is no byline.
        let meta = parts.filter { parseCount($0) != nil || parseAgo($0) != nil }
        let byline = parts.first { parseCount($0) == nil && parseAgo($0) == nil }
        let badges = collect("thumbnailBadgeViewModel", in: it["contentImage"] ?? [:]).compactMap { $0["text"] as? String }
        return Video(
            id: id, title: text(md["title"]) ?? "", channelID: firstChannelID(in: it), channelName: byline ?? "",
            published: meta.compactMap(parseAgo).first,
            duration: badges.compactMap(parseClock).first,
            views: meta.compactMap(parseCount).first,
            isShort: false, isLive: badges.contains { $0.uppercased().contains("LIVE") }
        )
    }

    static func parseVideoRenderer(_ v: [String: Any]) -> Video? {
        guard let id = v["videoId"] as? String else { return nil }
        let owner = (v["ownerText"] ?? v["longBylineText"]) as? [String: Any]
        let ownerID = ((((owner?["runs"] as? [[String: Any]])?.first?["navigationEndpoint"] as? [String: Any])?["browseEndpoint"]
            as? [String: Any])?["browseId"] as? String) ?? firstChannelID(in: owner ?? [:])
        let badgeLabels = collect("metadataBadgeRenderer", in: v["badges"] ?? []).compactMap { $0["label"] as? String }
        let live = badgeLabels.contains { $0.uppercased() == "LIVE" }
            || (text(v["viewCountText"])?.contains("watching") ?? false)
            || collect("thumbnailOverlayTimeStatusRenderer", in: v["thumbnailOverlays"] ?? []).contains { ($0["style"] as? String) == "LIVE" }
        return Video(
            id: id, title: text(v["title"]) ?? "", channelID: ownerID, channelName: text(owner) ?? "",
            published: text(v["publishedTimeText"]).flatMap(parseAgo),
            duration: text(v["lengthText"]).flatMap(parseClock),
            views: text(v["viewCountText"]).flatMap(parseCount),
            isShort: false, isLive: live
        )
    }

    static func parseShort(_ s: [String: Any]) -> Video? {
        let entity = s["entityId"] as? String ?? ""
        let reel = collect("reelWatchEndpoint", in: s["onTap"] ?? [:]).first?["videoId"] as? String
        let fromEntity = entity.hasPrefix("shorts-shelf-item-") ? String(entity.dropFirst("shorts-shelf-item-".count)) : nil
        guard let id = reel ?? fromEntity, id.count == 11 else { return nil }
        let overlay = (s["overlayMetadata"] as? [String: Any])
        let title = text(overlay?["primaryText"]) ?? (s["accessibilityText"] as? String)?.components(separatedBy: ", ").first ?? entity
        return Video(id: id, title: title, channelID: "", channelName: "", published: nil, duration: nil,
                     views: text(overlay?["secondaryText"]).flatMap(parseCount), isShort: true)
    }

    private static func parseChannelRenderer(_ c: [String: Any]) -> ChannelInfo? {
        guard let id = c["channelId"] as? String else { return nil }
        let thumbs = ((c["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]) ?? []
        var avatar = thumbs.last?["url"] as? String
        if let a = avatar, a.hasPrefix("//") { avatar = "https:" + a }
        // YouTube shows the @handle where the subscriber count used to be; keep whichever says "subscribers".
        let candidates = [text(c["subscriberCountText"]), text(c["videoCountText"])].compactMap { $0 }
        return ChannelInfo(id: id, name: text(c["title"]) ?? id, avatar: avatar,
                           subscribers: candidates.first { $0.contains("subscriber") },
                           videoCount: nil, description: text(c["descriptionSnippet"]))
    }

    private static func parseChannelHeader(_ root: [String: Any], id: String) -> ChannelInfo? {
        let md = (root["metadata"] as? [String: Any])?["channelMetadataRenderer"] as? [String: Any]
        let header = root["header"] ?? [:]
        var subs: String?, count: String?
        for row in collect("metadataParts", in: header) {
            if let s = text(row["text"]) {
                if s.contains("subscriber") { subs = s }
                if s.hasSuffix("videos") || s.hasSuffix("video") { count = s }
            }
        }
        // The header keeps metadata parts in arrays, which collect() skips; scan the JSON text as a fallback.
        if subs == nil || count == nil,
           let raw = try? JSONSerialization.data(withJSONObject: header), let s = String(data: raw, encoding: .utf8) {
            func grab(_ pattern: String) -> String? {
                guard let r = s.range(of: pattern, options: .regularExpression) else { return nil }
                return String(s[r]).components(separatedBy: "\"").dropLast().last
            }
            subs = subs ?? grab(#""content":"[^"]*subscribers""#)
            count = count ?? grab(#""content":"[^"]*videos""#)
        }
        let avatar = (((md?["avatar"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String)
        let banner = collect("imageBannerViewModel", in: header).first
            .flatMap { ((($0["image"] as? [String: Any])?["sources"] as? [[String: Any]])?.last?["url"] as? String) }
        guard let name = md?["title"] as? String else { return nil }
        return ChannelInfo(id: id, name: name, avatar: avatar, banner: banner, subscribers: subs,
                           videoCount: count, description: md?["description"] as? String)
    }

    // MARK: Text helpers

    static func parseClock(_ s: String) -> Int? {
        let comps = s.split(separator: ":")
        let p = comps.compactMap { Int($0) }
        guard p.count >= 2, p.count == comps.count else { return nil }
        return p.reduce(0) { $0 * 60 + $1 }
    }

    static func parseCount(_ s: String) -> Int? {
        guard s.lowercased().contains("view") || s.range(of: #"^[\d.,]+[KMB]?$"#, options: .regularExpression) != nil else { return nil }
        let t = s.components(separatedBy: " ").first?.replacingOccurrences(of: ",", with: "") ?? ""
        guard let last = t.last else { return nil }
        let mult: Double = ["K": 1e3, "M": 1e6, "B": 1e9][String(last).uppercased()] ?? 1
        let num = mult == 1 ? t : String(t.dropLast())
        guard let v = Double(num) else { return nil }
        return Int(v * mult)
    }

    static func parseAgo(_ s: String) -> Date? {
        // "18h ago", "3w ago", "2 days ago", "1mo ago", "Streamed 2 years ago"
        guard s.contains("ago"), let r = s.range(of: #"(\d+)\s*([a-z]+)"#, options: .regularExpression) else { return nil }
        let m = String(s[r])
        let n = Double(m.prefix { $0.isNumber }) ?? 0
        let unit = m.drop { $0.isNumber || $0 == " " }
        let secs: Double
        switch true {
        case unit.hasPrefix("mo"): secs = 30 * 86400
        case unit.hasPrefix("mi"): secs = 60
        case unit.hasPrefix("s"): secs = 1
        case unit.hasPrefix("h"): secs = 3600
        case unit.hasPrefix("d"): secs = 86400
        case unit.hasPrefix("w"): secs = 7 * 86400
        case unit.hasPrefix("y"): secs = 365 * 86400
        case unit.hasPrefix("m"): secs = 60
        default: return nil
        }
        return Date().addingTimeInterval(-n * secs)
    }
}
