import Foundation

@main
enum Entry {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--selftest" {
            Task { exit(await SelfTest.run(args: Array(args.dropFirst()))) }
            dispatchMain()
        }
        if args.first == "--search" || args.first == "--channel", args.count > 1 {
            let arg = args.dropFirst().joined(separator: " ")
            Task { exit(args.first == "--search" ? await SelfTest.search(arg) : await SelfTest.channel(arg)) }
            dispatchMain()
        }
        if args.first == "--filters", args.count > 1 {
            Task { exit(await SelfTest.filters(args.dropFirst().joined(separator: " "))) }
            dispatchMain()
        }
        if args.first == "--playlists", args.count > 1 {
            Task { exit(await SelfTest.playlists(args.dropFirst().joined(separator: " "))) }
            dispatchMain()
        }
        if args.first == "--import", args.count > 1 {
            // Parses a subscriptions file (and resolves handles online) without touching the library.
            Task {
                do {
                    let r = try await SubscriptionImporter.load(from: URL(fileURLWithPath: args[1]))
                    print("\(r.format): \(r.channels.count) channels, groups \(r.groups.map { "\($0.name) (\($0.channelIDs.count))" }), skipped \(r.skipped)")
                    for c in r.channels.prefix(4) { print("   \(c.id) \(c.name)") }
                    exit(0)
                } catch { print("FAIL \(error.localizedDescription)"); exit(1) }
            }
            dispatchMain()
        }
        if args.first == "--export", args.count > 3, let format = SubscriptionExporter.Format(rawValue: args[1]) {
            // `--export freeTube|newPipe|takeoutCSV|opml <subscriptions-file> <output>`: converts a file
            // without touching the library (used to check that exports import back).
            Task {
                do {
                    let r = try await SubscriptionImporter.load(from: URL(fileURLWithPath: args[2]))
                    try SubscriptionExporter.export(channels: r.channels, groups: r.groups, as: format)
                        .write(to: URL(fileURLWithPath: args[3]))
                    print("exported \(r.channels.count) channels, \(r.groups.count) groups as \(format.rawValue)")
                    exit(0)
                } catch { print("FAIL \(error.localizedDescription)"); exit(1) }
            }
            dispatchMain()
        }
        if args.first == "--sponsorblock", args.count > 1 {
            // Prints what the bundled mpv script receives for a video; used by the headless SponsorBlock check.
            Prefs.registerDefaults()
            print(SponsorBlock.scriptPath ?? "no script")
            print(SponsorBlock.scriptOption(for: args[1]) ?? "off")
            exit(0)
        }
        if args.first == "--playtest", args.count > 1 {
            Task { exit(await SelfTest.play(args[1], args.count > 2 ? args[2] : nil)) }
            dispatchMain()
        }
        if args.first == "--recs" {
            Task { exit(await SelfTest.recommendations()) }
            dispatchMain()
        }
        if args.first == "--play", args.count > 1 {
            DistributedNotificationCenter.default().postNotificationName(.init("local.ytdeck.play"), object: args[1], deliverImmediately: true)
            exit(0)
        }
        YTDeckApp.main()
    }
}
