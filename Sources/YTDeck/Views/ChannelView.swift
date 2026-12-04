import SwiftUI

/// Loads one channel's tabs page by page.
@MainActor
final class ChannelPageModel: ObservableObject {
    let channelID: String
    @Published var info: ChannelInfo?
    @Published var tab: ChannelTab = .videos { didSet { if tab != oldValue { reset() } } }
    @Published var videos: [Video] = []
    @Published var isLoading = false
    @Published var error: String?
    private var token: String?
    private var started = false

    init(channelID: String) { self.channelID = channelID }

    var canLoadMore: Bool { token != nil && !isLoading }

    func start() {
        guard !started else { return }
        started = true
        load()
    }

    private func reset() {
        videos = []; token = nil; error = nil
        load()
    }

    func load(more: Bool = false) {
        if more && token == nil { return }
        guard !isLoading else { return }
        isLoading = true
        let tab = self.tab, cont = more ? token : nil
        Task {
            defer { isLoading = false }
            do {
                let (info, page) = try await InnerTube.channel(channelID, tab: tab, continuation: cont)
                guard tab == self.tab else { return }
                if let info { self.info = info }
                let have = Set(videos.map(\.id))
                var fresh = page.videos.filter { !have.contains($0.id) }
                if let name = self.info?.name { for i in fresh.indices { fresh[i].channelName = name } }
                videos += fresh
                Log.info("channel \(channelID) \(tab.rawValue): +\(fresh.count) (total \(videos.count)), header: \(self.info?.name ?? "none")")
                token = page.videos.isEmpty ? nil : page.continuation
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct ChannelView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var model: ChannelPageModel
    let search: String

    init(channelID: String, search: String) {
        _model = StateObject(wrappedValue: ChannelPageModel(channelID: channelID))
        self.search = search
    }

    var body: some View {
        let list = filtered
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                Picker("", selection: $model.tab) {
                    ForEach(ChannelTab.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 280)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)

                if list.isEmpty {
                    emptyState.frame(maxWidth: .infinity).padding(.top, 60)
                } else {
                    VideoGrid(videos: list, showChannel: false) {
                        if search.isEmpty { model.load(more: true) }
                    }
                    if model.isLoading {
                        ProgressView().frame(maxWidth: .infinity).padding(.bottom, 24)
                    }
                }
            }
        }
        .onAppear { model.start() }
        .onChange(of: model.info) { if let i = model.info { state.channelInfo[i.id] = i } }
    }

    private var filtered: [Video] {
        var v = model.videos
        // Until the page loads (or if it fails), show what the feed already has for this channel.
        if v.isEmpty && model.tab == .videos && !model.isLoading {
            v = state.videos.filter { $0.channelID == model.channelID && !$0.isShort }
        }
        guard !search.isEmpty else { return v }
        return v.filter { $0.title.localizedCaseInsensitiveContains(search) }
    }

    @ViewBuilder private var emptyState: some View {
        VStack(spacing: 8) {
            if model.isLoading {
                ProgressView()
            } else if let e = model.error {
                Text("Couldn't load this channel").font(.headline)
                Text(e).font(.caption).foregroundStyle(.secondary)
                Button("Try Again") { model.load() }
            } else {
                Text(search.isEmpty ? "Nothing here." : "No videos match “\(search)”.").foregroundStyle(.secondary)
            }
        }
    }

    private var header: some View {
        let info = model.info
        let id = model.channelID
        let name = info?.name ?? state.channelName(id)
        let avatar = info?.avatar ?? state.channel(id)?.thumbnail ?? state.channelInfo[id]?.avatar
        return VStack(alignment: .leading, spacing: 0) {
            if let b = info?.banner, let url = URL(string: b) {
                AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
                    .frame(height: 120).frame(maxWidth: .infinity).clipped()
            }
            HStack(alignment: .center, spacing: 16) {
                ChannelAvatar(channel: Channel(id: id, name: name, thumbnail: avatar), size: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.title2.bold())
                    Text([info?.subscribers, info?.videoCount].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                    if let d = info?.description, !d.isEmpty {
                        Text(d).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                if state.isSubscribed(id) {
                    Button("Subscribed") { state.unsubscribe(id) }
                        .help("Click to unsubscribe")
                } else {
                    Button("Subscribe") { state.subscribe(id: id, name: name, avatar: avatar) }
                        .buttonStyle(.borderedProminent)
                }
                Button { NSWorkspace.shared.open(URL(string: "https://www.youtube.com/channel/\(id)")!) } label: {
                    Image(systemName: "safari")
                }
                .help("Open on youtube.com")
            }
            .controlSize(.large)
            .padding(20)
        }
    }
}

/// The adaptive tile grid used by every video list. `onReachEnd` fires when the last tiles appear.
struct VideoGrid: View {
    let videos: [Video]
    var showChannel = true
    var reasons: [String: String] = [:]
    var onReachEnd: (() -> Void)? = nil
    @AppStorage(PrefKey.tileSize) private var tileSize = 280.0

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileSize, maximum: tileSize * 1.6), spacing: 18)],
                  alignment: .leading, spacing: 22) {
            ForEach(Array(videos.enumerated()), id: \.element.id) { i, v in
                VideoTile(video: v, showChannel: showChannel, reason: reasons[v.id])
                    .onAppear { if i >= videos.count - 4 { onReachEnd?() } }
            }
        }
        .padding(20)
    }
}
