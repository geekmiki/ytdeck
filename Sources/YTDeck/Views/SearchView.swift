import SwiftUI

struct SearchView: View {
    @EnvironmentObject var state: AppState
    @AppStorage(PrefKey.hideShorts) private var hideShorts = true

    var body: some View {
        let results = state.searchResults.filter { !(hideShorts && $0.isShort) }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !state.searchChannels.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(state.searchChannels, id: \.id) { ChannelCard(info: $0) }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                    }
                }
                if results.isEmpty {
                    VStack(spacing: 8) {
                        if state.isSearching {
                            ProgressView()
                        } else if state.searchQuery.isEmpty {
                            Image(systemName: "magnifyingglass").font(.system(size: 40)).foregroundStyle(.secondary)
                            Text("Type in the search field and press Return to search YouTube.").foregroundStyle(.secondary)
                        } else {
                            Text("No results for “\(state.searchQuery)”.").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.top, 80)
                } else {
                    VideoGrid(videos: results) { state.loadMoreSearch() }
                    if state.isSearching { ProgressView().frame(maxWidth: .infinity).padding(.bottom, 24) }
                }
            }
        }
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
