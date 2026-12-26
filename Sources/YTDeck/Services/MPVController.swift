import AppKit
import Foundation

/// Keeps one mpv process idling in the background and hands it videos over its JSON IPC socket.
/// A warm mpv skips process start, config loading and Lua script init, so the window shows up
/// as soon as the first frames arrive.
@MainActor
final class MPVController {
    static let shared = MPVController()

    private var process: Process?
    private let instance: String
    private let extraArgs: [String]
    private var socketPath: String { "/tmp/ytdeck-\(instance)-\(getuid()).sock" }

    /// The video handed to mpv last, until mpv has opened it.
    private struct Pending { var video: Video; var queue: [Video]; var direct: Bool; var request: Int; var entry: Int? }
    private var pending: Pending?
    private var lastRequest = 0

    /// Called when mpv can't open a video, even from its page URL.
    var onPlaybackFailed: ((Video, String) -> Void)?
    var onPlaybackStarted: ((Video) -> Void)?

    /// `instance` names the socket and log, so a self-test doesn't disturb a running app.
    init(instance: String = "mpv", extraArgs: [String] = []) {
        self.instance = instance
        self.extraArgs = extraArgs
    }

    var isRunning: Bool { process?.isRunning ?? false }

    func warmUp() {
        guard Prefs.keepPlayerWarm, !isRunning else { return }
        try? start(idleMode: "yes")
    }

    func shutdown() {
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        closeConnection()
        unlink(socketPath)
    }

