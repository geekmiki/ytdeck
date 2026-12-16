import Foundation
import UniformTypeIdentifiers

/// Writes the subscriptions in formats other apps (and YTDeck's own importer) can read back.
enum SubscriptionExporter {
    enum Format: String, CaseIterable, Identifiable {
        case freeTube, newPipe, takeoutCSV, opml

        var id: String { rawValue }

        var title: String {
            switch self {
            case .freeTube: "FreeTube (.db)"
            case .newPipe: "NewPipe / Piped / LibreTube (.json)"
            case .takeoutCSV: "YouTube Takeout (.csv)"
            case .opml: "OPML for RSS readers (.opml)"
            }
        }

        var fileExtension: String {
            switch self {
            case .freeTube: "db"
            case .newPipe: "json"
            case .takeoutCSV: "csv"
            case .opml: "opml"
            }
        }

        var contentType: UTType {
            switch self {
            case .freeTube: UTType(filenameExtension: "db") ?? .data
            case .newPipe: .json
            case .takeoutCSV: .commaSeparatedText
            case .opml: UTType(filenameExtension: "opml") ?? .xml
            }
        }

        var defaultFileName: String {
            let date = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
            switch self {
            case .freeTube: return "freetube-subscriptions-\(date).db"
            case .newPipe: return "newpipe-subscriptions-\(date).json"
            case .takeoutCSV: return "subscriptions.csv"
            case .opml: return "youtube-subscriptions-\(date).opml"
            }
        }
    }

    static func export(channels: [Channel], groups: [ChannelGroup], as format: Format) throws -> Data {
        switch format {
        case .freeTube: return try freeTube(channels: channels, groups: groups)
        case .newPipe: return try newPipe(channels: channels)
        case .takeoutCSV: return Data(takeoutCSV(channels: channels).utf8)
        case .opml: return Data(opml(channels: channels, groups: groups).utf8)
        }
    }

    // MARK: FreeTube

    /// FreeTube's own export: one profile per line (NeDB). "All Channels" holds every channel;
    /// each group becomes another profile, so groups survive the round trip.
    static func freeTube(channels: [Channel], groups: [ChannelGroup]) throws -> Data {
        let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func subs(_ list: [Channel]) -> [[String: Any]] {
            list.map { c in
                var s: [String: Any] = ["id": c.id, "name": c.name]
                s["thumbnail"] = c.thumbnail ?? ""
                return s
            }
        }
        let palette = ["#d32f2f", "#7b1fa2", "#303f9f", "#0288d1", "#00796b", "#689f38", "#fbc02d", "#e64a19", "#5d4037", "#455a64"]
        var profiles: [[String: Any]] = [[
            "_id": "allChannels", "name": "All Channels",
            "bgColor": "#000000", "textColor": "#FFFFFF",
            "subscriptions": subs(channels),
        ]]
        for (i, g) in groups.enumerated() {
            let members = g.channelIDs.compactMap { byID[$0] }
            guard !members.isEmpty else { continue }
            profiles.append([
                "_id": g.id == "allChannels" ? "group-\(i)" : g.id, "name": g.name,
                "bgColor": palette[i % palette.count], "textColor": "#FFFFFF",
                "subscriptions": subs(members),
            ])
        }
        var out = Data()
        for p in profiles {
            out += try JSONSerialization.data(withJSONObject: p, options: [.sortedKeys, .withoutEscapingSlashes])
            out += Data("\n".utf8)
        }
        return out
    }

    // MARK: NewPipe

    /// NewPipe's subscriptions export, also read by Piped, LibreTube, Invidious and FreeTube.
    static func newPipe(channels: [Channel]) throws -> Data {
        let obj: [String: Any] = [
            "app_version": "0.27.0",
            "app_version_int": 1000,
            "subscriptions": channels.map { ["service_id": 0, "url": "https://www.youtube.com/channel/\($0.id)", "name": $0.name] as [String: Any] },
        ]
        return try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: YouTube Takeout CSV

    static func takeoutCSV(channels: [Channel]) -> String {
        var lines = ["Channel Id,Channel Url,Channel Title"]
        for c in channels {
            lines.append("\(c.id),http://www.youtube.com/channel/\(c.id),\(csvEscape(c.name))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func csvEscape(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0 == ";" || $0 == "\t" || $0.isNewline }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: OPML

    /// Every channel's RSS feed. Channels in a group go in a folder named after it;
    /// the others go in "YouTube Subscriptions".
    static func opml(channels: [Channel], groups: [ChannelGroup]) -> String {
        let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func outline(_ c: Channel, indent: String) -> String {
            let n = xmlEscape(c.name)
            return "\(indent)<outline text=\"\(n)\" title=\"\(n)\" type=\"rss\" xmlUrl=\"https://www.youtube.com/feeds/videos.xml?channel_id=\(c.id)\" htmlUrl=\"https://www.youtube.com/channel/\(c.id)\"/>"
        }
        var grouped = Set<String>()
        var body: [String] = []
        for g in groups {
            let members = g.channelIDs.compactMap { byID[$0] }
            guard !members.isEmpty else { continue }
            let n = xmlEscape(g.name)
            body.append("    <outline text=\"\(n)\" title=\"\(n)\">")
            body += members.map { outline($0, indent: "      ") }
            body.append("    </outline>")
            grouped.formUnion(members.map(\.id))
        }
        let rest = channels.filter { !grouped.contains($0.id) }
        if !rest.isEmpty {
            body.append("    <outline text=\"YouTube Subscriptions\" title=\"YouTube Subscriptions\">")
            body += rest.map { outline($0, indent: "      ") }
            body.append("    </outline>")
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="1.1">
          <head><title>YTDeck subscriptions</title></head>
          <body>
        \(body.joined(separator: "\n"))
          </body>
        </opml>

        """
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
