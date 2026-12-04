import SwiftUI

@MainActor
final class PlaylistPageModel: ObservableObject {
    let playlistID: String
    @Published var info: PlaylistInfo?
    @Published var videos: [Video] = []
    @Published var isLoading = false
    @Published var error: String?
    private var token: String?
    private var started = false

    init(playlistID: String) { self.playlistID = playlistID }

    var hasMore: Bool { token != nil }

    func start() {
        guard !started else { return }
        started = true
        load()
    }

    func load(more: Bool = false) {
        if more && token == nil { return }
        guard !isLoading else { return }
        isLoading = true
        let cont = more ? token : nil
        Task {
            defer { isLoading = false }
            do {
                let (info, page) = try await InnerTube.playlist(playlistID, continuation: cont)
                if let info { self.info = info }
                let have = Set(videos.map(\.id))
                videos += page.videos.filter { !have.contains($0.id) }
                token = page.videos.isEmpty ? nil : page.continuation
                Log.info("playlist \(playlistID): +\(page.videos.count) (total \(videos.count)), more: \(token != nil)")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Loads the remaining pages (up to `limit` videos) so Play All covers the whole playlist.
    func loadAll(limit: Int = 500) async {
        while token != nil, videos.count < limit {
            guard let (_, page) = try? await InnerTube.playlist(playlistID, continuation: token) else { break }
            let have = Set(videos.map(\.id))
            videos += page.videos.filter { !have.contains($0.id) }
            token = page.videos.isEmpty ? nil : page.continuation
        }
    }
}

struct PlaylistView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var model: PlaylistPageModel
    let search: String
    @ViewState private var startingAll = false

    init(playlistID: String, search: String) {
        _model = StateObject(wrappedValue: PlaylistPageModel(playlistID: playlistID))
        self.search = search
    }

    var body: some View {
        let list = search.isEmpty ? model.videos : model.videos.filter { $0.title.localizedCaseInsensitiveContains(search) }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().padding(.horizontal, 20)
                if list.isEmpty {
                    VStack(spacing: 8) {
                        if model.isLoading {
                            ProgressView()
                        } else if let e = model.error {
                            Text("Couldn't load this playlist").font(.headline)
                            Text(e).font(.caption).foregroundStyle(.secondary)
                            Button("Try Again") { model.load() }
                        } else {
                            Text("No videos.").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.top, 60)
                } else {
                    VideoGrid(videos: list) { if search.isEmpty { model.load(more: true) } }
                    if model.isLoading { ProgressView().frame(maxWidth: .infinity).padding(.bottom, 24) }
                }
            }
        }
        .onAppear { model.start() }
        .onChange(of: model.info) { if let i = model.info { state.playlistInfo[i.id] = i } }
    }

    private var header: some View {
        let info = model.info ?? state.playlistInfo[model.playlistID]
        let thumb = info?.thumbnail ?? model.videos.first?.thumbnailURL.absoluteString
        return HStack(alignment: .top, spacing: 18) {
            AsyncImage(url: thumb.flatMap(URL.init(string:))) { img in
                img.resizable().aspectRatio(16 / 9, contentMode: .fill)
            } placeholder: { Rectangle().fill(.quaternary) }
                .frame(width: 240, height: 135)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    Label(info?.videoCount ?? "\(model.videos.count) videos", systemImage: "list.and.film")
                        .font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 5))
                        .padding(6)
                }
            VStack(alignment: .leading, spacing: 6) {
                Text(info?.title ?? "Playlist").font(.title2.bold()).lineLimit(2)
                if let i = info, !i.channelName.isEmpty {
                    ChannelLink(id: i.channelID, name: i.channelName)
                }
                if let d = info?.description, !d.isEmpty {
                    Text(d).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                }
                HStack {
                    Button { playAll(shuffled: false) } label: { Label("Play All", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                    Button { playAll(shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                    Button { NSWorkspace.shared.open(URL(string: "https://www.youtube.com/playlist?list=\(model.playlistID)")!) } label: {
                        Image(systemName: "safari")
                    }
                    .help("Open on youtube.com")
                    if startingAll { ProgressView().controlSize(.small) }
                }
                .controlSize(.large)
                .disabled(model.videos.isEmpty)
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    /// Starts the first video right away, queueing the rest in mpv.
    private func playAll(shuffled: Bool) {
        startingAll = true
        Task {
            // Shuffle should draw from the whole playlist, so fetch the remaining pages first.
            // In order, start right away and queue later pages as they arrive.
            if shuffled { await model.loadAll() }
            let loaded = model.videos.filter { !$0.isLive }
            state.playAll(loaded, shuffled: shuffled)
            if !shuffled && model.hasMore {
                await model.loadAll()
                let have = Set(loaded.map(\.id))
                state.enqueue(model.videos.filter { !$0.isLive && !have.contains($0.id) })
            }
            startingAll = false
        }
    }
}

struct PlaylistCard: View {
    @EnvironmentObject var state: AppState
    let info: PlaylistInfo
    @ViewState private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: info.thumbnail.flatMap(URL.init(string:))) { img in
                img.resizable().aspectRatio(16 / 9, contentMode: .fill)
            } placeholder: { Rectangle().fill(.quaternary) }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipped()
                .overlay(alignment: .trailing) {
                    // A darker band on the right marks it as a playlist, like YouTube does.
                    VStack(spacing: 4) {
                        Image(systemName: "list.and.film").font(.system(size: 18, weight: .semibold))
                        Text(info.videoCount?.replacingOccurrences(of: " videos", with: "") ?? "").font(.caption.bold())
                    }
                    .foregroundStyle(.white)
                    .frame(width: 70).frame(maxHeight: .infinity)
                    .background(.black.opacity(0.65))
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(hover ? 0.85 : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(info.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                if !info.channelName.isEmpty { ChannelLink(id: info.channelID, name: info.channelName) }
                Text("Playlist\(info.videoCount.map { " · \($0)" } ?? "")").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { state.openPlaylist(info) }
        .contextMenu {
            Button("Open Playlist") { state.openPlaylist(info) }
            Button("Open in Browser") { NSWorkspace.shared.open(info.url) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(info.url.absoluteString, forType: .string)
            }
        }
        .help(info.title)
    }
}
