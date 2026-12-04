import SwiftUI

struct VideoGridView: View {
    @EnvironmentObject var state: AppState
    let item: SidebarItem
    let search: String

    @AppStorage(PrefKey.hideShorts) private var hideShorts = true
    @AppStorage(PrefKey.hideWatched) private var hideWatched = false
    @AppStorage(PrefKey.tileSize) private var tileSize = 280.0

    var body: some View {
        let list = state.visibleVideos(for: item, search: search, hideShorts: hideShorts, hideWatched: hideWatched)
        Group {
            if list.isEmpty {
                VStack(spacing: 8) {
                    if state.isRefreshing { ProgressView() }
                    Text(state.isRefreshing ? "Fetching videos…" : emptyText).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: tileSize, maximum: tileSize * 1.6), spacing: 18)],
                              alignment: .leading, spacing: 22) {
                        ForEach(list) { v in
                            VideoTile(video: v, showChannel: !isChannel)
                        }
                    }
                    .padding(20)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Menu {
                    Toggle("Hide Shorts", isOn: $hideShorts)
                    Toggle("Hide Watched", isOn: $hideWatched)
                    Divider()
                    Picker("Tile Size", selection: $tileSize) {
                        Text("Small").tag(220.0)
                        Text("Medium").tag(280.0)
                        Text("Large").tag(360.0)
                    }
                } label: {
                    Label("View Options", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        }
    }

    private var isChannel: Bool { if case .channel = item { return true }; return false }

    private var emptyText: String {
        switch item {
        case .history: return "Nothing watched yet."
        default: return search.isEmpty ? "No videos. Try refreshing." : "No videos match “\(search)”."
        }
    }
}

struct VideoTile: View {
    @EnvironmentObject var state: AppState
    let video: Video
    var showChannel = true
    /// Set for recommendations: the watched video that led here.
    var reason: String? = nil

    @ViewState private var hovering = false
    @ViewState private var hoverTask: Task<Void, Never>?

    var body: some View {
        let isWatched = state.watched.contains(video.id)
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                AsyncImage(url: video.thumbnailURL, transaction: Transaction(animation: .easeOut(duration: 0.15))) { phase in
                    if let img = phase.image {
                        img.resizable().aspectRatio(16 / 9, contentMode: .fill)
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipped()
                .opacity(isWatched ? 0.55 : 1)

                badges
                    .padding(6)

                if state.playingID == video.id {
                    ZStack {
                        Color.black.opacity(0.35)
                        ProgressView().controlSize(.large).tint(.white)
                    }
                } else if hovering {
                    ZStack {
                        Color.black.opacity(0.15)
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(.white.opacity(0.92))
                            .shadow(radius: 6)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .bottom) {
                if isWatched {
                    Rectangle().fill(.red).frame(height: 3)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(video.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if showChannel {
                    ChannelLink(id: video.channelID, name: video.channelName)
                }
                Text(meta).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                if let reason {
                    Text("Because you watched “\(reason)”")
                        .font(.system(size: 11)).foregroundStyle(.tertiary).italic().lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { state.play(video) }
        .onHover { inside in
            hovering = inside
            hoverTask?.cancel()
            if inside {
                // A short pause filters out tiles the pointer only passes over.
                hoverTask = Task {
                    try? await Task.sleep(for: .milliseconds(200))
                    if !Task.isCancelled { state.prefetch(video) }
                }
            }
        }
        .contextMenu {
            Button("Play") { state.play(video) }
            Button("Open in Browser") { NSWorkspace.shared.open(video.watchURL) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(video.watchURL.absoluteString, forType: .string)
            }
            Divider()
            if isWatched {
                Button("Mark as Unwatched") { state.markWatched(video, false) }
            } else {
                Button("Mark as Watched") { state.markWatched(video, true) }
            }
            if reason != nil {
                Divider()
                Button("Not Interested") { state.notInterested(video) }
                Button("Don’t Recommend “\(video.channelName)”") { state.dontRecommendChannel(video) }
                if !video.channelID.isEmpty, state.channel(video.channelID) == nil {
                    Button("Subscribe to “\(video.channelName)”") { state.subscribe(to: video) }
                }
            }
        }
        .help(video.title)
    }

    @ViewBuilder private var badges: some View {
        if video.isUpcoming {
            badge("UPCOMING", color: .indigo)
        } else if video.isLive {
            badge("LIVE", color: .red)
        } else if video.isShort {
            badge("SHORT", color: .black.opacity(0.75))
        } else if let d = Format.duration(video.duration) {
            badge(d, color: .black.opacity(0.75))
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(color, in: RoundedRectangle(cornerRadius: 4))
    }

    private var meta: String {
        [Format.views(video.views), Format.ago(video.published)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A channel name that opens the channel page when clicked.
struct ChannelLink: View {
    @EnvironmentObject var state: AppState
    let id: String
    let name: String
    @ViewState private var hover = false

    var body: some View {
        Text(name)
            .font(.system(size: 12))
            .foregroundStyle(hover && !id.isEmpty ? .primary : .secondary)
            .underline(hover && !id.isEmpty)
            .lineLimit(1)
            .onHover { hover = $0 }
            .onTapGesture { if !id.isEmpty { state.openChannel(id: id, name: name) } }
    }
}
