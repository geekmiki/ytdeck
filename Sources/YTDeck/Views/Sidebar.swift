import SwiftUI

struct Sidebar: View {
    @EnvironmentObject var state: AppState
    @Binding var selection: SidebarItem?

    var body: some View {
        List(selection: $selection) {
            Section {
                Label("Subscriptions", systemImage: "play.square.stack").tag(SidebarItem.feed)
                Label("Recommended", systemImage: "sparkles").tag(SidebarItem.recommendations)
                Label("History", systemImage: "clock.arrow.circlepath").tag(SidebarItem.history)
                if !state.searchQuery.isEmpty {
                    Label(state.searchQuery, systemImage: "magnifyingglass").tag(SidebarItem.search).lineLimit(1)
                }
            }
            if !state.groups.isEmpty {
                Section("Groups") {
                    ForEach(state.groups) { g in
                        Label(g.name, systemImage: "folder").tag(SidebarItem.group(g.id))
                            .badge(g.channelIDs.count)
                    }
                }
            }
            if !state.channels.isEmpty {
                Section("Channels (\(state.channels.count))") {
                    ForEach(state.channels) { c in
                        HStack(spacing: 8) {
                            ChannelAvatar(channel: c, size: 20)
                            Text(c.name).lineLimit(1)
                        }
                        .tag(SidebarItem.channel(c.id))
                        .contextMenu {
                            Button("Open Channel in Browser") { NSWorkspace.shared.open(c.url) }
                            Divider()
                            Button("Unsubscribe", role: .destructive) { state.unsubscribe(c.id) }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

struct ChannelAvatar: View {
    let channel: Channel
    let size: CGFloat

    var body: some View {
        Group {
            if let s = channel.thumbnail, let url = URL(string: s) {
                AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { initials }
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var initials: some View {
        Circle().fill(.quaternary)
            .overlay(Text(channel.name.prefix(1)).font(.system(size: size * 0.5, weight: .semibold)))
    }
}
