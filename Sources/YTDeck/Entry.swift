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
        if args.first == "--sponsorblock", args.count > 1 {
            // Prints what the bundled mpv script receives for a video; used by the headless SponsorBlock check.
            Prefs.registerDefaults()
            print(SponsorBlock.scriptPath ?? "no script")
            print(SponsorBlock.scriptOption(for: args[1]) ?? "off")
            exit(0)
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
