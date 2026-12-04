import Foundation

struct Recommendation: Codable, Hashable, Identifiable {
    var video: Video
    var reason: String      // title of the watched video that led here
    var score: Double
    var id: String { video.id }
}

/// Builds YouTube-style recommendations from watch history.
///
/// 1. Seeds: the 30 most recently watched videos (YTDeck history plus FreeTube's, if present).
/// 2. Candidates: each seed's "up next" list from YouTube's watch-next endpoint.
///    Signed out, those lists mix real related videos with generic trending filler.
/// 3. Ranking: how often and how high a candidate appears across seeds (recent seeds count more),
///    times how well its title matches your history's keywords (TF-IDF), plus a bonus for channels
///    you watch. Filler shares no keywords with your history, so it sinks.
/// 4. Variety: repeated channels and repeated seeds are penalised so one topic can't take over.
enum RecommendationService {
    struct Seed { var id, title, channelID: String; var watchedAt: Date }

    static let seedCount = 30
    static let resultCount = 60

    // MARK: Seeds

    static func seeds(history: [WatchEntry], includeFreeTube: Bool) -> [Seed] {
        var all = history.map { Seed(id: $0.videoID, title: $0.title, channelID: $0.channelID, watchedAt: $0.watchedAt) }
        if includeFreeTube { all += freeTubeHistory() }
        all.sort { $0.watchedAt > $1.watchedAt }
        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted }
    }

    static var freeTubeHistoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/FreeTube/history.db")
    }

    static func freeTubeHistory() -> [Seed] {
        guard let text = try? String(contentsOf: freeTubeHistoryURL, encoding: .utf8) else { return [] }
        var byID: [String: Seed] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  o["$$deleted"] as? Bool != true,
                  (o["type"] as? String ?? "video") == "video",
                  let id = o["videoId"] as? String else { continue }
            let ms = (o["timeWatched"] as? NSNumber)?.doubleValue ?? Double(o["timeWatched"] as? String ?? "") ?? 0
            byID[id] = Seed(id: id, title: o["title"] as? String ?? "", channelID: o["authorId"] as? String ?? "",
                            watchedAt: Date(timeIntervalSince1970: ms / 1000))
        }
        return Array(byID.values)
    }

    // MARK: Related videos

    private struct CacheEntry: Codable { var fetched: Date; var items: [Video] }
    private static var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YTDeck/related-cache.json")
    }

    static func loadCache() -> [String: (Date, [Video])] {
        guard let d = try? Data(contentsOf: cacheURL),
              let c = try? JSONDecoder().decode([String: CacheEntry].self, from: d) else { return [:] }
        return c.mapValues { ($0.fetched, $0.items) }
    }

    static func saveCache(_ c: [String: (Date, [Video])]) {
        let enc = c.mapValues { CacheEntry(fetched: $0.0, items: $0.1) }
        if let d = try? JSONEncoder().encode(enc) { try? d.write(to: cacheURL, options: .atomic) }
    }

    /// The "up next" list YouTube shows beside a video.
    static func fetchRelated(_ videoID: String) async throws -> [Video] {
        var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/next?prettyPrint=false")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": "2.20251201.01.00", "hl": "en", "gl": "US"]],
            "videoId": videoID,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await FeedService.session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let secondary = ((root["contents"] as? [String: Any])?["twoColumnWatchNextResults"] as? [String: Any])?["secondaryResults"] ?? [:]
        var out: [Video] = []
        for item in collect("lockupViewModel", in: secondary) {
            if let v = parseLockup(item) { out.append(v) }
        }
        return out
    }

    private static func collect(_ key: String, in node: Any) -> [[String: Any]] {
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

    private static func parseLockup(_ it: [String: Any]) -> Video? {
        guard it["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO", let id = it["contentId"] as? String,
              let md = (it["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any] else { return nil }
        let title = (md["title"] as? [String: Any])?["content"] as? String ?? ""
        let rows = (((md["metadata"] as? [String: Any])?["contentMetadataViewModel"] as? [String: Any])?["metadataRows"] as? [[String: Any]]) ?? []
        let parts: [[String]] = rows.map { r in
            ((r["metadataParts"] as? [[String: Any]]) ?? []).compactMap { ($0["text"] as? [String: Any])?["content"] as? String }
        }
        let channelName = parts.first?.first ?? ""
        let meta = parts.count > 1 ? parts[1] : []

        // Channel id: the first UC… id in the item (from the avatar/channel link).
        var channelID = ""
        if let raw = try? JSONSerialization.data(withJSONObject: it), let s = String(data: raw, encoding: .utf8),
           let r = s.range(of: #"UC[\w-]{22}"#, options: .regularExpression) {
            channelID = String(s[r])
        }
        let badges = collect("thumbnailBadgeViewModel", in: it["contentImage"] ?? [:]).compactMap { $0["text"] as? String }
        let isLive = badges.contains { $0.uppercased().contains("LIVE") }
        return Video(
            id: id, title: title, channelID: channelID, channelName: channelName,
            published: meta.compactMap(parseAgo).first,
            duration: badges.compactMap(parseClock).first,
            views: meta.compactMap(parseCount).first,
            isShort: false, isLive: isLive
        )
    }

    static func parseClock(_ s: String) -> Int? {
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count >= 2, p.count == s.split(separator: ":").count else { return nil }
        return p.reduce(0) { $0 * 60 + $1 }
    }

    static func parseCount(_ s: String) -> Int? {
        let t = s.replacingOccurrences(of: " views", with: "").replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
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

    // MARK: Ranking

    private static let stopwords: Set<String> = Set("""
    the and for with you your this that from are was what how why who all new not but have has can his her its our out one two \
    get got just more most into over than then them they their there when will about after before video official full part \
    episode les des une pour avec dans sur pas est que qui par plus vous nous ses aux mon mes ton tes son una los las del por con \
    der die das und mit ist ein eine
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))

    static func tokens(_ s: String) -> Set<String> {
        var out = Set<String>()
        s.lowercased().enumerateSubstrings(in: s.lowercased().startIndex..., options: .byWords) { w, _, _, _ in
            guard let w, w.count >= 3, !stopwords.contains(w), Int(w) == nil else { return }
            out.insert(w)
        }
        return out
    }

    static func rank(seeds: [Seed], related: [String: [Video]], exclude: Set<String>,
                     subscribed: Set<String>, hidden: Set<String>, hiddenChannels: Set<String>) -> [Recommendation] {
        // Keyword profile and channel affinity from history, recent seeds weighted more.
        var profile: [String: Double] = [:], affinity: [String: Double] = [:]
        for (i, s) in seeds.enumerated() {
            let w = exp(-Double(i) / 15)
            for t in tokens(s.title) { profile[t, default: 0] += w }
            affinity[s.channelID, default: 0] += w
        }
        let pool = related.values.flatMap { $0 }
        var df: [String: Double] = [:]
        for v in pool { for t in tokens(v.title) { df[t, default: 0] += 1 } }
        let n = Double(max(pool.count, 1))

        struct Cand { var video: Video; var co = 0.0; var bestSeed = ""; var bestSeedWeight = 0.0 }
        var cands: [String: Cand] = [:]
        for (i, s) in seeds.enumerated() {
            let w = exp(-Double(i) / 15)
            for (pos, v) in (related[s.id] ?? []).enumerated() {
                if exclude.contains(v.id) || hidden.contains(v.id) || hiddenChannels.contains(v.channelID) || v.isLive { continue }
                var c = cands[v.id] ?? Cand(video: v)
                let contrib = w / (1 + Double(pos) * 0.08)
                c.co += contrib
                if contrib > c.bestSeedWeight { c.bestSeedWeight = contrib; c.bestSeed = s.title }
                cands[v.id] = c
            }
        }

        var scored: [(Cand, Double)] = cands.values.map { c in
            let sim = tokens(c.video.title).reduce(0.0) { $0 + (profile[$1] ?? 0) * log(1 + n / (1 + (df[$1] ?? 0))) }
            let aff = (affinity[c.video.channelID] ?? 0) + (subscribed.contains(c.video.channelID) ? 0.5 : 0)
            return (c, c.co * (0.2 + sim) + 2 * aff)
        }
        scored.removeAll { $0.1 < 0.5 }
        scored.sort { $0.1 > $1.1 }

        // Greedy pick with variety penalties.
        var out: [Recommendation] = []
        var perChannel: [String: Int] = [:], perSeed: [String: Int] = [:]
        var remaining = scored
        while out.count < resultCount, !remaining.isEmpty {
            var bestIdx = 0, bestAdj = -Double.infinity
            for (i, (c, s)) in remaining.enumerated() {
                let adj = s * pow(0.45, Double(perChannel[c.video.channelName] ?? 0)) * pow(0.75, Double(perSeed[c.bestSeed] ?? 0))
                if adj > bestAdj { bestAdj = adj; bestIdx = i }
                if i > 200 { break }   // list is sorted; deep entries can't win
            }
            let (c, s) = remaining.remove(at: bestIdx)
            perChannel[c.video.channelName, default: 0] += 1
            perSeed[c.bestSeed, default: 0] += 1
            out.append(Recommendation(video: c.video, reason: c.bestSeed, score: s))
        }
        return out
    }
}
