import Foundation

/// Locates yt-dlp and mpv. Apps started from Finder don't inherit the shell PATH,
/// so we look in the usual Homebrew/MacPorts places too.
enum Tools {
    static let searchDirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin", "/bin"]

    /// PATH handed to child processes, so yt-dlp can find deno/ffmpeg.
    static var childPATH: String {
        var dirs = searchDirs
        if let p = ProcessInfo.processInfo.environment["PATH"] {
            dirs += p.split(separator: ":").map(String.init)
        }
        var seen = Set<String>()
        return dirs.filter { seen.insert($0).inserted }.joined(separator: ":")
    }

    static func find(_ name: String, override: String) -> String? {
        let fm = FileManager.default
        let o = (override as NSString).expandingTildeInPath
        if !o.isEmpty, fm.isExecutableFile(atPath: o) { return o }
        for dir in childPATH.split(separator: ":") {
            let p = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    static var ytdlp: String? { find("yt-dlp", override: Prefs.d.string(forKey: PrefKey.ytdlpPath) ?? "") }
    static var mpv: String? { find("mpv", override: Prefs.d.string(forKey: PrefKey.mpvPath) ?? "") }

    static var childEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = childPATH
        return env
    }
}

struct ProcessError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

enum ProcessRunner {
    /// Runs a command and returns stdout. Throws with stderr on a non-zero exit.
    /// Cancelling the calling task terminates the process.
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 60) async throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = Tools.childEnvironment
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                // Read pipes on background queues so large outputs never block the child.
                let outBox = DataBox(), errBox = DataBox()
                let group = DispatchGroup()
                group.enter(); group.enter()
                DispatchQueue.global().async { outBox.data = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                DispatchQueue.global().async { errBox.data = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }

                p.terminationHandler = { proc in
                    group.notify(queue: .global()) {
                        if proc.terminationStatus == 0 {
                            cont.resume(returning: outBox.data)
                        } else {
                            let msg = String(data: errBox.data, encoding: .utf8)?
                                .split(separator: "\n").filter { $0.contains("ERROR") }.last
                                .map(String.init) ?? "exit \(proc.terminationStatus)"
                            cont.resume(throwing: ProcessError(message: msg))
                        }
                    }
                }
                do {
                    try p.run()
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
                } catch {
                    try? out.fileHandleForWriting.close()
                    try? err.fileHandleForWriting.close()
                    cont.resume(throwing: error)
                }
            }
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
    }
}

/// Holds pipe output written by one reader thread and read after the DispatchGroup completes.
private final class DataBox: @unchecked Sendable { var data = Data() }
