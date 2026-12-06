import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            PlaybackSettings().tabItem { Label("Playback", systemImage: "play.rectangle") }
            SponsorBlockSettings().tabItem { Label("SponsorBlock", systemImage: "forward.end.alt") }
            FeedSettings().tabItem { Label("Feed", systemImage: "list.bullet.rectangle") }
            ToolsSettings().tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 560)
        .padding(.vertical, 8)
    }
}

private struct PlaybackSettings: View {
    @AppStorage(PrefKey.maxHeight) private var maxHeight = 1080
    @AppStorage(PrefKey.codec) private var codec = VideoCodec.any.rawValue
    @AppStorage(PrefKey.preferHighFPS) private var preferHighFPS = true
    @AppStorage(PrefKey.customFormat) private var customFormat = ""
    @AppStorage(PrefKey.hwdec) private var hwdec = true
    @AppStorage(PrefKey.prefetchOnHover) private var prefetch = true
    @AppStorage(PrefKey.keepPlayerWarm) private var keepWarm = true
    @AppStorage(PrefKey.markWatchedOnPlay) private var markWatched = true
    @AppStorage(PrefKey.miniStart) private var miniStart = false
    @AppStorage(PrefKey.miniCorner) private var miniCorner = MiniCorner.bottomRight.rawValue
    @AppStorage(PrefKey.miniSize) private var miniSize = 25

