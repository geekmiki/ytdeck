import AppKit
import Foundation

/// Keeps one mpv process idling in the background and hands it videos over its JSON IPC socket.
/// A warm mpv skips process start, config loading and Lua script init, so the window shows up
/// as soon as the first frames arrive.
@MainActor
final class MPVController {
    static let shared = MPVController()

    private var process: Process?
    private let socketPath = "/tmp/ytdeck-mpv-\(getuid()).sock"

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

    /// Plays a video. `stream` is the pre-resolved stream; without it mpv's own yt-dlp hook resolves the page URL.
    func play(_ video: Video, stream: ResolvedStream?) async throws {
        if !isRunning {
            try start(idleMode: Prefs.keepPlayerWarm ? "yes" : "once")
            try await waitForSocket()
        }
        var cmds: [[Any]] = []
        cmds.append(["set_property", "options/audio-files", stream?.audio.map { [$0] } ?? []])
        cmds.append(["set_property", "options/force-media-title", video.title])
        cmds.append(["set_property", "options/ytdl-format", Prefs.formatSelector])
        cmds.append(["loadfile", stream?.video ?? video.watchURL.absoluteString, "replace"])
        cmds.append(["set_property", "pause", false])
        try send(cmds)
        Log.info("sent to mpv pid \(process?.processIdentifier ?? -1)")

        if let pid = process?.processIdentifier {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                NSRunningApplication(processIdentifier: pid)?.activate()
            }
        }
    }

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
            "--ytdl-format=\(Prefs.formatSelector)",
            "--msg-level=all=error",
            "--terminal=no",
        ]
        if let ytdlp = Tools.ytdlp { args.append("--script-opts=ytdl_hook-ytdl_path=\(ytdlp)") }
        args += Prefs.mpvExtraArgs

        let p = Process()
        p.executableURL = URL(fileURLWithPath: mpv)
        p.arguments = args
        p.environment = Tools.childEnvironment
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] ended in
            Task { @MainActor in
                guard let self, self.process === ended else { return }
                self.process = nil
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
    /// connection open for the life of the mpv process and drain its replies on a background thread.
    private func send(_ commands: [[Any]]) throws {
        var payload = Data()
        for c in commands {
            payload += try JSONSerialization.data(withJSONObject: ["command": c])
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
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: 16384)
            while read(fd, &buf, buf.count) > 0 {}   // discard replies and events
        }
    }

    private func closeConnection() {
        if let fd = ipcFD { close(fd) }
        ipcFD = nil
    }
}