    /// Plays a video, replacing whatever is playing. `stream` is the pre-resolved stream; without it
    /// mpv's own yt-dlp hook resolves the page URL. `queue` is appended after it (a playlist).
    func play(_ video: Video, stream: ResolvedStream?, queue: [Video] = []) async throws {
        if !isRunning {
            try start(idleMode: Prefs.keepPlayerWarm ? "yes" : "once")
            try await waitForSocket()
        }
        var cmds: [[Any]] = []
        cmds.append(["set_property", "options/ytdl-format", Prefs.formatSelector])
        cmds.append(Self.miniConfig)
        if Prefs.miniStart { cmds.append(["script-message", "ytdeck-mini", "on"]) }
        // Per-file options, so the separate audio track and title don't leak into later queue entries.
        var opts = Self.fileOptions(video)
        if let a = stream?.audio { opts.append("audio-files-append=" + Self.quote(a)) }
        cmds.append(["loadfile", stream?.video ?? video.watchURL.absoluteString, "replace", -1, opts.joined(separator: ",")])
        for v in queue {
            cmds.append(["loadfile", v.watchURL.absoluteString, "append", -1, Self.fileOptions(v).joined(separator: ",")])
        }
        cmds.append(["set_property", "pause", false])
        lastRequest += 1
        pending = Pending(video: video, queue: queue, direct: stream != nil, request: lastRequest)
        try send(cmds, loadRequest: lastRequest)
        Log.info("sent to mpv pid \(process?.processIdentifier ?? -1)\(queue.isEmpty ? "" : " with \(queue.count) queued")")

        // A mini player shouldn't take the keyboard away from what you're doing.
        if let pid = process?.processIdentifier, !Prefs.miniStart {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                NSRunningApplication(processIdentifier: pid)?.activate()
            }
        }
    }

    private static var miniConfig: [Any] { ["script-message", "ytdeck-mini", "config", Prefs.miniCorner, String(Prefs.miniSize), "40"] }

    /// Switches the player between its normal window and the mini player.
    func toggleMini() {
        guard isRunning else { return }
        try? send([Self.miniConfig, ["script-message", "ytdeck-mini", "toggle"]])
    }

    /// Applies changed mini player settings to the running player.
    func updateMiniConfig() {
        guard isRunning else { return }
        try? send([Self.miniConfig])
    }

    /// Adds videos to the end of mpv's playlist without interrupting playback.
    func append(_ videos: [Video]) throws {
        guard isRunning, !videos.isEmpty else { return }
        try send(videos.map { ["loadfile", $0.watchURL.absoluteString, "append", -1, Self.fileOptions($0).joined(separator: ",")] })
        Log.info("queued \(videos.count) more in mpv")
    }

    /// Options that apply to one playlist entry only: its title, and what the SponsorBlock script needs.
    private static func fileOptions(_ v: Video) -> [String] {
        var o = ["force-media-title=" + quote(v.title)]
        if let sb = SponsorBlock.scriptOption(for: v.id) { o.append("script-opts-append=" + quote(sb)) }
        return o
    }

    /// mpv's length-prefixed quoting for option values (handles commas, colons and quotes).
    private static func quote(_ s: String) -> String { "%\(s.utf8.count)%\(s)" }

    // MARK: Process

    private func start(idleMode: String) throws {
        guard let mpv = Tools.mpv else { throw ProcessError(message: "mpv not found. Install it with `brew install mpv` or set its path in Settings.") }
        unlink(socketPath)
        var args = [
            "--idle=\(idleMode)",
            "--force-window=no",
            "--input-ipc-server=\(socketPath)",
            "--keep-open=no",
            "--hwdec=\(Prefs.hwdec ? "auto-safe" : "no")",
            "--cache=yes",
            "--demuxer-max-bytes=256MiB",
            "--demuxer-readahead-secs=60",
            "--cache-pause-initial=no",
            "--autofit-larger=90%x90%",
            "--prefetch-playlist=yes",
            "--ytdl-format=\(Prefs.formatSelector)",
            "--msg-level=all=error",
            "--terminal=no",
        ]
        if let ytdlp = Tools.ytdlp { args.append("--script-opts=ytdl_hook-ytdl_path=\(ytdlp)") }
        if let sb = SponsorBlock.scriptPath { args.append("--scripts-append=\(sb)") }
        if let mini = Prefs.resource("miniplayer.lua") { args.append("--scripts-append=\(mini)") }
        // mpv's own log, for diagnosing playback problems. The previous run's log is kept as .prev.
        let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        let mpvLog = logs.appendingPathComponent("YTDeck-\(instance).log"), prev = logs.appendingPathComponent("YTDeck-\(instance).prev.log")
        try? FileManager.default.removeItem(at: prev)
        try? FileManager.default.moveItem(at: mpvLog, to: prev)
        args.append("--log-file=\(mpvLog.path)")
        args += Prefs.mpvExtraArgs + extraArgs

        let p = Process()
        p.executableURL = URL(fileURLWithPath: mpv)
        p.arguments = args
        p.environment = Tools.childEnvironment
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] ended in
            Task { @MainActor in
                Log.info("mpv pid \(ended.processIdentifier) exited: \(ended.terminationReason == .uncaughtSignal ? "signal" : "status") \(ended.terminationStatus)")
                guard let self, self.process === ended else { return }
                self.process = nil
                self.pending = nil
                self.closeConnection()
                // Re-warm after the user quits the player, so the next video starts fast too.
                try? await Task.sleep(for: .seconds(1))
                self.warmUp()
            }
        }
        try p.run()
        process = p
        Log.info("started mpv pid \(p.processIdentifier): \(args.joined(separator: " "))")
    }

    private func waitForSocket() async throws {
        for _ in 0..<60 {
            if connect() .map({ close($0); return true }) ?? false { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ProcessError(message: "mpv didn't open its control socket.")
    }

    // MARK: IPC

    private func connect() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.prefix(buf.count - 1).enumerated() { buf[i] = b }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if ok != 0 { close(fd); return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    /// mpv cancels a client's pending `loadfile` when that client disconnects, so we keep one
    /// connection open for the life of the mpv process and read its replies on a background thread.
    /// `loadRequest` tags the "loadfile … replace" command, so its reply tells us the playlist entry.
    private func send(_ commands: [[Any]], loadRequest: Int? = nil) throws {
        var payload = Data()
        for c in commands {
            var msg: [String: Any] = ["command": c]
            if let r = loadRequest, c.first as? String == "loadfile", c.count > 2, c[2] as? String == "replace" { msg["request_id"] = r }
            payload += try JSONSerialization.data(withJSONObject: msg)
            payload += Data("\n".utf8)
        }
        for attempt in 0..<2 {
            if ipcFD == nil { openConnection() }
            guard let fd = ipcFD else { break }
            let n = payload.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n == payload.count { return }
            Log.info("mpv write failed (attempt \(attempt)), reconnecting")
            closeConnection()
        }
        throw ProcessError(message: "Couldn't reach mpv.")
    }

    private var ipcFD: Int32?

    private func openConnection() {
        guard let fd = connect() else { return }
        ipcFD = fd
        Thread.detachNewThread { [weak self] in
            var buf = [UInt8](repeating: 0, count: 16384), line = Data(), current = 0
            while true {
                let n = read(fd, &buf, buf.count)
                guard n > 0 else { return }
                for b in buf[0..<n] {
                    if b != 10 { line.append(b); continue }
                    if let m = MPVMessage(line, current: &current) { Task { @MainActor in self?.handle(m) } }
                    line.removeAll(keepingCapacity: true)
                }
            }
        }
    }

    /// Follows the pending video until mpv opens it. If a direct URL is refused, tries once more with
    /// the page URL (mpv's own yt-dlp hook); if that fails too, reports it instead of staying silent.
    private func handle(_ m: MPVMessage) {
        guard var p = pending else { return }
        switch m {
        case .loadReply(let request, let entry):
            if request == p.request { p.entry = entry; pending = p }
        case .loaded(let entry):
            guard entry == p.entry else { return }
            pending = nil
            Log.info("playing \(p.video.id)")
            onPlaybackStarted?(p.video)
        case .failed(let entry, let reason):
            guard entry == p.entry else { return }
            pending = nil
            Log.info("mpv couldn't open \(p.video.id) (\(p.direct ? "direct" : "page URL")): \(reason)")
            guard p.direct else { onPlaybackFailed?(p.video, reason); return }
            Task {
                await StreamResolver.shared.forget(p.video.id)
                guard pending == nil else { return }   // another video was started meanwhile
                do { try await play(p.video, stream: nil, queue: p.queue) } catch { onPlaybackFailed?(p.video, error.localizedDescription) }
            }
        }
    }

    private func closeConnection() {
        if let fd = ipcFD { close(fd) }
        ipcFD = nil
    }
}

/// The few mpv IPC messages the controller acts on.
private enum MPVMessage: Sendable {
    case loadReply(request: Int, entry: Int)
    case loaded(entry: Int)
    case failed(entry: Int, reason: String)

    /// Only the reader thread touches this: file-loaded carries no entry id, so remember start-file's.
    init?(_ line: Data, current: inout Int) {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        switch o["event"] as? String {
        case nil:
            guard let r = o["request_id"] as? Int, r > 0,
                  let e = (o["data"] as? [String: Any])?["playlist_entry_id"] as? Int else { return nil }
            self = .loadReply(request: r, entry: e)
        case "start-file":
            current = o["playlist_entry_id"] as? Int ?? 0
            return nil
        case "file-loaded":
            self = .loaded(entry: current)
        case "end-file":
            guard o["reason"] as? String == "error", let e = o["playlist_entry_id"] as? Int else { return nil }
            self = .failed(entry: e, reason: o["file_error"] as? String ?? "unknown error")
        default: return nil
        }
    }
}
