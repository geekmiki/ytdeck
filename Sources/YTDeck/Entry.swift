import Foundation

@main
enum Entry {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--selftest" {
            Task { exit(await SelfTest.run(args: Array(args.dropFirst()))) }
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
