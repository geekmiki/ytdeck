import Foundation

struct ImportResult {
    var channels: [Channel]
    var groups: [ChannelGroup]
    var format: String = ""
    /// Entries that couldn't be turned into a channel (unknown handles, deleted channels…).
    var skipped: [String] = []
}

/// Reads subscription lists. The format is detected from the content, not the file name:
/// - FreeTube: `profiles.db` / exported `.db` (one JSON profile per line, later lines win), or a JSON array of profiles.
///   Profiles other than "All Channels" become groups.
/// - YouTube / Google Takeout: `subscriptions.csv` (any language), or the older `subscriptions.json`.
/// - NewPipe and Piped: `{"subscriptions":[{"url":…,"name":…}]}`.
/// - Invidious: `{"subscriptions":["UC…", …]}` (the JSON export), or its OPML export.
/// - LibreTube: `{"subscriptions":[{"channelId":…}], "groups":[…]}`; groups are kept.
/// - OPML (RSS readers, YouTube's old export): outlines with feed URLs; folders become groups.
/// - A plain list: one channel per line as a URL, a `UC…` id, or an `@handle`.
/// - Anything else that mentions channel ids (any JSON, HTML…), as a last resort.
/// Handles and custom URLs (`/c/…`, `/user/…`) are resolved to channel ids through YouTube,
/// and channels that come without a name get it from their RSS feed.
enum SubscriptionImporter {
    static var freeTubeProfilesURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/FreeTube/profiles.db")
    }

    /// What the file says, before anything is looked up online.
    struct Parsed {
        var format: String
        var channels: [Channel] = []
        var groups: [ChannelGroup] = []
        /// Handles or URLs that still need resolving to a channel id.
        var references: [String] = []
        /// For each reference, the groups it belongs to (plain lists and OPML can group by reference).
        var referenceGroups: [String: [String]] = [:]
    }

    static func load(from url: URL) async throws -> ImportResult {
        let parsed = try parse(Data(contentsOf: url))
        return try await resolve(parsed)
    }

    // MARK: Detection

    static func parse(_ data: Data) throws -> Parsed {
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw ProcessError(message: "The file isn't text.")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProcessError(message: "The file is empty.") }

        var candidates: [Parsed?] = []
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            if let obj = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) {
                candidates.append(parseJSON(obj))
            } else {
                candidates.append(parseFreeTubeLines(trimmed))   // NeDB: one JSON object per line
            }
        }
        if trimmed.hasPrefix("<") {
            candidates.append(parseOPML(trimmed))
        }
        if !trimmed.hasPrefix("{") && !trimmed.hasPrefix("[") && !trimmed.hasPrefix("<") {
            candidates.append(parseCSV(trimmed))
            candidates.append(parsePlainList(trimmed))
        }
        candidates.append(scanForIDs(trimmed))

        if let best = candidates.compactMap({ $0 }).first(where: { !$0.channels.isEmpty || !$0.references.isEmpty }) {
            return best
        }
        throw ProcessError(message: "No subscriptions found in this file. YTDeck reads FreeTube, YouTube Takeout (CSV or JSON), NewPipe, Piped, Invidious, LibreTube and OPML exports, or a list of channel links, ids or @handles.")
    }

    // MARK: JSON formats

    private static func parseJSON(_ obj: Any) -> Parsed? {
        if let arr = obj as? [[String: Any]] {
            // FreeTube's older export: an array of profiles.
            if arr.contains(where: { $0["subscriptions"] != nil }) { return freeTube(profiles: arr) }
            // YouTube's older Takeout `subscriptions.json`.
            if arr.contains(where: { $0["snippet"] != nil }) {
                var p = Parsed(format: "YouTube Takeout (JSON)")
                for item in arr {
                    guard let sn = item["snippet"] as? [String: Any],
                          let rid = sn["resourceId"] as? [String: Any],
                          let id = rid["channelId"] as? String, isChannelID(id) else { continue }
                    let thumbs = sn["thumbnails"] as? [String: Any]
                    let thumb = ((thumbs?["high"] ?? thumbs?["default"]) as? [String: Any])?["url"] as? String
                    p.channels.append(Channel(id: id, name: sn["title"] as? String ?? id, thumbnail: thumb))
                }
                return p
            }
            // A bare array of channel objects.
            return channelList(arr, format: "JSON")
        }
        if let strings = obj as? [String] {
            return parsePlainList(strings.joined(separator: "\n"))
        }
        guard let dict = obj as? [String: Any] else { return nil }

        // FreeTube single profile.
        if dict["subscriptions"] is [[String: Any]], dict["_id"] != nil || dict["bgColor"] != nil {
            return freeTube(profiles: [dict])
        }
        if let ids = dict["subscriptions"] as? [String] {
            var p = parsePlainList(ids.joined(separator: "\n"))
            p.format = "Invidious"
            return p
        }
        if let subs = dict["subscriptions"] as? [[String: Any]] {
            let format: String
            if (dict["format"] as? String)?.lowercased() == "piped" { format = "Piped" }
            else if dict["app_version"] != nil || dict["app_version_int"] != nil { format = "NewPipe" }
            else if subs.first?["channelId"] != nil { format = "LibreTube" }
            else { format = "NewPipe" }
            var p = channelList(subs, format: format)
            // LibreTube channel groups: [{"name": …, "channels": ["UC…"]}].
            for g in dict["groups"] as? [[String: Any]] ?? [] {
                let ids = (g["channels"] as? [String] ?? []).filter(isChannelID)
                if let name = g["name"] as? String, !ids.isEmpty {
                    p.groups.append(ChannelGroup(id: "import-\(name)", name: name, channelIDs: ids))
                }
            }
            return p
        }
        return nil
    }

    /// Channel objects with an id or URL under any of the usual keys.
    private static func channelList(_ items: [[String: Any]], format: String) -> Parsed {
        var p = Parsed(format: format)
        for s in items {
            let name = (s["name"] ?? s["title"] ?? s["author"] ?? s["channelName"]) as? String
            let thumb = (s["avatar"] ?? s["thumbnail"] ?? s["avatarUrl"]) as? String
            let idKeys = ["channelId", "channel_id", "authorId", "id", "ucid"]
            if let id = idKeys.lazy.compactMap({ s[$0] as? String }).first(where: isChannelID) {
                p.channels.append(Channel(id: id, name: name ?? id, thumbnail: thumb))
            } else if let url = (s["url"] ?? s["link"] ?? s["channelUrl"]) as? String {
                if let id = channelID(fromURL: url) {
                    p.channels.append(Channel(id: id, name: name ?? id, thumbnail: thumb))
                } else if let ref = reference(url) {
                    p.references.append(ref)
                }
            }
        }
        return p
    }

    // MARK: FreeTube

    private static func parseFreeTubeLines(_ text: String) -> Parsed? {
        // NeDB-style: the last line for an _id wins; "$$deleted" removes it.
        var byID: [String: [String: Any]] = [:]
        var order: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let id = obj["_id"] as? String ?? UUID().uuidString
            if obj["$$deleted"] as? Bool == true { byID[id] = nil; continue }
            if byID[id] == nil { order.append(id) }
            byID[id] = obj
        }
        let profiles = order.compactMap { byID[$0] }
        if profiles.contains(where: { $0["subscriptions"] != nil }) { return freeTube(profiles: profiles) }
        // One channel object per line (some tools export like this).
        return profiles.isEmpty ? nil : channelList(profiles, format: "JSON lines")
    }

    private static func freeTube(profiles: [[String: Any]]) -> Parsed {
        var p = Parsed(format: "FreeTube")
        var seen = Set<String>()
        for profile in profiles {
            var ids: [String] = []
            for s in profile["subscriptions"] as? [[String: Any]] ?? [] {
                guard let id = s["id"] as? String, isChannelID(id) else { continue }
                ids.append(id)
                if seen.insert(id).inserted {
                    p.channels.append(Channel(id: id, name: s["name"] as? String ?? id, thumbnail: s["thumbnail"] as? String))
                }
            }
            let pid = profile["_id"] as? String ?? UUID().uuidString
            if pid != "allChannels", !ids.isEmpty {
                p.groups.append(ChannelGroup(id: pid, name: profile["name"] as? String ?? "Group", channelIDs: ids))
            }
        }
        return p
    }

    // MARK: OPML

    private static func parseOPML(_ text: String) -> Parsed? {
        guard text.range(of: "<opml", options: .caseInsensitive) != nil || text.contains("<outline") else { return nil }
        let delegate = OPMLParser()
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = delegate
        parser.parse()
        var p = Parsed(format: "OPML")
        var seen = Set<String>()
        var groups: [String: [String]] = [:], groupOrder: [String] = []
        for o in delegate.outlines {
            let name = o.title
            var id: String?
            var ref: String?
            for u in [o.xmlUrl, o.htmlUrl].compactMap({ $0 }) {
                if let c = channelID(fromURL: u) { id = c; break }
                if ref == nil { ref = reference(u) }
            }
            if let id {
                if seen.insert(id).inserted { p.channels.append(Channel(id: id, name: name ?? id, thumbnail: nil)) }
                if let folder = o.folder {
                    if groups[folder] == nil { groupOrder.append(folder) }
                    groups[folder, default: []].append(id)
                }
            } else if let ref {
                p.references.append(ref)
                if let folder = o.folder { p.referenceGroups[ref, default: []].append(folder) }
            }
        }
        p.groups = groupOrder.map { ChannelGroup(id: "import-\($0)", name: $0, channelIDs: groups[$0] ?? []) }
        return p
    }

    private final class OPMLParser: NSObject, XMLParserDelegate {
        struct Outline { var title: String?; var xmlUrl: String?; var htmlUrl: String?; var folder: String? }
        var outlines: [Outline] = []
        private var stack: [String?] = []   // folder title for outlines that have children

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            guard name.lowercased() == "outline" else { return }
            let title = a["title"] ?? a["text"]
            let xml = a["xmlUrl"] ?? a["xmlurl"], html = a["htmlUrl"] ?? a["htmlurl"]
            if xml == nil && html == nil {
                stack.append(title)   // a folder
            } else {
                let folder = stack.compactMap { $0 }.last.flatMap { $0.isEmpty || $0.lowercased().contains("youtube subscriptions") ? nil : $0 }
                outlines.append(Outline(title: title, xmlUrl: xml, htmlUrl: html, folder: folder))
                stack.append(nil)
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name.lowercased() == "outline", !stack.isEmpty { stack.removeLast() }
        }
    }

    // MARK: CSV (Takeout: "Channel Id,Channel Url,Channel Title", header in the account's language)

    private static func parseCSV(_ text: String) -> Parsed? {
        var p = Parsed(format: "YouTube Takeout (CSV)")
        var seen = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let cols = csvFields(String(line))
            guard cols.count >= 2 else { continue }
            guard let id = cols.first(where: isChannelID) ?? cols.lazy.compactMap(channelID(fromURL:)).first else { continue }
            // The title is the column that is neither the id nor a URL.
            let name = cols.last { !$0.isEmpty && $0 != id && !$0.hasPrefix("http") } ?? id
            if seen.insert(id).inserted { p.channels.append(Channel(id: id, name: name, thumbnail: nil)) }
        }
        return p.channels.isEmpty ? nil : p
    }

    static func csvFields(_ line: String) -> [String] {
        var out: [String] = [], cur = "", quoted = false
        let it = Array(line)
        var i = 0
        while i < it.count {
            let c = it[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < it.count, it[i + 1] == "\"" { cur.append("\""); i += 1 } else { quoted = false }
                } else { cur.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "," || c == ";" || c == "\t" { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = "" }
            else { cur.append(c) }
            i += 1
        }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out
    }

    // MARK: Plain list

    /// One channel per line: a channel URL, a UC… id or an @handle. Text after the channel
    /// (e.g. "https://youtube.com/@foo  Foo's channel") is taken as its name. Lines that are
    /// only "# Name" or "[Name]" start a group.
    static func parsePlainList(_ text: String) -> Parsed {
        var p = Parsed(format: "List")
        var seen = Set<String>()
        var group: String?
        var groups: [String: [String]] = [:], groupOrder: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") || (line.hasPrefix("[") && line.hasSuffix("]")) {
                let g = line.trimmingCharacters(in: CharacterSet(charactersIn: "#[] "))
                group = g.isEmpty ? nil : g
                continue
            }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).map(String.init)
            guard let token = parts.first?.trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>")) else { continue }
            let name = parts.count > 1 ? parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t,-–—|\"")) : nil
            if let id = isChannelID(token) ? token : channelID(fromURL: token) {
                if seen.insert(id).inserted { p.channels.append(Channel(id: id, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? id, thumbnail: nil)) }
                if let group {
                    if groups[group] == nil { groupOrder.append(group) }
                    groups[group, default: []].append(id)
                }
            } else if let ref = reference(token) {
                p.references.append(ref)
                if let group { p.referenceGroups[ref, default: []].append(group) }
            }
        }
        p.groups = groupOrder.map { ChannelGroup(id: "import-\($0)", name: $0, channelIDs: groups[$0] ?? []) }
        return p
    }

    // MARK: Last resort

    private static func scanForIDs(_ text: String) -> Parsed? {
        guard let re = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])UC[A-Za-z0-9_-]{22}(?![A-Za-z0-9_-])"#) else { return nil }
        var p = Parsed(format: "channel ids found in the file")
        var seen = Set<String>()
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let id = String(text[Range(m.range, in: text)!])
            if seen.insert(id).inserted { p.channels.append(Channel(id: id, name: id, thumbnail: nil)) }
        }
        return p
    }

    // MARK: Online resolution

    /// Resolves handles and custom URLs to channel ids, and fills in missing names.
    static func resolve(_ parsed: Parsed) async throws -> ImportResult {
        var channels = parsed.channels
        var groups = parsed.groups
        var skipped: [String] = []
        var have = Set(channels.map(\.id))

        let refs = Array(Set(parsed.references))
        let resolved: [String: String] = await withTaskGroup(of: (String, String?).self) { g in
            var out: [String: String] = [:]
            var next = 0
            func add() { if next < refs.count { let r = refs[next]; next += 1; g.addTask { (r, try? await resolveReference(r)) } } }
            for _ in 0..<8 { add() }
            for await (r, id) in g {
                if let id { out[r] = id } else { skipped.append(r) }
                add()
            }
            return out
        }
        for r in parsed.references {
            guard let id = resolved[r] else { continue }
            if have.insert(id).inserted { channels.append(Channel(id: id, name: id, thumbnail: nil)) }
            for gname in parsed.referenceGroups[r] ?? [] {
                if let i = groups.firstIndex(where: { $0.name == gname }) {
                    if !groups[i].channelIDs.contains(id) { groups[i].channelIDs.append(id) }
                } else {
                    groups.append(ChannelGroup(id: "import-\(gname)", name: gname, channelIDs: [id]))
                }
            }
        }

        // Names for channels that arrived as bare ids.
        let unnamed = channels.indices.filter { channels[$0].name == channels[$0].id || channels[$0].name.isEmpty }
        if !unnamed.isEmpty {
            let ids = unnamed.map { channels[$0].id }
            let names: [String: String] = await withTaskGroup(of: (String, String?).self) { g in
                var out: [String: String] = [:]
                var next = 0
                func add() { if next < ids.count { let id = ids[next]; next += 1; g.addTask { (id, await channelName(id)) } } }
                for _ in 0..<8 { add() }
                for await (id, name) in g { if let name { out[id] = name }; add() }
                return out
            }
            for i in unnamed { if let n = names[channels[i].id] { channels[i].name = n } }
        }

        guard !channels.isEmpty else {
            throw ProcessError(message: "None of the channels in this file could be found on YouTube.")
        }
        channels.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        groups.removeAll { $0.channelIDs.isEmpty }
        return ImportResult(channels: channels, groups: groups, format: parsed.format, skipped: skipped)
    }

    /// `@handle`, `/c/name` or `/user/name` → UC… id, via YouTube's URL resolver.
    static func resolveReference(_ ref: String) async throws -> String? {
        let body: [String: Any] = ["url": "https://www.youtube.com/\(ref)"]
        let obj = try await InnerTube.post("navigation/resolve_url", body)
        let endpoint = obj["endpoint"] as? [String: Any]
        if let id = (endpoint?["browseEndpoint"] as? [String: Any])?["browseId"] as? String, isChannelID(id) { return id }
        return nil
    }

    /// The channel's name from its RSS feed (cheap, no API key).
    static func channelName(_ id: String) async -> String? {
        guard let url = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(id)"),
              let (data, resp) = try? await FeedService.session.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard let r = text.range(of: "<title>"), let e = text.range(of: "</title>", range: r.upperBound..<text.endIndex) else { return nil }
        let name = String(text[r.upperBound..<e.lowerBound])
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
        return name.isEmpty ? nil : name
    }

    // MARK: Helpers

    static func isChannelID(_ s: String) -> Bool {
        s.count == 24 && s.hasPrefix("UC") && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }

    /// UC… id from a channel URL or an RSS feed URL.
    static func channelID(fromURL s: String) -> String? {
        for marker in ["/channel/", "channel_id="] {
            if let r = s.range(of: marker) {
                let id = String(s[r.upperBound...].prefix { $0 != "/" && $0 != "?" && $0 != "&" && $0 != "#" })
                if isChannelID(id) { return id }
            }
        }
        return nil
    }

    /// A path YouTube can resolve: "@handle", "c/name" or "user/name".
    static func reference(_ token: String) -> String? {
        var t = token.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("@") {
            let h = t.prefix { !$0.isWhitespace && $0 != "/" && $0 != "?" }
            return h.count > 1 ? String(h) : nil
        }
        guard t.contains("youtube.com") || t.contains("youtu.be") else { return nil }
        if let r = t.range(of: "youtube.com/") { t = String(t[r.upperBound...]) } else { return nil }
        let path = t.split(separator: "?").first.map(String.init) ?? t
        let parts = path.split(separator: "/").map(String.init)
        guard let first = parts.first else { return nil }
        if first.hasPrefix("@") { return first }
        if (first == "c" || first == "user"), parts.count > 1 { return "\(first)/\(parts[1])" }
        return nil
    }
}
