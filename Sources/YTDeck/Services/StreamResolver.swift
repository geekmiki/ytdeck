import Foundation

struct ResolvedStream {
    var video: String
    var audio: String?      // nil when the format is already muxed
    var expires: Date
    /// YouTube answers 403 on some fresh URLs for the first few seconds; yt-dlp tells us until when.
    var availableAt: Date?

    /// Waits until YouTube accepts the URLs. Returns at once for a video prefetched a few seconds ago.
    func waitUntilAvailable() async throws {
        guard let t = availableAt?.timeIntervalSinceNow, t > 0 else { return }
        try await Task.sleep(for: .seconds(min(t, 30)))
    }
}

/// Turns a video id into direct stream URLs with yt-dlp, ahead of time when possible.
/// Resolving is the slow part of starting playback (1–2 s), so we start it when the
/// pointer rests on a tile and reuse the in-flight or cached result on click.
actor StreamResolver {
    static let shared = StreamResolver()

    private var cache: [String: ResolvedStream] = [:]
    private var inflight: [String: Task<ResolvedStream, Error>] = [:]

    private func key(_ id: String) -> String { "\(id)|\(Prefs.formatSelector)|\(Prefs.formatSort ?? "")" }

    func prefetch(_ id: String) {
        _ = task(for: id)
    }

    func resolve(_ id: String) async throws -> ResolvedStream {
        try await task(for: id).value
    }

    func cached(_ id: String) -> Bool {
        if let c = cache[key(id)], c.expires > Date().addingTimeInterval(60) { return true }
        return false
    }

    func forget(_ id: String) { cache[key(id)] = nil }

    func clear() { cache.removeAll() }

    private func task(for id: String) -> Task<ResolvedStream, Error> {
        let k = key(id)
        if let c = cache[k], c.expires > Date().addingTimeInterval(60) {
            return Task { c }
        }
        if let t = inflight[k] { return t }
        let t = Task { () throws -> ResolvedStream in
            defer { Task { await self.finished(k) } }
            let r = try await Self.runYtdlp(id)
            await self.store(k, r)
            return r
        }
        inflight[k] = t
        return t
    }

    private func store(_ k: String, _ r: ResolvedStream) { cache[k] = r }
    private func finished(_ k: String) { inflight[k] = nil }

    private static func runYtdlp(_ id: String) async throws -> ResolvedStream {
        guard let ytdlp = Tools.ytdlp else { throw ProcessError(message: "yt-dlp not found. Set its path in Settings.") }
        var args = ["--no-warnings", "--no-playlist", "-f", Prefs.formatSelector]
        if let s = Prefs.formatSort { args += ["-S", s] }
        if !Prefs.cookiesBrowser.isEmpty { args += ["--cookies-from-browser", Prefs.cookiesBrowser] }
        args += Prefs.ytdlpExtraArgs
        // Like -g, plus the time each chosen format becomes available: a list for video+audio, a number when muxed.
        args += ["--print", "urls",
                 "--print", "ready:%(requested_formats.:.available_at)j",
                 "--print", "ready:%(available_at)j",
                 "https://www.youtube.com/watch?v=\(id)"]
        let out = try await ProcessRunner.run(ytdlp, args, timeout: 45)
        let lines = String(decoding: out, as: UTF8.self)
            .split(whereSeparator: \.isNewline).map(String.init)
        let urls = lines.filter { $0.hasPrefix("http") }
        let ready = lines.filter { $0.hasPrefix("ready:") }
            .flatMap { $0.dropFirst(6).split(whereSeparator: { !$0.isNumber && $0 != "." }) }
            .compactMap { TimeInterval($0) }.max()
        guard let v = urls.first else { throw ProcessError(message: "yt-dlp returned no stream URL") }
        return ResolvedStream(video: v, audio: urls.count > 1 ? urls[1] : nil, expires: expiry(of: v),
                              availableAt: ready.map { Date(timeIntervalSince1970: $0) })
    }

    private static func expiry(of url: String) -> Date {
        if let c = URLComponents(string: url),
           let e = c.queryItems?.first(where: { $0.name == "expire" })?.value, let t = TimeInterval(e) {
            return Date(timeIntervalSince1970: t)
        }
        return Date().addingTimeInterval(3 * 3600)
    }
}
