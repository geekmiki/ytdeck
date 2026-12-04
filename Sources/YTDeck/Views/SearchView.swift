import SwiftUI

struct SearchView: View {
    @EnvironmentObject var state: AppState
    @AppStorage(PrefKey.tileSize) private var tileSize = 280.0

    var body: some View {
        let results = state.filteredSearchResults
        let channelsOnly = state.searchFilters.kind == .channel
        let playlistsOnly = state.searchFilters.kind == .playlist
        VStack(spacing: 0) {
            SearchFilterBar()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if channelsOnly {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], alignment: .leading, spacing: 12) {
                            ForEach(state.searchChannels, id: \.id) { ChannelCard(info: $0) }
                        }
                        .padding(20)
                    } else if !state.searchChannels.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(state.searchChannels, id: \.id) { ChannelCard(info: $0) }
                            }
                            .padding(.horizontal, 20)
                            .padding(.top, 16)
                        }
                    }
                    if playlistsOnly {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileSize, maximum: tileSize * 1.6), spacing: 18)],
                                  alignment: .leading, spacing: 22) {
                            ForEach(Array(state.searchPlaylists.enumerated()), id: \.element.id) { i, p in
                                PlaylistCard(info: p)
                                    .onAppear { if i >= state.searchPlaylists.count - 4 { state.loadMoreSearch() } }
                            }
                        }
                        .padding(20)
                    } else if !channelsOnly && !state.searchPlaylists.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(state.searchPlaylists) { PlaylistCard(info: $0).frame(width: 240) }
                            }
                            .padding(.horizontal, 20)
                            .padding(.top, 16)
                        }
                    }
                    if !channelsOnly && !playlistsOnly && !results.isEmpty {
                        VideoGrid(videos: results) { state.loadMoreSearch() }
                    }
                    if state.isSearching {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                    } else if (channelsOnly ? state.searchChannels.isEmpty : playlistsOnly ? state.searchPlaylists.isEmpty : results.isEmpty) {
                        empty.frame(maxWidth: .infinity).padding(.top, 80)
                    }
                }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        VStack(spacing: 8) {
            if state.searchQuery.isEmpty {
                Image(systemName: "magnifyingglass").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Type in the search field and press Return to search YouTube.").foregroundStyle(.secondary)
            } else {
                Text("No results for “\(state.searchQuery)”\(state.searchFilters.isDefault ? "" : " with these filters").")
                    .foregroundStyle(.secondary)
                if !state.searchFilters.isDefault {
                    Button("Clear Filters") { state.setSearchFilters(SearchFilters()) }
                }
            }
        }
    }
}

/// YouTube-style filter menus above the search results.
struct SearchFilterBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let f = state.searchFilters
        HStack(spacing: 8) {
            chip("Upload date", value: f.uploadDate == .any ? nil : f.uploadDate.label) {
                ForEach(SearchFilters.UploadDate.allCases) { o in
                    check(o.label, f.uploadDate == o) { update { $0.uploadDate = o } }
                }
            }
            chip("Type", value: f.kind == .all ? nil : f.kind.label) {
                ForEach(SearchFilters.Kind.allCases) { o in
                    check(o.label, f.kind == o) { update { $0.kind = o } }
                }
            }
            chip("Duration", value: f.duration == .any ? nil : f.duration.label) {
                ForEach(SearchFilters.Duration.ordered) { o in
                    check(o.label, f.duration == o) { update { $0.duration = o } }
                }
            }
            chip("Features", value: f.features.isEmpty ? nil : f.features.sorted { $0.label < $1.label }.map(\.label).joined(separator: ", ")) {
                ForEach(SearchFilters.Feature.allCases) { o in
                    check(o.label, f.features.contains(o)) {
                        update { if $0.features.contains(o) { $0.features.remove(o) } else { $0.features.insert(o) } }
                    }
                }
                if !f.features.isEmpty {
                    Divider()
                    Button("Clear Features") { update { $0.features = [] } }
                }
            }
            chip("Sort by", value: f.sort == .relevance ? nil : f.sort.label) {
                ForEach(SearchFilters.Sort.allCases) { o in
                    check(o.label, f.sort == o) { update { $0.sort = o } }
                }
            }
            if !f.isDefault {
                Button("Clear") { state.setSearchFilters(SearchFilters()) }
                    .buttonStyle(.link)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func update(_ change: (inout SearchFilters) -> Void) {
        var f = state.searchFilters
        change(&f)
        state.setSearchFilters(f)
    }

    private func check(_ label: String, _ on: Bool, action: @escaping () -> Void) -> some View {
        Button { action() } label: {
            if on { Label(label, systemImage: "checkmark") } else { Text(label) }
        }
    }

    private func chip<C: View>(_ title: String, value: String?, @ViewBuilder content: () -> C) -> some View {
        Menu { content() } label: {
            Text(value.map { "\(title): \($0)" } ?? title)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .tint(value == nil ? nil : .accentColor)
        .fixedSize()
    }
}

struct ChannelCard: View {
    @EnvironmentObject var state: AppState
    let info: ChannelInfo

    var body: some View {
        HStack(spacing: 10) {
            ChannelAvatar(channel: Channel(id: info.id, name: info.name, thumbnail: info.avatar), size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.name).font(.headline).lineLimit(1)
                if let s = info.subscribers { Text(s).font(.caption).foregroundStyle(.secondary) }
            }
            if state.isSubscribed(info.id) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary).help("Subscribed")
            }
        }
        .padding(10)
        .frame(width: 260, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onTapGesture { state.openChannel(id: info.id, name: info.name) }
        .help("Open \(info.name)")
    }
}
