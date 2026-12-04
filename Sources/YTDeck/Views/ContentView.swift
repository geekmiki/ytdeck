import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @ViewState private var search = ""
    @ViewState private var showImporter = false

    var body: some View {
        NavigationSplitView {
            Sidebar(selection: $state.selection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
        } detail: {
            detail
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Filter, or Return to search YouTube")
        .onSubmit(of: .search) {
            state.search(search)
            search = ""
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { state.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                    .disabled(state.backStack.isEmpty)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back (⌘[)")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if state.isRefreshing {
                    ProgressView(value: Double(state.refreshProgress.done), total: Double(max(state.refreshProgress.total, 1)))
                        .frame(width: 80)
                }
                Button { state.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .disabled(state.channels.isEmpty)
                    .help("Fetch the latest videos (⌘R)")
                Menu {
                    if state.hasFreeTubeData {
                        Button("Import from FreeTube") { state.importFreeTube() }
                    }
                    Button("Import from File…") { showImporter = true }
                } label: {
                    Label("Import Subscriptions", systemImage: "square.and.arrow.down")
                }
                .help("Import a FreeTube, NewPipe or YouTube Takeout subscriptions list")
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .json, .commaSeparatedText, .plainText]) { result in
            if case .success(let url) = result { state.importSubscriptions(from: url) }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { state.errorMessage != nil }, set: { if !$0 { state.errorMessage = nil } }
        )) {
            Button("OK") { state.errorMessage = nil }
        } message: {
            Text(state.errorMessage ?? "")
        }
    }

    @ViewBuilder private var detail: some View {
        if state.channels.isEmpty {
            EmptyLibraryView(showImporter: $showImporter)
        } else {
            switch selection {
            case .recommendations:
                RecommendationsView(search: search)
            case .search:
                SearchView()
            case .channel(let id):
                ChannelView(channelID: id, search: search).id(id)
            case .playlist(let id):
                PlaylistView(playlistID: id, search: search).id(id)
            case let item:
                VideoGridView(item: item, search: search)
            }
        }
    }

    private var selection: SidebarItem { state.selection ?? .feed }

    private var title: String {
        switch selection {
        case .search: return state.searchQuery.isEmpty ? "Search" : "“\(state.searchQuery)”"
        case .feed: return "Subscriptions"
        case .recommendations: return "Recommended"
        case .history: return "History"
        case .group(let id): return state.groups.first { $0.id == id }?.name ?? "Group"
        case .channel(let id): return state.channelName(id)
        case .playlist(let id): return state.playlistInfo[id]?.title ?? "Playlist"
        }
    }

    private var subtitle: String {
        if case .channel = selection { return "" }
        if case .playlist = selection { return "" }
        if selection == .search {
            return state.isSearching && state.searchResults.isEmpty ? "Searching YouTube…" : "\(state.searchResults.count) results"
        }
        if selection == .recommendations {
            if state.isRecommending { return "Updating recommendations…" }
            return state.recommendationsUpdated.map { "\(state.recommendations.count) videos · updated \(Format.ago($0) ?? "")" } ?? ""
        }
        if state.isRefreshing { return "Refreshing \(state.refreshProgress.done) of \(state.refreshProgress.total) channels…" }
        guard let d = state.lastRefresh else { return "" }
        var s = "Updated \(Format.ago(d) ?? "")"
        if !state.failedChannels.isEmpty { s += " · \(state.failedChannels.count) channels failed" }
        return s
    }
}

struct EmptyLibraryView: View {
    @EnvironmentObject var state: AppState
    @Binding var showImporter: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "play.rectangle.on.rectangle")
                .font(.system(size: 56)).foregroundStyle(.secondary)
            Text("No subscriptions yet").font(.title2.bold())
            Text("Import your subscriptions to build your feed.")
                .foregroundStyle(.secondary)
            HStack {
                if state.hasFreeTubeData {
                    Button("Import from FreeTube") { state.importFreeTube() }
                        .buttonStyle(.borderedProminent)
                }
                Button("Import from File…") { showImporter = true }
            }
            .controlSize(.large)
            Text("FreeTube (.db), NewPipe (.json) and YouTube Takeout (.csv) exports work.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RecommendationsView: View {
    @EnvironmentObject var state: AppState
    let search: String
    @AppStorage(PrefKey.hideWatched) private var hideWatched = false
    @AppStorage(PrefKey.tileSize) private var tileSize = 280.0

    var body: some View {
        let items = state.recommendations.filter { r in
            (!hideWatched || !state.watched.contains(r.video.id)) &&
                (search.isEmpty || r.video.title.localizedCaseInsensitiveContains(search)
                    || r.video.channelName.localizedCaseInsensitiveContains(search))
        }
        Group {
            if items.isEmpty {
                VStack(spacing: 12) {
                    if state.isRecommending {
                        ProgressView()
                        Text("Finding videos you might like…").foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "sparkles").font(.system(size: 48)).foregroundStyle(.secondary)
                        Text("No recommendations yet").font(.title3.bold())
                        Text("Watch a few videos and they'll show up here.").foregroundStyle(.secondary)
                        Button("Find Recommendations") { state.updateRecommendations(force: true) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: tileSize, maximum: tileSize * 1.6), spacing: 18)],
                              alignment: .leading, spacing: 22) {
                        ForEach(items) { r in
                            VideoTile(video: r.video, reason: r.reason)
                        }
                    }
                    .padding(20)
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button { state.updateRecommendations(force: true) } label: {
                    Label("New Recommendations", systemImage: "sparkles")
                }
                .help("Fetch fresh recommendations based on what you watched")
                .disabled(state.isRecommending)
            }
        }
        .task {
            let stale = state.recommendationsUpdated.map { Date().timeIntervalSince($0) > 3 * 3600 } ?? true
            if stale && !state.isRecommending { state.updateRecommendations() }
        }
    }
}
