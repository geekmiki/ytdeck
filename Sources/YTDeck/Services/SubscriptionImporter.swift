import Foundation

struct ImportResult {
    var channels: [Channel]
    var groups: [ChannelGroup]
}

/// Reads subscription lists. Supported:
/// - FreeTube profiles (`profiles.db` or an exported `freetube-subscriptions-*.db`):
///   one JSON profile per line; later lines replace earlier ones with the same `_id`.
/// - FreeTube legacy JSON (array of profiles).
/// - NewPipe JSON export (`{"subscriptions":[{"url":…,"name":…}]}`).
/// - YouTube/Google Takeout `subscriptions.csv`.
enum SubscriptionImporter {
    static var freeTubeProfilesURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/FreeTube/profiles.db")
    }

    static func load(from url: URL) throws -> ImportResult {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ProcessError(message: "The file isn't text.")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.hasPrefix("{"), let r = try? parseNewPipe(trimmed), !r.channels.isEmpty { return r }
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{"), let r = parseFreeTube(trimmed), !r.channels.isEmpty { return r }
        if let r = parseCSV(trimmed), !r.channels.isEmpty { return r }
        throw ProcessError(message: "No subscriptions found. Expected a FreeTube, NewPipe or YouTube Takeout export.")
    }

    // MARK: FreeTube

    private static func parseFreeTube(_ text: String) -> ImportResult? {
        var profiles: [[String: Any]] = []
        if text.hasPrefix("["),
           let arr = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]] {
            profiles = arr
        } else {
            // NeDB-style: last line for an _id wins; "$$deleted" removes it.
            var byID: [String: [String: Any]] = [:]
            var order: [String] = []
            for line in text.split(whereSeparator: \.isNewline) {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                let id = obj["_id"] as? String ?? UUID().uuidString
                if obj["$$deleted"] as? Bool == true { byID[id] = nil; continue }
                if byID[id] == nil { order.append(id) }
                byID[id] = obj
            }
            profiles = order.compactMap { byID[$0] }
        }
        guard !profiles.isEmpty else { return nil }

        var channels: [String: Channel] = [:]
        var channelOrder: [String] = []
        var groups: [ChannelGroup] = []
        for p in profiles {
            let subs = p["subscriptions"] as? [[String: Any]] ?? []
            var ids: [String] = []
            for s in subs {
                guard let id = s["id"] as? String, id.hasPrefix("UC") else { continue }
                ids.append(id)
                if channels[id] == nil {
                    channelOrder.append(id)
                    channels[id] = Channel(id: id, name: s["name"] as? String ?? id, thumbnail: s["thumbnail"] as? String)
                }
            }
            let pid = p["_id"] as? String ?? UUID().uuidString
            if pid != "allChannels", !ids.isEmpty {
                groups.append(ChannelGroup(id: pid, name: p["name"] as? String ?? "Group", channelIDs: ids))
            }
        }
        let list = channelOrder.compactMap { channels[$0] }
        return ImportResult(channels: list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }, groups: groups)
    }

    // MARK: NewPipe

    private static func parseNewPipe(_ text: String) throws -> ImportResult? {
        guard let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let subs = obj["subscriptions"] as? [[String: Any]] else { return nil }
        let channels = subs.compactMap { s -> Channel? in
            guard let url = s["url"] as? String, let id = channelID(fromURL: url) else { return nil }
            return Channel(id: id, name: s["name"] as? String ?? id, thumbnail: nil)
        }
        return ImportResult(channels: channels, groups: [])
    }

    // MARK: CSV (Takeout: "Channel Id,Channel Url,Channel Title")

    private static func parseCSV(_ text: String) -> ImportResult? {
        var channels: [Channel] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let cols = line.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            }
            guard let first = cols.first, first.hasPrefix("UC"), first.count == 24 else { continue }
            channels.append(Channel(id: first, name: cols.count > 2 ? cols[2] : first, thumbnail: nil))
        }
        return ImportResult(channels: channels, groups: [])
    }

    static func channelID(fromURL s: String) -> String? {
        guard let r = s.range(of: "/channel/") else { return nil }
        let id = s[r.upperBound...].prefix { $0 != "/" && $0 != "?" }
        return id.hasPrefix("UC") ? String(id) : nil
    }
}
