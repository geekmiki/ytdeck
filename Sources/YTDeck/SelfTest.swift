import Foundation

/// `YTDeck --selftest [subscriptions-file]` runs the import → feed → resolve → play pipeline
/// without UI and prints timings. mpv runs with no video/audio output so nothing pops up.
enum SelfTest {
    static func run(args: [String]) async -> Int32 {
        Prefs.registerDefaults()
        func t() -> Double { Date().timeIntervalSince1970 }
        func ms(_ a: Double) -> String { String(format: "%.0f ms", (t() - a) * 1000) }

        print("yt-dlp: \(Tools.ytdlp ?? "MISSING")  mpv: \(Tools.mpv ?? "MISSING")")
        let file = args.first.map { URL(fileURLWithPath: $0) } ?? SubscriptionImporter.freeTubeProfilesURL

        var s = t()
        guard let lib = try? await SubscriptionImporter.load(from: file) else { print("FAIL import \(file.path)"); return 1 }
        print("import: \(lib.channels.count) channels, \(lib.groups.count) groups [\(lib.groups.map { "\($0.name) (\($0.channelIDs.count))" }.joined(separator: ", "))] in \(ms(s))")

        s = t()
        var videos: [Video] = [], failed = 0
        await withTaskGroup(of: [Video]?.self) { g in
            for c in lib.channels { g.addTask { try? await FeedService.fetchRSS(channel: c) } }
            for await r in g { if let r { videos += r } else { failed += 1 } }
        }
        videos.sort { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
        let shorts = videos.filter(\.isShort).count
        print("rss: \(videos.count) videos (\(shorts) shorts), \(failed) channels failed, in \(ms(s))")
        for v in videos.prefix(5) { print("   \(Format.ago(v.published) ?? "?") · \(v.channelName) · \(v.title)") }

        if let c = lib.channels.first {
            s = t()
            let e = (try? await FeedService.fetchYtdlpDetails(channel: c)) ?? [:]
            print("yt-dlp details for \(c.name): \(e.count) videos, e.g. duration \(Format.duration(e.values.first?.duration) ?? "-") in \(ms(s))")
        }

        // Skip the newest few: they are often live streams or premieres still processing.
        guard let v = videos.filter({ !$0.isShort }).dropFirst(5).first else { return 1 }
        print("format: \(Prefs.formatSelector)  sort: \(Prefs.formatSort ?? "-")")
        s = t()
        guard let r = try? await StreamResolver.shared.resolve(v.id) else { print("FAIL resolve"); return 1 }
        print("resolve \(v.id): \(r.audio == nil ? "muxed" : "video+audio") in \(ms(s)); expires \(r.expires)")
        s = t()
        _ = try? await StreamResolver.shared.resolve(v.id)
        print("resolve again (cached): \(ms(s))")

        try? await r.waitUntilAvailable()
        // Time from loadfile to first decoded frame, in a headless mpv.
        guard let mpv = Tools.mpv else { return 1 }
        let sock = "/tmp/ytdeck-selftest.sock"
        unlink(sock)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: mpv)
        p.arguments = ["--idle=yes", "--vo=null", "--ao=null", "--input-ipc-server=\(sock)", "--terminal=no",
                       "--hwdec=auto-safe", "--cache=yes", "--cache-pause-initial=no"]
        try? p.run()
        defer { p.terminate() }
        try? await Task.sleep(for: .milliseconds(500))
        s = t()
        let probe = """
        import socket,json,sys,time
        s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.settimeout(30); f=s.makefile("rw")
        def c(*a): f.write(json.dumps({"command":list(a)})+"\\n"); f.flush()
        c("set_property","options/audio-files",[sys.argv[3]] if sys.argv[3] else [])
        t=time.time(); c("loadfile",sys.argv[2],"replace")
        while True:
            l=f.readline()
            if not l: break
            if '"playback-restart"' in l: print("mpv playing after %.0f ms"%((time.time()-t)*1000)); break
            if 'end-file' in l and 'stop' not in l: print("FAIL", l.strip()); break
        """
        let py = Process()
        py.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        py.arguments = ["python3", "-I", "-c", probe, sock, r.video, r.audio ?? ""]
        try? py.run()
        py.waitUntilExit()
        print("total click-to-frame with prefetched URL: \(ms(s))")
        return 0
    }
}

