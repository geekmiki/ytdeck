import CryptoKit
import Foundation

/// SponsorBlock settings, and the per-file option that hands them to the bundled mpv script
/// (Resources/sponsorblock.lua), which fetches the segments and skips them during playback.
enum SponsorBlock {
    enum Action: String, CaseIterable, Identifiable {
        case skip, notify, off
        var id: String { rawValue }
        var label: String {
            switch self {
            case .skip: return "Skip automatically"
            case .notify: return "Ask (Enter to skip)"
            case .off: return "Don't skip"
            }
        }
    }

    struct Category: Identifiable {
        let id: String
        let name: String
        let detail: String
        let defaultAction: Action
        var prefKey: String { "sponsorBlock.\(id)" }
    }

    static let categories: [Category] = [
        Category(id: "sponsor", name: "Sponsor", detail: "Paid promotion or ads read by the creator", defaultAction: .skip),
        Category(id: "selfpromo", name: "Self-promotion", detail: "Merch, Patreon, their other channels", defaultAction: .notify),
        Category(id: "interaction", name: "Interaction reminder", detail: "“Like and subscribe”", defaultAction: .notify),
        Category(id: "intro", name: "Intro", detail: "Intro animation or opening with no content", defaultAction: .off),
        Category(id: "outro", name: "Endcards/credits", detail: "Credits and endscreens", defaultAction: .off),
        Category(id: "preview", name: "Preview/recap", detail: "Clips of what's coming or what happened", defaultAction: .off),
        Category(id: "filler", name: "Filler tangent", detail: "Off-topic jokes or tangents", defaultAction: .off),
        Category(id: "music_offtopic", name: "Non-music section", detail: "Talking in music videos", defaultAction: .off),
    ]

    static let enabledKey = "sponsorBlock.enabled"
    static let reportKey = "sponsorBlock.report"
    static let serverKey = "sponsorBlock.server"
    static let defaultServer = "https://sponsor.ajay.app"

    static var defaults: [String: Any] {
        var d: [String: Any] = [enabledKey: true, reportKey: true, serverKey: defaultServer]
        for c in categories { d[c.prefKey] = c.defaultAction.rawValue }
        return d
    }

    static func action(_ c: Category) -> Action {
        Action(rawValue: UserDefaults.standard.string(forKey: c.prefKey) ?? "") ?? c.defaultAction
    }

    /// The `script-opts-append` value for one video, or nil when SponsorBlock is off.
    static func scriptOption(for videoID: String) -> String? {
        let d = UserDefaults.standard
        guard d.bool(forKey: enabledKey) else { return nil }
        let cats = categories.compactMap { c -> String? in
            let a = action(c)
            return a == .off ? nil : "\(c.id)/\(a.rawValue)"
        }
        guard !cats.isEmpty else { return nil }
        // Only a 4-character prefix of the hash leaves the Mac, so the server can't tell which video is playing.
        let hash = SHA256.hash(data: Data(videoID.utf8)).map { String(format: "%02x", $0) }.joined().prefix(4)
        var server = (d.string(forKey: serverKey) ?? defaultServer).trimmingCharacters(in: .whitespaces)
        if server.isEmpty || server.contains("|") { server = defaultServer }
        while server.hasSuffix("/") { server.removeLast() }
        return "ytdeck_sb=\(videoID)|\(hash)|\(cats.joined(separator: "+"))|\(d.bool(forKey: reportKey) ? "yes" : "no")|\(server)"
    }

    /// The bundled mpv script: inside the app, or in the source tree when run from `swift build`.
    static var scriptPath: String? {
        if let p = Bundle.main.path(forResource: "sponsorblock", ofType: "lua") { return p }
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../Resources/sponsorblock.lua").standardized.path
        return FileManager.default.fileExists(atPath: src) ? src : nil
    }
}