    var body: some View {
        Form {
            Section("Quality") {
                Picker("Maximum resolution", selection: $maxHeight) {
                    Text("2160p (4K)").tag(2160)
                    Text("1440p").tag(1440)
                    Text("1080p").tag(1080)
                    Text("720p").tag(720)
                    Text("480p").tag(480)
                    Text("360p").tag(360)
                    Text("No limit").tag(0)
                }
                Picker("Preferred codec", selection: $codec) {
                    ForEach(VideoCodec.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Prefer 60 fps when available", isOn: $preferHighFPS)
                TextField("Custom yt-dlp format", text: $customFormat, prompt: Text("Overrides the options above"))
                LabeledContent("Format in use") {
                    Text(Prefs.formatSelector).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            Section("Start-up speed") {
                Toggle("Resolve the stream when the pointer rests on a video", isOn: $prefetch)
                Toggle("Keep mpv running in the background", isOn: $keepWarm)
                Toggle("Hardware decoding (VideoToolbox)", isOn: $hwdec)
            }
            Section {
                Toggle("Open videos in the mini player", isOn: $miniStart)
                Picker("Corner", selection: $miniCorner) {
                    ForEach(MiniCorner.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Picker("Size", selection: $miniSize) {
                    Text("Small").tag(15)
                    Text("Medium").tag(25)
                    Text("Large").tag(35)
                }
            } header: {
                Text("Mini player")
            } footer: {
                Text("A small window that floats above other windows in a corner of the screen, on every desktop. Switch with M in the player or ⇧⌘M in YTDeck. Drag it to move it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Mark videos as watched when played", isOn: $markWatched)
            }
        }
        .formStyle(.grouped)
        .onChange(of: maxHeight) { restartPlayer() }
        .onChange(of: codec) { restartPlayer() }
        .onChange(of: preferHighFPS) { restartPlayer() }
        .onChange(of: customFormat) { restartPlayer() }
        .onChange(of: hwdec) { restartPlayer() }
        .onChange(of: keepWarm) { restartPlayer() }
        .onChange(of: miniCorner) { MPVController.shared.updateMiniConfig() }
        .onChange(of: miniSize) { MPVController.shared.updateMiniConfig() }
    }

    private func restartPlayer() {
        Task { await StreamResolver.shared.clear() }
        MPVController.shared.shutdown()
        MPVController.shared.warmUp()
    }
}

private struct SponsorBlockSettings: View {
    @AppStorage(SponsorBlock.enabledKey) private var enabled = true
    @AppStorage(SponsorBlock.reportKey) private var report = true
    @AppStorage(SponsorBlock.serverKey) private var server = SponsorBlock.defaultServer

    var body: some View {
        Form {
            Section {
                Toggle("Skip sponsors and other segments (SponsorBlock)", isOn: $enabled)
                Text("Segments are submitted by the SponsorBlock community. Only a short hash prefix of the video id is sent, so the server can't tell what you watch. In the player, Enter skips an announced segment and b goes back to one that was skipped.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Categories") {
                ForEach(SponsorBlock.categories) { CategoryRow(category: $0) }
            }
            .disabled(!enabled)
            Section("Advanced") {
                Toggle("Count my skips on the server (helps segment authors)", isOn: $report)
                TextField("Server", text: $server, prompt: Text(SponsorBlock.defaultServer))
            }
            .disabled(!enabled)
        }
        .formStyle(.grouped)
    }

    private struct CategoryRow: View {
        let category: SponsorBlock.Category
        @AppStorage private var action: String

        init(category: SponsorBlock.Category) {
            self.category = category
            _action = AppStorage(wrappedValue: category.defaultAction.rawValue, category.prefKey)
        }

        var body: some View {
            Picker(selection: $action) {
                ForEach(SponsorBlock.Action.allCases) { Text($0.label).tag($0.rawValue) }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(category.name)
                    Text(category.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct FeedSettings: View {
    @AppStorage(PrefKey.hideShorts) private var hideShorts = true
    @AppStorage(PrefKey.hideWatched) private var hideWatched = false
    @AppStorage(PrefKey.enrichWithYtdlp) private var enrich = true
    @AppStorage(PrefKey.refreshOnLaunch) private var refreshOnLaunch = true
    @AppStorage(PrefKey.concurrency) private var concurrency = 8
    @AppStorage(PrefKey.useFreeTubeHistory) private var useFreeTube = true
    @EnvironmentObject var state: AppState
    @ViewState private var confirmClear = false

    var body: some View {
        Form {
            Section("Feed") {
                Toggle("Refresh when the app opens", isOn: $refreshOnLaunch)
                Toggle("Hide Shorts", isOn: $hideShorts)
                Toggle("Hide watched videos", isOn: $hideWatched)
                Toggle("Fetch durations and view counts with yt-dlp", isOn: $enrich)
                Stepper("Parallel yt-dlp jobs: \(concurrency)", value: $concurrency, in: 1...16)
            }
            Section("History") {
                LabeledContent("Watched in YTDeck", value: "\(state.history.count)")
                if state.hasFreeTubeHistory {
                    Toggle("Use FreeTube's watch history for recommendations", isOn: $useFreeTube)
                }
                LabeledContent("Hidden from recommendations", value: "\(state.hiddenVideos.count) videos, \(state.hiddenChannels.count) channels")
                Button("Clear History…", role: .destructive) { confirmClear = true }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Clear your watch history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { state.clearHistory() }
        } message: {
            Text("Recommendations use this history. This can't be undone.")
        }
    }
}

private struct ToolsSettings: View {
    @AppStorage(PrefKey.ytdlpPath) private var ytdlpPath = ""
    @AppStorage(PrefKey.mpvPath) private var mpvPath = ""
    @AppStorage(PrefKey.cookiesBrowser) private var cookies = ""
    @AppStorage(PrefKey.ytdlpExtraArgs) private var ytdlpArgs = ""
    @AppStorage(PrefKey.mpvExtraArgs) private var mpvArgs = ""
    @ViewState private var versions = ""

    var body: some View {
        Form {
            Section("Programs") {
                TextField("yt-dlp path", text: $ytdlpPath, prompt: Text(Tools.ytdlp ?? "Not found"))
                TextField("mpv path", text: $mpvPath, prompt: Text(Tools.mpv ?? "Not found"))
                if !versions.isEmpty { Text(versions).font(.caption.monospaced()).foregroundStyle(.secondary) }
            }
            Section("yt-dlp") {
                Picker("Use cookies from", selection: $cookies) {
                    Text("None").tag("")
                    ForEach(["safari", "firefox", "chrome", "brave", "edge", "vivaldi"], id: \.self) {
                        Text($0.capitalized).tag($0)
                    }
                }
                Text("Only needed for age-restricted or members-only videos. Reading cookies slows start-up a little.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Extra yt-dlp arguments", text: $ytdlpArgs, prompt: Text("e.g. --extractor-args youtube:player_client=web"))
            }
            Section("mpv") {
                TextField("Extra mpv arguments", text: $mpvArgs, prompt: Text("e.g. --volume=70 --fs"))
                Text("Your ~/.config/mpv/mpv.conf is also used.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await loadVersions() }
    }

    private func loadVersions() async {
        var parts: [String] = []
        if let y = Tools.ytdlp, let d = try? await ProcessRunner.run(y, ["--version"], timeout: 10) {
            parts.append("yt-dlp " + String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let m = Tools.mpv, let d = try? await ProcessRunner.run(m, ["--version"], timeout: 10) {
            parts.append(String(decoding: d, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? "")
        }
        versions = parts.joined(separator: "\n")
    }
}
