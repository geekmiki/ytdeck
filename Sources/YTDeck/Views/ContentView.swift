import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @ViewState private var selection: SidebarItem? = .feed
    @ViewState private var search = ""
    @ViewState private var showImporter = false

    var body: some View {
        NavigationSplitView {
            Sidebar(selection: $selection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
        } detail: {
            detail
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Filter videos")
        .toolbar {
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
            switch selection ?? .feed {
            case .recommendations:
                RecommendationsPlaceholder()
            case let item:
                VideoGridView(item: item, search: search)
            }
        }
    }

    private var title: String {
        switch selection ?? .feed {
        case .feed: return "Subscriptions"
        case .recommendations: return "Recommended"
        case .history: return "History"
        case .group(let id): return state.groups.first { $0.id == id }?.name ?? "Group"
        case .channel(let id): return state.channel(id)?.name ?? "Channel"
        }
    }

    private var subtitle: String {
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

struct RecommendationsPlaceholder: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles").font(.system(size: 48)).foregroundStyle(.secondary)
            Text("Recommendations are coming next").font(.title3.bold())
            Text("They'll be built from your watch history (\(state.history.count) videos so far).")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
