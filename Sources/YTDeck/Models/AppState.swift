import AppKit
import Foundation
import SwiftUI

enum SidebarItem: Hashable {
    case feed
    case recommendations
    case history
    case search
    case playlist(String)
    case group(String)
    case channel(String)
}

@MainActor
final class AppState: ObservableObject {
    @Published var channels: [Channel] = []
    @Published var groups: [ChannelGroup] = []
    @Published var videos: [Video] = []
    @Published var history: [WatchEntry] = []
    @Published var watched: Set<String> = []

    @Published var isRefreshing = false
    @Published var refreshProgress: (done: Int, total: Int) = (0, 0)
    @Published var lastRefresh: Date?
    @Published var failedChannels: [String] = []
    @Published var playingID: String?
    @Published var errorMessage: String?

    // Navigation. Any channel, subscribed or not, opens as .channel(id).
    @Published var selection: SidebarItem? = .feed {
        didSet {
            guard oldValue != selection, let old = oldValue, !navigatingBack else { return }
            backStack.append(old)
            if backStack.count > 50 { backStack.removeFirst() }
        }
    }
    @Published private(set) var backStack: [SidebarItem] = []
    private var navigatingBack = false
    /// Names and headers of channels seen in search results or opened pages.
    @Published var channelInfo: [String: ChannelInfo] = [:]
    @Published var playlistInfo: [String: PlaylistInfo] = [:]

    // YouTube search
    @Published var searchQuery = ""
    @Published var searchResults: [Video] = []
    @Published var searchChannels: [ChannelInfo] = []
    @Published var searchPlaylists: [PlaylistInfo] = []
    @Published var isSearching = false
    @Published var searchFilters = SearchFilters()
    private var searchToken: String?

