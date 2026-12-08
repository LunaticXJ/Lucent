#if !os(iOS)
import SwiftUI

enum NativeEntryRoute: Hashable {
    case detail(UUID)
    case container(NativeCatalog, String, String)
}
extension NativeMediaEntry {
    @MainActor func destination(in library: LibraryStore) -> NativeEntryRoute? {
        if let plex, plex.type == "show" || plex.type == "season" {
            return .container(catalog, plex.ratingKey, plex.title)
        }
        if let remote, remote.isFolder == true, remote.type != "Series", remote.type != "Episode" {
            return .container(catalog, remote.id, remote.name)
        }
        return open(in: library).map { .detail($0.id) }
    }
}
struct NativeEntryPage: View {
    @EnvironmentObject private var library: LibraryStore
    let route: NativeEntryRoute
    var body: some View {
        switch route {
        case .detail(let id):
            MediaDetailView(itemID: id)
                #if os(tvOS)
                .toolbar(.hidden, for: .tabBar)
                #endif
        case .container(let catalog, let parent, let title):
            if let id = catalog.sourceID, let source = library.embySources.first(where: { $0.id == id }) {
                EmbyBrowserView(source: source, parentID: parent, title: title, embedded: true)
            } else { NativeServerBrowser(catalog: catalog, parentID: parent, title: title) }
        }
    }
}

#if os(macOS)
struct MacDeferredEntryPage: View {
    @EnvironmentObject private var library: LibraryStore
    let entry: NativeMediaEntry
    @State private var route: NativeEntryRoute?
    @State private var resolved = false

    var body: some View {
        Group {
            if let route {
                NativeEntryPage(route: route)
            } else if resolved {
                ContentUnavailableView("影片无法打开", systemImage: "film")
            } else {
                LucentLoadingView(title: "正在读取内容")
                    .task {
                        route = entry.destination(in: library)
                        resolved = true
                    }
            }
        }
    }
}
#endif

