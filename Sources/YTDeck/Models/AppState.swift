import AppKit
import Foundation
import SwiftUI

enum SidebarItem: Hashable {
    case feed
    case recommendations
    case history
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

    private var refreshTask: Task<Void, Never>?

    init() {
        load()
        // Test hook: `YTDeck --play <videoID>` from a shell plays a video through the real UI path.
        DistributedNotificationCenter.default().addObserver(forName: .init("local.ytdeck.play"), object: nil, queue: .main) { [weak self] n in
            guard let id = n.object as? String else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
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

    private func load() {
        let dec = JSONDecoder()
        if let d = try? Data(contentsOf: Self.libraryURL), let s = try? dec.decode(Snapshot.self, from: d) {
            channels = s.channels; groups = s.groups; videos = s.videos; lastRefresh = s.lastRefresh
        }
        if let d = try? Data(contentsOf: Self.historyURL), let h = try? dec.decode([WatchEntry].self, from: d) {
            history = h
            watched = Set(h.map(\.videoID))
        }
    }

    private func saveLibrary() {
        let s = Snapshot(channels: channels, groups: groups, videos: videos, lastRefresh: lastRefresh)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: Self.libraryURL, options: .atomic) }
    }

    private func saveHistory() {
        if let d = try? JSONEncoder().encode(history) { try? d.write(to: Self.historyURL, options: .atomic) }
    }

    // MARK: Subscriptions

    var hasFreeTubeData: Bool {
        FileManager.default.fileExists(atPath: SubscriptionImporter.freeTubeProfilesURL.path)
    }

    func importFreeTube() { importSubscriptions(from: SubscriptionImporter.freeTubeProfilesURL) }

    func importSubscriptions(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let r = try SubscriptionImporter.load(from: url)
            channels = r.channels
            groups = r.groups
            let ids = Set(r.channels.map(\.id))
            videos.removeAll { !ids.contains($0.channelID) }
            saveLibrary()
            refresh()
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
        case .recommendations: return []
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

    func play(_ video: Video) {
        playingID = video.id
        Log.info("play \(video.id) \(video.title)")
        Task {
            defer { if playingID == video.id { playingID = nil } }
            // Wait up to a few seconds for yt-dlp; past that, let mpv resolve the page itself.
            let stream: ResolvedStream? = await withTaskGroup(of: ResolvedStream?.self) { g in
                g.addTask { try? await StreamResolver.shared.resolve(video.id) }
                g.addTask { try? await Task.sleep(for: .seconds(6)); return nil }
                let first = await g.next() ?? nil
                g.cancelAll()
                return first
            }
            // Live and just-ended streams come back as HLS playlists; mpv's own yt-dlp hook handles those better.
            let direct = stream.flatMap { $0.video.contains("m3u8") || $0.video.contains("/manifest/") ? nil : $0 }
            Log.info("resolved \(video.id): \(stream == nil ? "no (fallback to page URL)" : direct == nil ? "HLS, using page URL" : "direct")")
            do {
                try await MPVController.shared.play(video, stream: direct)
                if Prefs.markWatchedOnPlay { markWatched(video, true) }
            } catch {
                Log.info("play failed: \(error.localizedDescription)")
                errorMessage = error.localizedDescription
            }
        }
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
