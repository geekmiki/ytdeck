import Foundation

@main
enum Entry {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--selftest" {
            Task { exit(await SelfTest.run(args: Array(args.dropFirst()))) }
            dispatchMain()
        }
        YTDeckApp.main()
    }
}