struct NativeServerBrowser: View {
    @EnvironmentObject private var library: LibraryStore
    let catalog: NativeCatalog
    var parentID: String?
    let title: String
    var rootLibraries = false
    @State private var entries: [NativeMediaEntry] = []
    @State private var next = 0
    @State private var more = true
    @State private var busy = false
    @State private var loaded = false
    @State private var error: String?
    @State private var selected: NativeEntryRoute?
    var body: some View {
        ScrollView {
            #if os(tvOS)
            TVSecondaryPageHeader(title: LocalizedStringKey(title)) { refreshButton }
            #endif
            LazyVGrid(columns: [GridItem(.adaptive(minimum: NativeLayout.gridMinimum, maximum: NativeLayout.gridMaximum), spacing: browserGridSpacing)], alignment: .leading, spacing: browserGridSpacing) {
                ForEach(entries) { entry in
                    Group {
                        #if os(macOS)
                        NavigationLink { MacDeferredEntryPage(entry: entry) } label: {
                            NativeMediaCard(entry: entry).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        #else
                        Button { selected = entry.destination(in: library) } label: {
                            NativeMediaCard(entry: entry, captionSpacing: 30)
                        }
                        .buttonStyle(.borderless)
                        .buttonBorderShape(.roundedRectangle)
                        #endif
                    }
                    .task { if entry.id == entries.suffix(6).first?.id { await load() } }
                }
            }
            #if os(tvOS)
            .padding(.horizontal, NativeLayout.pageInset)
            .padding(.top, TVMorePageLayout.gridTopInset)
            .padding(.bottom, 32)
            #else
            .padding(NativeLayout.pageInset)
            #endif
            if busy { LucentLoadingView(title: "正在读取内容").padding(30) }
            if let error { LucentStateView(title: "读取失败", message: error, actionTitle: "重试") { Task { await load() } } }
            if !busy && error == nil && entries.isEmpty { LucentStateView(title: "暂无影片", symbol: "film") }
            if more && !busy && error == nil && !entries.isEmpty { Button("加载更多") { Task { await load() } }.buttonStyle(.bordered).padding(24) }
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #else
        .background(LucentUI.page)
        #endif
        .lucentCollectionChrome(title: title, televisionMorePage: true) {
            refreshButton
        }
            .task { if !loaded { await load(reset: true) } }
            .navigationDestination(item: $selected) { NativeEntryPage(route: $0).environmentObject(library) }
    }
    private var refreshButton: some View {
        Button("刷新", systemImage: "arrow.clockwise") { Task { await load(reset: true) } }
            .disabled(busy)
    }

    private var browserGridSpacing: CGFloat {
        #if os(tvOS)
        48
        #else
        NativeLayout.gridSpacing
        #endif
    }
    private func load(reset: Bool = false) async {
        guard !busy, let id = catalog.sourceID else { return }
        if reset { next = 0; entries = []; more = true }
        guard more else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let page: [NativeMediaEntry]
            if let source = library.embySources.first(where: { $0.id == id }), let token = try KeychainPasswordStore.embyToken(for: id) {
                let response = try await EmbyClient.browse(source: source, token: token, parentID: parentID, startIndex: next, limit: 60,
                    itemType: parentID == nil && !rootLibraries ? "Movie,Series" : nil,
                    sort: parentID == nil ? .added : .name, ascending: parentID != nil,
                    includeMediaDetails: false)
                page = response.items.map { .init(catalog: catalog, remote: $0, plex: nil, local: nil) }
                more = next + response.items.count < response.totalCount
            } else if let source = library.jellyfinSources.first(where: { $0.id == id }), let token = try KeychainPasswordStore.jellyfinToken(for: id) {
                let response = try await JellyfinClient.directory(source: source, token: token, parentID: parentID, start: next)
                page = response.items.map { .init(catalog: catalog, remote: $0, plex: nil, local: nil) }
                more = next + response.items.count < response.total
            } else if let source = library.plexSources.first(where: { $0.id == id }), let token = try KeychainPasswordStore.plexToken(for: id) {
                let response = try await PlexClient.catalogPage(source: source, token: token, parentKey: parentID, start: next)
                page = response.map { .init(catalog: catalog, remote: nil, plex: $0, local: nil) }
                more = response.count >= 60
            } else { throw URLError(.userAuthenticationRequired) }
            try Task.checkCancellation()
            let known = Set(entries.map(\.id))
            let additions = page.filter { !known.contains($0.id) }
            entries += additions; next += page.count; loaded = true
            if additions.isEmpty { more = false }
        } catch is CancellationError { return }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
#if os(macOS)
struct MacSimilarMediaSection: View {
    @EnvironmentObject private var library: LibraryStore
    let item: MediaItem
    let itemID: String
    let base: String
    let user: String
    let token: String
    @State private var entries: [NativeMediaEntry] = []
    @State private var selected: NativeEntryRoute?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !entries.isEmpty {
                Text("类似作品").font(LucentUI.detailSectionTitleFont)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(entries) { entry in
                            Button { selected = entry.destination(in: library) } label: {
                                NativeMediaCard(entry: entry, showsProgress: false, captionSpacing: 6, homeCard: true)
                                    .frame(width: 136)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .task(id: itemID) {
            let key: String
            switch item.location {
            case .embyItem(let id, _): key = "emby:\(id)"
            case .jellyfinItem(let id, _): key = "jellyfin:\(id)"
            default: return
            }
            guard let catalog = NativeCatalog.all(in: library).first(where: { $0.id == key }) else { return }
            entries = []
            guard let results = try? await ServerDetailClient.similar(baseAddress: base, userID: user, itemID: itemID, token: token),
                  !Task.isCancelled else { return }
            entries = results.filter { $0.id != itemID && ($0.type == "Movie" || $0.type == "Series") }
                .map { NativeMediaEntry(catalog: catalog, remote: $0, plex: nil, local: nil) }
        }
        .navigationDestination(item: $selected) { NativeEntryPage(route: $0).environmentObject(library) }
    }
}
#endif
#endif
