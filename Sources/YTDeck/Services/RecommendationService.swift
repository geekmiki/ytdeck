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
        try await InnerTube.related(videoID)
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