    /// Results after the local re-check of the filters, in the chosen order.
    var filteredSearchResults: [Video] {
        let f = searchFilters
        var v = searchResults.filter(f.matches)
        if f.sort == .newest { v.sort { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) } }
        return v
    }

    func setSearchFilters(_ f: SearchFilters) {
        guard f != searchFilters else { return }
        searchFilters = f
        if !searchQuery.isEmpty { search(searchQuery) }
    }
    private var searchTask: Task<Void, Never>?

    @Published var recommendations: [Recommendation] = []
    @Published var isRecommending = false
    @Published var recommendationsUpdated: Date?
    @Published var hiddenVideos: Set<String> = []
    @Published var hiddenChannels: Set<String> = []

    private var refreshTask: Task<Void, Never>?
    private var recommendTask: Task<Void, Never>?

    init() {
        load()
        // Test hook: `YTDeck --play <videoID | search:<q> | channel:<UC id> | playlist:<id> | playall:<id> | back>` drives the running app.
        MPVController.shared.onPlaybackFailed = { [weak self] video, reason in
            self?.errorMessage = "“\(video.title)” can't be played: \(reason). Details are in ~/Library/Logs/YTDeck-mpv.log."
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("local.ytdeck.play"), object: nil, queue: .main) { [weak self] n in
            guard let id = n.object as? String else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                if id.hasPrefix("search:") { return self.search(String(id.dropFirst(7))) }
                if id.hasPrefix("playlist:") { return self.openPlaylist(PlaylistInfo(id: String(id.dropFirst(9)), title: "Playlist")) }
                if id.hasPrefix("playall:") {
                    let pid = String(id.dropFirst(8))
                    Task {
                        let m = PlaylistPageModel(playlistID: pid)
                        await m.loadAll(limit: 40)
                        if m.videos.isEmpty, let (_, p) = try? await InnerTube.playlist(pid) { m.videos = p.videos }
                        self.playAll(m.videos.filter { !$0.isLive })
                    }
                    return
                }
                if id.hasPrefix("channel:") { return self.openChannel(id: String(id.dropFirst(8)), name: "") }
                if id == "back" { return self.goBack() }
                let v = self.videos.first { $0.id == id } ?? Video(id: id, title: id, channelID: "", channelName: "", published: nil)
                self.play(v)
            }
        }
    }

    // MARK: Persistence

    private struct Snapshot: Codable {
        var channels: [Channel]
        var groups: [ChannelGroup]
        var videos: [Video]
        var lastRefresh: Date?
    }

    private static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YTDeck", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private static var libraryURL: URL { dir.appendingPathComponent("library.json") }
    private static var historyURL: URL { dir.appendingPathComponent("history.json") }
    private static var recsURL: URL { dir.appendingPathComponent("recommendations.json") }

    private struct RecSnapshot: Codable {
        var items: [Recommendation]
        var updated: Date?
        var hiddenVideos: Set<String>
        var hiddenChannels: Set<String>
    }

    private func load() {
        let dec = JSONDecoder()
        if let d = try? Data(contentsOf: Self.libraryURL), let s = try? dec.decode(Snapshot.self, from: d) {
            channels = s.channels; groups = s.groups; videos = s.videos; lastRefresh = s.lastRefresh
        }
        if let d = try? Data(contentsOf: Self.historyURL), let h = try? dec.decode([WatchEntry].self, from: d) {
            history = h
            watched = Set(h.map(\.videoID))
        }
        if let d = try? Data(contentsOf: Self.recsURL), let r = try? dec.decode(RecSnapshot.self, from: d) {
            recommendations = r.items; recommendationsUpdated = r.updated
            hiddenVideos = r.hiddenVideos; hiddenChannels = r.hiddenChannels
        }
    }

    private func saveLibrary() {
        let s = Snapshot(channels: channels, groups: groups, videos: videos, lastRefresh: lastRefresh)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: Self.libraryURL, options: .atomic) }
    }

    private func saveRecommendations() {
        let r = RecSnapshot(items: recommendations, updated: recommendationsUpdated,
                            hiddenVideos: hiddenVideos, hiddenChannels: hiddenChannels)
        if let d = try? JSONEncoder().encode(r) { try? d.write(to: Self.recsURL, options: .atomic) }
    }

    // MARK: Recommendations

    var hasFreeTubeHistory: Bool {
        FileManager.default.fileExists(atPath: RecommendationService.freeTubeHistoryURL.path)
    }

    /// Rebuilds recommendations. Each seed's related list is cached for 12 hours unless `force`.
    func updateRecommendations(force: Bool = false) {
        recommendTask?.cancel()
        recommendTask = Task { await doRecommend(force: force) }
    }

    private func doRecommend(force: Bool) async {
        let seeds = Array(RecommendationService.seeds(history: history, includeFreeTube: Prefs.useFreeTubeHistory)
            .prefix(RecommendationService.seedCount))
        guard !seeds.isEmpty else { recommendations = []; return }
        isRecommending = true
        defer { isRecommending = false }

        var cache = RecommendationService.loadCache()
        let stale = seeds.filter { s in
            guard !force, let c = cache[s.id] else { return true }
            return Date().timeIntervalSince(c.0) > 12 * 3600
        }
        await withTaskGroup(of: (String, [Video]?).self) { g in
            var it = stale.makeIterator()
            for _ in 0..<8 { if let s = it.next() { g.addTask { (s.id, try? await RecommendationService.fetchRelated(s.id)) } } }
            for await (id, vids) in g {
                if let vids, !vids.isEmpty { cache[id] = (Date(), vids) }
                if let s = it.next() { g.addTask { (s.id, try? await RecommendationService.fetchRelated(s.id)) } }
            }
        }
        if Task.isCancelled { return }
        let seedIDs = Set(seeds.map(\.id))
        cache = cache.filter { seedIDs.contains($0.key) }
        RecommendationService.saveCache(cache)

        let allWatched = watched.union(RecommendationService.seeds(history: [], includeFreeTube: Prefs.useFreeTubeHistory).map(\.id))
        recommendations = RecommendationService.rank(
            seeds: seeds,
            related: cache.mapValues { $0.1 },
            exclude: allWatched.union(videos.map(\.id)),
            subscribed: Set(channels.map(\.id)),
            hidden: hiddenVideos,
            hiddenChannels: hiddenChannels
        )
        recommendationsUpdated = Date()
        Log.info("recommendations: \(recommendations.count) from \(seeds.count) seeds (\(stale.count) fetched)")
        saveRecommendations()
    }

    func notInterested(_ video: Video) {
        hiddenVideos.insert(video.id)
        recommendations.removeAll { $0.video.id == video.id }
        saveRecommendations()
    }

    func dontRecommendChannel(_ video: Video) {
        guard !video.channelID.isEmpty else { return notInterested(video) }
        hiddenChannels.insert(video.channelID)
        recommendations.removeAll { $0.video.channelID == video.channelID }
        saveRecommendations()
    }

    func subscribe(to video: Video) {
        subscribe(id: video.channelID, name: video.channelName, avatar: channelInfo[video.channelID]?.avatar)
    }

    private func saveHistory() {
        if let d = try? JSONEncoder().encode(history) { try? d.write(to: Self.historyURL, options: .atomic) }
    }

    // MARK: Subscriptions

    var hasFreeTubeData: Bool {
        FileManager.default.fileExists(atPath: SubscriptionImporter.freeTubeProfilesURL.path)
    }

    func importFreeTube() { importSubscriptions(from: SubscriptionImporter.freeTubeProfilesURL) }

    @Published var isImporting = false
    @Published var importSummary: String?

    /// Imports a subscriptions file. `merge` adds to the current subscriptions instead of replacing them.
    func importSubscriptions(from url: URL, merge: Bool = false) {
        let scoped = url.startAccessingSecurityScopedResource()
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            errorMessage = error.localizedDescription
            return
        }
        if scoped { url.stopAccessingSecurityScopedResource() }
        importSubscriptions(data: data, merge: merge)
    }

    func importSubscriptions(data: Data, merge: Bool) {
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let r = try await SubscriptionImporter.resolve(SubscriptionImporter.parse(data))
                let before = Set(channels.map(\.id))
                if merge {
                    for c in r.channels where !before.contains(c.id) { channels.append(c) }
                    channels.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    for g in r.groups {
                        if let i = groups.firstIndex(where: { $0.name == g.name }) {
                            groups[i].channelIDs += g.channelIDs.filter { !groups[i].channelIDs.contains($0) }
                        } else {
                            groups.append(g)
                        }
                    }
                } else {
                    channels = r.channels
                    groups = r.groups
                    let ids = Set(r.channels.map(\.id))
                    videos.removeAll { !ids.contains($0.channelID) }
                }
                let added = r.channels.filter { !before.contains($0.id) }.count
                var summary = "\(r.format): \(r.channels.count) channels"
                if merge { summary += ", \(added) new" }
                if !r.groups.isEmpty { summary += ", \(r.groups.count) groups" }
                if !r.skipped.isEmpty { summary += ". Not found: \(r.skipped.prefix(5).joined(separator: ", "))\(r.skipped.count > 5 ? "…" : "")" }
                importSummary = summary
                Log.info("import \(summary)")
                saveLibrary()
                refresh()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Asks where to save, then writes the subscriptions (and groups, where the format has them).
    func exportSubscriptions(as format: SubscriptionExporter.Format) {
        guard !channels.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = "Export Subscriptions"
        panel.message = "Export \(channels.count) channels as \(format.title)"
        panel.nameFieldStringValue = format.defaultFileName
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try SubscriptionExporter.export(channels: channels, groups: groups, as: format)
            try data.write(to: url, options: .atomic)
            Log.info("export \(format.rawValue): \(channels.count) channels, \(groups.count) groups → \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func unsubscribe(_ id: String) {
        channels.removeAll { $0.id == id }
        videos.removeAll { $0.channelID == id }
        for i in groups.indices { groups[i].channelIDs.removeAll { $0 == id } }
        saveLibrary()
    }

    func channel(_ id: String) -> Channel? { channels.first { $0.id == id } }

    func channelName(_ id: String) -> String {
        channel(id)?.name ?? channelInfo[id]?.name ?? videos.first { $0.channelID == id }?.channelName ?? "Channel"
    }

    // MARK: Navigation

    func goBack() {
        guard let prev = backStack.popLast() else { return }
        navigatingBack = true
        selection = prev
        navigatingBack = false
    }

    func openPlaylist(_ p: PlaylistInfo) {
        if playlistInfo[p.id] == nil { playlistInfo[p.id] = p }
        selection = .playlist(p.id)
    }

    func openChannel(id: String, name: String) {
        guard !id.isEmpty else { return }
        if channelInfo[id] == nil, channel(id) == nil { channelInfo[id] = ChannelInfo(id: id, name: name) }
        selection = .channel(id)
    }

    func isSubscribed(_ id: String) -> Bool { channel(id) != nil }

    func subscribe(id: String, name: String, avatar: String?) {
        guard !id.isEmpty, channel(id) == nil else { return }
        channels.append(Channel(id: id, name: name, thumbnail: avatar))
        channels.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        saveLibrary()
        refresh()
    }

    // MARK: YouTube search

    func search(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchTask?.cancel()
        searchQuery = q
        searchResults = []; searchChannels = []; searchPlaylists = []; searchToken = nil
        selection = .search
        let filters = searchFilters
        Log.info("search: \(q) params=\(filters.params ?? "-")")
        searchTask = Task { await fetchSearchPages(query: q, filters: filters, first: true) }
    }

    var canLoadMoreSearch: Bool { searchToken != nil }

    func loadMoreSearch() {
        guard searchToken != nil, !isSearching else { return }
        let q = searchQuery, f = searchFilters
        searchTask = Task { await fetchSearchPages(query: q, filters: f, first: false) }
    }

    /// Fetches a page, then keeps going (up to 4 pages) while the local filter check
    /// leaves too few new results to fill the window.
    private func fetchSearchPages(query q: String, filters: SearchFilters, first: Bool) async {
        isSearching = true
        defer { isSearching = false }
        let startCount = filteredSearchResults.count
        var pages = 0
        repeat {
            do {
                let token = first && pages == 0 ? nil : searchToken
                let page = try await InnerTube.search(q, params: filters.params, continuation: token)
                guard !Task.isCancelled, searchQuery == q, searchFilters == filters else { return }
                let have = Set(searchResults.map(\.id))
                searchResults += page.videos.filter { !have.contains($0.id) }
                let haveC = Set(searchChannels.map(\.id))
                searchChannels += page.channels.filter { !haveC.contains($0.id) }
                let haveP = Set(searchPlaylists.map(\.id))
                searchPlaylists += page.playlists.filter { !haveP.contains($0.id) }
                for c in page.channels { channelInfo[c.id] = c }
                searchToken = (page.videos.isEmpty && page.channels.isEmpty && page.playlists.isEmpty) ? nil : page.continuation
                pages += 1
                Log.info("search page: \(page.videos.count) videos, \(page.channels.count) channels; \(filteredSearchResults.count) pass filters")
            } catch {
                if first && pages == 0 { errorMessage = "Search failed: \(error.localizedDescription)" }
                return
            }
        } while searchToken != nil && pages < 4 && filters.kind != .channel && filters.kind != .playlist
            && filteredSearchResults.count - startCount < (first ? 16 : 8)
    }

    // MARK: Feed

    func refresh() {
        guard !channels.isEmpty else { return }
        refreshTask?.cancel()
        refreshTask = Task { await doRefresh() }
    }

    private func doRefresh() async {
        isRefreshing = true
        failedChannels = []
        let list = channels
        refreshProgress = (0, list.count)
        let limit = Prefs.concurrency * 2   // RSS is cheap; allow more parallel requests

        var fresh: [String: Video] = [:]
        await withTaskGroup(of: (Channel, [Video]?).self) { group in
            var it = list.makeIterator()
            for _ in 0..<limit {
                guard let c = it.next() else { break }
                group.addTask { (c, try? await FeedService.fetchRSS(channel: c)) }
            }
            for await (c, vids) in group {
                if let vids { for v in vids { fresh[v.id] = v } } else { failedChannels.append(c.name) }
                refreshProgress.done += 1
                if let next = it.next() {
                    group.addTask { (next, try? await FeedService.fetchRSS(channel: next)) }
                }
            }
        }
        if Task.isCancelled { isRefreshing = false; return }

        // Keep durations/views we already know for videos that are still in the feed.
        let old = Dictionary(videos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var merged = Array(fresh.values)
        for i in merged.indices {
            if let o = old[merged[i].id] {
                merged[i].duration = merged[i].duration ?? o.duration
                merged[i].views = merged[i].views ?? o.views
                merged[i].isLive = o.isLive
                merged[i].upcoming = o.upcoming
            }
        }
        videos = merged.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
        lastRefresh = Date()
        isRefreshing = false
        saveLibrary()

        if Prefs.enrichWithYtdlp { await enrich() }
    }

    /// Adds durations and view counts from yt-dlp, newest channels first.
    private func enrich() async {
        var seen = Set<String>()
        let order = videos.compactMap { v -> String? in seen.insert(v.channelID).inserted ? v.channelID : nil }
        let needs = order.filter { id in videos.contains { $0.channelID == id && $0.duration == nil && !$0.isShort } }
        let chans = needs.compactMap { channel($0) }

        await withTaskGroup(of: [String: FeedService.Enrichment].self) { group in
            var it = chans.makeIterator()
            for _ in 0..<Prefs.concurrency {
                guard let c = it.next() else { break }
                group.addTask { (try? await FeedService.fetchYtdlpDetails(channel: c)) ?? [:] }
            }
            var pending = 0
            for await info in group {
                if Task.isCancelled { group.cancelAll(); return }
                for i in videos.indices {
                    if let e = info[videos[i].id] {
                        videos[i].duration = e.duration ?? videos[i].duration
                        videos[i].views = e.views ?? videos[i].views
                        videos[i].isLive = e.isLive
                        videos[i].upcoming = e.upcoming
                    }
                }
                pending += 1
                if pending % 10 == 0 { saveLibrary() }
                if let next = it.next() {
                    group.addTask { (try? await FeedService.fetchYtdlpDetails(channel: next)) ?? [:] }
                }
            }
        }
        saveLibrary()
    }

    func visibleVideos(for item: SidebarItem, search: String, hideShorts: Bool, hideWatched: Bool) -> [Video] {
        var list: [Video]
        switch item {
        case .feed: list = videos
        case .channel(let id): list = videos.filter { $0.channelID == id }
        case .group(let gid):
            let ids = Set(groups.first { $0.id == gid }?.channelIDs ?? [])
            list = videos.filter { ids.contains($0.channelID) }
        case .history:
            return history.reversed().map { h in
                videos.first { $0.id == h.videoID } ??
                    Video(id: h.videoID, title: h.title, channelID: h.channelID, channelName: h.channelName, published: nil)
            }.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
        case .recommendations, .search, .playlist: return []
        }
        if hideShorts { list.removeAll { $0.isShort } }
        if hideWatched { list.removeAll { watched.contains($0.id) } }
        if !search.isEmpty {
            list = list.filter {
                $0.title.localizedCaseInsensitiveContains(search) || $0.channelName.localizedCaseInsensitiveContains(search)
            }
        }
        return list
    }

    // MARK: Playback & history

    func prefetch(_ video: Video) {
        guard Prefs.prefetchOnHover else { return }
        Task { await StreamResolver.shared.prefetch(video.id) }
    }

    /// Plays `videos` in order in mpv (a playlist); the first starts as fast as a single video.
    func playAll(_ videos: [Video], shuffled: Bool = false) {
        let playable = videos.filter { !$0.isUpcoming }
        let list = shuffled ? playable.shuffled() : playable
        guard let first = list.first else { return }
        play(first, queue: Array(list.dropFirst()))
    }

    func enqueue(_ videos: [Video]) {
        do { try MPVController.shared.append(videos) } catch { Log.info("enqueue failed: \(error.localizedDescription)") }
    }

    func play(_ video: Video, queue: [Video] = []) {
        let known = videos.first { $0.id == video.id } ?? video
        if known.isUpcoming {
            errorMessage = Self.notStartedMessage(known, detail: nil)
            return
        }
        playingID = video.id
        Log.info("play \(video.id) \(video.title)")
        Task {
            defer { if playingID == video.id { playingID = nil } }
            // Wait up to a few seconds for yt-dlp; past that, let mpv resolve the page itself.
            let result: Result<ResolvedStream, Error>? = await withTaskGroup(of: Result<ResolvedStream, Error>?.self) { g in
                g.addTask { do { return .success(try await StreamResolver.shared.resolve(video.id)) } catch { return .failure(error) } }
                g.addTask { try? await Task.sleep(for: .seconds(6)); return nil }
                let first = await g.next() ?? nil
                g.cancelAll()
                return first
            }
            var stream: ResolvedStream?
            switch result {
            case .success(let s)?: stream = s
            case .failure(let e)?:
                let text = e.localizedDescription
                Log.info("resolve \(video.id) failed: \(text)")
                // A scheduled stream or premiere: nothing to play yet, so say so instead of handing mpv a dead link.
                if Self.isNotStarted(text) {
                    if let i = videos.firstIndex(where: { $0.id == video.id }) { videos[i].upcoming = videos[i].upcoming ?? .distantFuture }
                    errorMessage = Self.notStartedMessage(known, detail: text)
                    return
                }
                if text.contains("Private video") || text.contains("unavailable") || text.contains("members") {
                    errorMessage = "“\(video.title)” can't be played: \(text.replacingOccurrences(of: "ERROR: ", with: ""))"
                    return
                }
            case nil: break
            }
            // Live and just-ended streams come back as HLS playlists; mpv's own yt-dlp hook handles those better.
            let direct = stream.flatMap { $0.video.contains("m3u8") || $0.video.contains("/manifest/") ? nil : $0 }
            Log.info("resolved \(video.id): \(stream == nil ? "no (fallback to page URL)" : direct == nil ? "HLS, using page URL" : "direct")")
            do {
                try await direct?.waitUntilAvailable()
                // Another video was clicked during the wait: that one wins.
                guard playingID == video.id else { return }
                try await MPVController.shared.play(video, stream: direct, queue: queue)
                if Prefs.markWatchedOnPlay { markWatched(video, true) }
            } catch {
                Log.info("play failed: \(error.localizedDescription)")
                errorMessage = error.localizedDescription
            }
        }
    }

    static func isNotStarted(_ text: String) -> Bool {
        ["will begin in", "Premieres in", "Premiere will begin", "This live event will begin", "is_upcoming", "Waiting for scheduled"]
            .contains { text.localizedCaseInsensitiveContains($0) }
    }

    static func notStartedMessage(_ v: Video, detail: String?) -> String {
        var when = ""
        if let d = detail?.range(of: #"(begin|Premieres) in [^.]+"#, options: .regularExpression).map({ String(detail![$0]) }) {
            when = " It " + d.replacingOccurrences(of: "Premieres", with: "premieres").replacingOccurrences(of: "begin", with: "begins") + "."
        } else if let u = v.upcoming, u != .distantFuture {
            when = " It starts " + RelativeDateTimeFormatter().localizedString(for: u, relativeTo: Date()) + "."
        }
        return "“\(v.title)” is a scheduled live stream or premiere that hasn't started yet.\(when)"
    }

    func markWatched(_ video: Video, _ on: Bool) {
        if on {
            history.removeAll { $0.videoID == video.id }
            history.append(WatchEntry(videoID: video.id, title: video.title, channelID: video.channelID,
                                      channelName: video.channelName, watchedAt: Date()))
            watched.insert(video.id)
        } else {
            history.removeAll { $0.videoID == video.id }
            watched.remove(video.id)
        }
        saveHistory()
    }

    func clearHistory() {
        history = []; watched = []; saveHistory()
    }
}
