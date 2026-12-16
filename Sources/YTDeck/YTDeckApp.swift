import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // When run as a bare binary (swift run) make sure we get a Dock icon and focus.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in MPVController.shared.warmUp() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { MPVController.shared.shutdown() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}


struct YTDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state: AppState

    init() {
        Prefs.registerDefaults()
        URLCache.shared = URLCache(memoryCapacity: 96 << 20, diskCapacity: 1 << 30)
        _state = StateObject(wrappedValue: AppState())
    }

    var body: some Scene {
        WindowGroup("YTDeck") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 900, minHeight: 560)
                .task {
                    if Prefs.refreshOnLaunch { state.refresh() }
                    let stale = state.recommendationsUpdated.map { Date().timeIntervalSince($0) > 3 * 3600 } ?? true
                    if stale { state.updateRecommendations() }
                }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Refresh Feed") { state.refresh() }.keyboardShortcut("r")
            }
            CommandGroup(after: .importExport) {
                ExportSubscriptionsMenu(state: state)
            }
            CommandGroup(after: .toolbar) {
                Button("Mini Player") { MPVController.shared.toggleMini() }.keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView().environmentObject(state)
        }
    }
}