extension SelfTest {
    /// `YTDeck --recs`: builds recommendations from real history without UI and prints the top ones.
    static func recommendations() async -> Int32 {
        Prefs.registerDefaults()
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("YTDeck")
        let history = (try? JSONDecoder().decode([WatchEntry].self, from: Data(contentsOf: dir.appendingPathComponent("history.json")))) ?? []
        let seeds = Array(RecommendationService.seeds(history: history, includeFreeTube: true).prefix(RecommendationService.seedCount))
        print("seeds: \(seeds.count) (YTDeck \(history.count), FreeTube \(RecommendationService.freeTubeHistory().count))")
        let start = Date()
        var related: [String: [Video]] = [:]
        await withTaskGroup(of: (String, [Video]).self) { g in
            for s in seeds { g.addTask { (s.id, (try? await RecommendationService.fetchRelated(s.id)) ?? []) } }
            for await (id, v) in g { related[id] = v }
        }
        print("related lists: \(related.values.filter { !$0.isEmpty }.count)/\(seeds.count), \(related.values.map(\.count).reduce(0, +)) items in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        let watchedAll = Set(RecommendationService.seeds(history: history, includeFreeTube: true).map(\.id))
        let recs = RecommendationService.rank(seeds: seeds, related: related, exclude: watchedAll, subscribed: [], hidden: [], hiddenChannels: [])
        print("recommendations: \(recs.count)")
        for r in recs.prefix(25) {
            print(String(format: "%6.2f", r.score), "|", r.video.channelName.prefix(18), "|", r.video.title.prefix(55), "|",
                  Format.duration(r.video.duration) ?? "-", Format.views(r.video.views) ?? "-", Format.ago(r.video.published) ?? "-",
                  "| ch:", r.video.channelID.isEmpty ? "?" : "ok", "| ←", r.reason.prefix(28))
        }
        return recs.isEmpty ? 1 : 0
    }
}

extension SelfTest {
    private static func show(_ v: [Video], _ n: Int = 6) {
        for x in v.prefix(n) {
            print("   \(x.id) | \(x.channelName.prefix(18)) [\(x.channelID.isEmpty ? "no id" : "id")] | \(x.title.prefix(50)) | \(Format.duration(x.duration) ?? "-") \(Format.views(x.views) ?? "-") \(Format.ago(x.published) ?? "-")\(x.isShort ? " SHORT" : "")\(x.isLive ? " LIVE" : "")")
        }
    }

    /// `YTDeck --search <query>`
    static func search(_ q: String) async -> Int32 {
        do {
            let p1 = try await InnerTube.search(q)
            print("search “\(q)”: \(p1.videos.count) videos, \(p1.channels.count) channels \(p1.channels.map { "\($0.name) (\($0.subscribers ?? "?"))" }), next page: \(p1.continuation != nil)")
            show(p1.videos)
            if let t = p1.continuation {
                let p2 = try await InnerTube.search(q, continuation: t)
                print("page 2: \(p2.videos.count) videos"); show(p2.videos, 3)
            }
            return p1.videos.isEmpty ? 1 : 0
        } catch { print("FAIL \(error)"); return 1 }
    }

    /// `YTDeck --channel <UC id>`
    static func channel(_ id: String) async -> Int32 {
        do {
            for tab in ChannelTab.allCases {
                let (info, p1) = try await InnerTube.channel(id, tab: tab)
                if tab == .videos { print("header: \(String(describing: info))") }
                print("\(tab.label): \(p1.videos.count) items, next page: \(p1.continuation != nil)")
                show(p1.videos, 3)
                if tab == .videos, let t = p1.continuation {
                    let (_, p2) = try await InnerTube.channel(id, tab: tab, continuation: t)
                    print("Videos page 2: \(p2.videos.count)"); show(p2.videos, 2)
                }
            }
            return 0
        } catch { print("FAIL \(error)"); return 1 }
    }
}

extension SelfTest {
    /// `YTDeck --filters <query>`: runs the query with several filter combinations.
    static func filters(_ q: String) async -> Int32 {
        var combos: [(String, SearchFilters)] = [("none", SearchFilters())]
        var f = SearchFilters(); f.uploadDate = .week; combos.append(("this week", f))
        f = SearchFilters(); f.duration = .long; combos.append(("over 20 min", f))
        f = SearchFilters(); f.duration = .short; combos.append(("under 4 min", f))
        f = SearchFilters(); f.kind = .channel; combos.append(("channels", f))
        f = SearchFilters(); f.features = [.live]; combos.append(("live", f))
        f = SearchFilters(); f.features = [.k4]; f.sort = .popularity; combos.append(("4K by popularity", f))
        f = SearchFilters(); f.uploadDate = .month; f.sort = .newest; combos.append(("this month, newest", f))
        for (name, f) in combos {
            do {
                let p = try await InnerTube.search(q, params: f.params)
                var pass = p.videos.filter(f.matches)
                if f.sort == .newest { pass.sort { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) } }
                print("\(name) [\(f.params ?? "-")]: \(p.videos.count) videos → \(pass.count) pass, \(p.channels.count) channels")
                for v in pass.prefix(3) { print("   \(Format.duration(v.duration) ?? "-") · \(Format.ago(v.published) ?? "-") · \(v.isLive ? "LIVE · " : "")\(Format.views(v.views) ?? "-") · \(v.title.prefix(45))") }
                for c in p.channels.prefix(3) { print("   channel: \(c.name) (\(c.subscribers ?? "?"))") }
            } catch { print("\(name): FAIL \(error)") }
        }
        return 0
    }
}

