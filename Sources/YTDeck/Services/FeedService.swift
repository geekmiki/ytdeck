import Foundation

/// Fetches the latest uploads for channels.
/// The channel RSS feed is the fast path (about 0.1 s per channel, includes dates);
/// yt-dlp then fills in durations and view counts in the background.
enum FeedService {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.httpMaximumConnectionsPerHost = 16
        return URLSession(configuration: c)
    }()

    static func fetchRSS(channel: Channel) async throws -> [Video] {
        let url = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(channel.id)")!
        let (data, resp) = try await session.data(from: url)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw ProcessError(message: "\(channel.name): HTTP \(http.statusCode)")
        }
        return RSSParser.parse(data, fallbackChannel: channel)
    }

    struct Enrichment { var duration: Int?; var views: Int?; var isLive: Bool; var upcoming: Date? }

    /// Durations and view counts for a channel's latest uploads, via yt-dlp's flat playlist mode.
    static func fetchYtdlpDetails(channel: Channel, count: Int = 20) async throws -> [String: Enrichment] {
        guard let ytdlp = Tools.ytdlp else { return [:] }
        let data = try await ProcessRunner.run(ytdlp, [
            "--flat-playlist", "-J", "--no-warnings", "--playlist-end", "\(count)",
            "https://www.youtube.com/channel/\(channel.id)/videos",
        ], timeout: 40)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = obj["entries"] as? [[String: Any]] else { return [:] }
        var out: [String: Enrichment] = [:]
        for e in entries {
            guard let id = e["id"] as? String else { continue }
            let status = e["live_status"] as? String
            let start = (e["release_timestamp"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            out[id] = Enrichment(
                duration: (e["duration"] as? NSNumber)?.intValue,
                views: (e["view_count"] as? NSNumber)?.intValue,
                isLive: status == "is_live",
                upcoming: status == "is_upcoming" ? (start ?? .distantFuture) : nil
            )
        }
        return out
    }
}

private final class RSSParser: NSObject, XMLParserDelegate {
    private var videos: [Video] = []
    private var inEntry = false
    private var text = ""
    private var cur: [String: String] = [:]
    private let fallback: Channel

    private static let iso = ISO8601DateFormatter()

    init(fallback: Channel) { self.fallback = fallback }

    static func parse(_ data: Data, fallbackChannel: Channel) -> [Video] {
        let p = XMLParser(data: data)
        let d = RSSParser(fallback: fallbackChannel)
        p.delegate = d
        p.parse()
        return d.videos
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attrs: [String: String] = [:]) {
        text = ""
        switch name {
        case "entry": inEntry = true; cur = [:]
        case "link" where inEntry: cur["link"] = attrs["href"]
        case "media:statistics" where inEntry: cur["views"] = attrs["views"]
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard inEntry else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "yt:videoId": cur["id"] = t
        case "yt:channelId": cur["channelId"] = t
        case "title": cur["title"] = t
        case "name": cur["author"] = t
        case "published": cur["published"] = t
        case "entry":
            inEntry = false
            guard let id = cur["id"] else { return }
            var channelID = cur["channelId"] ?? fallback.id
            if !channelID.hasPrefix("UC") { channelID = "UC" + channelID }
            videos.append(Video(
                id: id,
                title: cur["title"] ?? "",
                channelID: channelID,
                channelName: cur["author"] ?? fallback.name,
                published: cur["published"].flatMap { Self.iso.date(from: $0) },
                duration: nil,
                views: cur["views"].flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil },
                isShort: cur["link"]?.contains("/shorts/") ?? false
            ))
        default: break
        }
        text = ""
    }
}
