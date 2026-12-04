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
                // Re-warm after the user quits the player, so the next video starts fast too.
                try? await Task.sleep(for: .seconds(1))
                self.warmUp()
            }
        }
        try p.run()
        process = p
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

    private func send(_ commands: [[Any]]) throws {
        guard let fd = connect() else { throw ProcessError(message: "Couldn't reach mpv.") }
        defer { close(fd) }
        var payload = Data()
        for c in commands {
            payload += try JSONSerialization.data(withJSONObject: ["command": c])
            payload += Data("\n".utf8)
        }
        let n = payload.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if n != payload.count { throw ProcessError(message: "Couldn't send the video to mpv.") }
    }
}