extension SelfTest {
    /// `YTDeck --playlists <query>`: playlist search results, then the first playlist's page.
    static func playlists(_ q: String) async -> Int32 {
        do {
            var f = SearchFilters(); f.kind = .playlist
            let p = try await InnerTube.search(q, params: f.params)
            print("playlist search: \(p.playlists.count) playlists, \(p.videos.count) videos")
            for pl in p.playlists.prefix(4) { print("   \(pl.id) | \(pl.title.prefix(45)) | \(pl.channelName) [\(pl.channelID.isEmpty ? "no id" : "id")] | \(pl.videoCount ?? "?") | thumb \(pl.thumbnail != nil)") }
            let all = try await InnerTube.search(q)
            print("unfiltered search includes \(all.playlists.count) playlists")
            guard let first = p.playlists.first else { return 1 }
            let (info, page) = try await InnerTube.playlist(first.id)
            print("playlist page: \(String(describing: info))")
            print("   \(page.videos.count) videos, next page: \(page.continuation != nil)")
            for v in page.videos.prefix(3) { print("   \(v.id) | \(v.title.prefix(45)) | \(Format.duration(v.duration) ?? "-") | \(v.channelName)") }
            let (_, big) = try await InnerTube.playlist("UUBJycsmduvYEL83R_U4JriQ")
            print("MKBHD uploads playlist: \(big.videos.count) videos, next page: \(big.continuation != nil)")
            if let t = big.continuation { let (_, p2) = try await InnerTube.playlist("UUBJycsmduvYEL83R_U4JriQ", continuation: t); print("   page 2: \(p2.videos.count)") }
            return 0
        } catch { print("FAIL \(error)"); return 1 }
    }
}

extension SelfTest {
    /// `YTDeck --playtest <id> [--early|--bad|--dead]`: plays through the app's own mpv controller, without a window
    /// or sound and beside a running YTDeck. `--early` skips the wait for YouTube to accept the URLs and
    /// `--bad` sends a dead URL, to check the fallback to the page URL.
    /// With `--dead` the page URL is dead too, which must end in a reported failure.
    @MainActor static func play(_ id: String, _ mode: String?) async -> Int32 {
        Prefs.registerDefaults()
        let start = Date()
        func at() -> String { String(format: "%.1f s", Date().timeIntervalSince(start)) }
        let mpv = MPVController(instance: "playtest\(mode ?? "")", extraArgs: ["--vo=null", "--ao=null", "--no-resume-playback", "--save-position-on-quit=no"])
        defer { mpv.shutdown() }
        var result: Int32?
        mpv.onPlaybackStarted = { _ in print("playing at \(at())"); result = 0 }
        mpv.onPlaybackFailed = { _, why in print("FAIL at \(at()): \(why)"); result = 1 }
        do {
            var s = try await StreamResolver.shared.resolve(id)
            print("resolved at \(at()), available in \(String(format: "%.1f", max(0, s.availableAt?.timeIntervalSinceNow ?? 0))) s")
            if mode == "--bad" || mode == "--dead" { s.video = "https://www.youtube.com/does-not-exist" }
            if mode == nil { try await s.waitUntilAvailable() }
            print("sent to mpv at \(at())")
            try await mpv.play(Video(id: mode == "--dead" ? "xxxxxxxxxxx" : id, title: "Playtest", channelID: "", channelName: "", published: nil), stream: s)
        } catch { print("FAIL \(error.localizedDescription)"); return 1 }
        while result == nil, Date().timeIntervalSince(start) < 50 { try? await Task.sleep(for: .milliseconds(100)) }
        if result == nil { print("FAIL timeout") }
        return result ?? 1
    }
}
