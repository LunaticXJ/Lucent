#if os(iOS)
import SwiftUI

private struct ServerPoster: View {
    let request: URLRequest?
    let cacheKey: String
    var body: some View {
        let width = LucentUI.catalogPosterRequestWidth
        LucentRemoteArtwork(request: request, cacheKey: "\(cacheKey)|w\(width)", maximumPixels: width * 3 / 2)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: LucentUI.cardRadius))
    }
}

struct MobileServerCatalogView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.colorScheme) private var colorScheme
    let catalog: String
    let refreshID: UUID
    @Binding var detailPresented: Bool
    @State private var jellyfinItems: [JellyfinItem] = []
    @State private var plexItems: [PlexItem] = []
    @State private var loading = false
    @State private var loadID = UUID()
    @State private var errorMessage: String?
    @State private var selectedItemID: UUID?
    @Namespace private var detailTransition
    @State private var selectedTransitionKey: String?
    @State private var nextStart = 0
    @State private var hasMore = true

    private var sourceID: UUID? {
        catalog.split(separator: ":", maxSplits: 1).last.flatMap { UUID(uuidString: String($0)) }
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if loading { LucentLoadingView(title: "正在读取服务器内容…") }
                if let errorMessage {
                    LucentStateView(title: "无法读取服务器内容", symbol: "wifi.exclamationmark", message: errorMessage, actionTitle: "重试") { Task { await load() } }
                }
                if !loading && errorMessage == nil && jellyfinItems.isEmpty && plexItems.isEmpty {
                    Text("服务器暂时没有可展示的影片。")
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    if let sourceID, let source = library.jellyfinSources.first(where: { $0.id == sourceID }),
                       let token = try? KeychainPasswordStore.jellyfinToken(for: sourceID) {
                        ForEach(jellyfinItems, id: \.id) { item in
                            Button {
                                selectedTransitionKey = "jellyfin:\(item.id)"
                                selectedItemID = library.openJellyfinItem(sourceID: sourceID, remote: item).id
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    ServerPoster(request: JellyfinClient.posterRequest(
                                        source: source, token: token, itemID: item.id, maxWidth: LucentUI.catalogPosterRequestWidth), cacheKey: "jellyfin|\(sourceID)|\(item.id)")
                                        .modifier(HomeMatchedSource(key: "jellyfin:\(item.id)",
                                                                    namespace: detailTransition))
                                    LucentPosterCaption(title: item.name, subtitle: item.displayYearText)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if let sourceID, let source = library.plexSources.first(where: { $0.id == sourceID }),
                       let token = try? KeychainPasswordStore.plexToken(for: sourceID) {
                        ForEach(plexItems, id: \.ratingKey) { item in
                            Button {
                                selectedTransitionKey = "plex:\(item.ratingKey)"
                                selectedItemID = library.openPlexItem(sourceID: sourceID, remote: item)?.id
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    ServerPoster(request: item.thumb.flatMap {
                                        PlexClient.posterRequest(source: source, token: token, thumb: $0)
                                    }, cacheKey: "plex|\(sourceID)|\(item.ratingKey)")
                                    .modifier(HomeMatchedSource(key: "plex:\(item.ratingKey)",
                                                                namespace: detailTransition))
                                    LucentPosterCaption(title: item.title, subtitle: item.year.map(String.init))
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if hasMore && !loading && errorMessage == nil {
                    Button("加载更多影片") { Task { await load(reset: false) } }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 50)
        }
        .navigationTitle(catalog.hasPrefix("plex:") ? "Plex" : "Jellyfin")
        .navigationBarTitleDisplayMode(.inline)
        .background(colorScheme == .dark
                    ? Color(red: 0.055, green: 0.071, blue: 0.094)
                    : Color(uiColor: .systemGroupedBackground))
        .task(id: "\(catalog)|\(refreshID.uuidString)") { await load() }
        .onChange(of: library.activeServerAddress(sourceID)) { _, _ in
            guard loading || errorMessage != nil else { return }
            Task { await load(reset: jellyfinItems.isEmpty && plexItems.isEmpty, retry: true) }
        }
        .refreshable { await load() }
        .navigationDestination(item: $selectedItemID) { id in
            Group {
                detailDestination(id)
            }.lucentSecondaryPage()
        }
        .onChange(of: selectedItemID) { _, value in detailPresented = value != nil }
    }

    @ViewBuilder private func detailDestination(_ id: UUID) -> some View {
        if #available(iOS 18.0, *), let selectedTransitionKey {
            MediaDetailView(itemID: id, onBack: { withAnimation { selectedItemID = nil } }).environmentObject(library)
                .navigationTransition(.zoom(sourceID: selectedTransitionKey, in: detailTransition))
        } else {
            MediaDetailView(itemID: id, onBack: { withAnimation { selectedItemID = nil } }).environmentObject(library)
        }
    }

    private func load(reset: Bool = true, retry: Bool = false) async {
        guard let sourceID else { return }
        if reset {
            nextStart = 0
            hasMore = true
            jellyfinItems = []
            plexItems = []
        }
        guard hasMore, reset || retry || !loading else { return }
        let request = UUID()
        loadID = request
        loading = true
        errorMessage = nil
        defer { if loadID == request { loading = false } }
        do {
            if catalog.hasPrefix("jellyfin:"),
               let source = library.jellyfinSources.first(where: { $0.id == sourceID }),
               let token = try KeychainPasswordStore.jellyfinToken(for: sourceID) {
                let page = try await JellyfinClient.browsePage(source: source, token: token,
                                                                start: nextStart)
                guard request == loadID, !Task.isCancelled else { return }
                let known = Set(jellyfinItems.map(\.id))
                jellyfinItems += page.filter { !known.contains($0.id) }
                nextStart += 60
                hasMore = page.count == 60
                if reset { try await library.synchronizeServerHome(sourceID: sourceID, emby: false, displayedItems: jellyfinItems) }
            } else if let source = library.plexSources.first(where: { $0.id == sourceID }),
                      let token = try KeychainPasswordStore.plexToken(for: sourceID) {
                let requestedAt = Date()
                let page = try await PlexClient.browsePage(source: source, token: token,
                                                           start: nextStart)
                guard request == loadID, !Task.isCancelled else { return }
                let known = Set(plexItems.map(\.ratingKey))
                plexItems += page.filter { !known.contains($0.ratingKey) }
                nextStart += 40
                hasMore = !page.isEmpty
                library.synchronizePlexHome(sourceID: sourceID, displayedItems: page, requestedAt: requestedAt)
            } else {
                errorMessage = "无法读取服务器授权，请在片源页面更新登录凭据。"
            }
        } catch {
            guard request == loadID, !Task.isCancelled else { return }
            errorMessage = "无法读取服务器内容：\(error.localizedDescription)"
        }
    }
}

/// The same poster and navigation path as the mobile server catalog, with
/// the library's secondary-page column count (including iPad).
struct MobilePersonGrid: View {
    @Binding var sort: WorksSort
    @EnvironmentObject private var library: LibraryStore
    let title: String
    let catalog: String
    let items: [JellyfinItem]
    let plex: [PlexItem]
    @State private var selected: UUID?
    @State private var folder: String?
    @State private var folderItems: [PlexItem]?
    @State private var folderError = false

    private var sourceID: UUID? {
        catalog.split(separator: ":").last.flatMap { UUID(uuidString: String($0)) }
    }

    private func request(_ item: JellyfinItem, _ id: UUID) -> URLRequest? {
        if let source = library.embySources.first(where: { $0.id == id }),
           let token = try? KeychainPasswordStore.embyToken(for: id) {
            return EmbyClient.posterRequest(source: source, token: token, itemID: item.id, maxWidth: LucentUI.catalogPosterRequestWidth)
        }
        if let source = library.jellyfinSources.first(where: { $0.id == id }),
           let token = try? KeychainPasswordStore.jellyfinToken(for: id) {
            return JellyfinClient.posterRequest(source: source, token: token, itemID: item.id, maxWidth: LucentUI.catalogPosterRequestWidth)
        }
        return nil
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                                     count: LucentUI.libraryColumnCount), alignment: .leading, spacing: 22) {
                if let id = sourceID {
                    ForEach(items, id: \.id) { item in
                        Button {
                            selected = catalog.hasPrefix("emby:") ? library.openEmbyItem(sourceID: id, remote: item).id
                                : library.openJellyfinItem(sourceID: id, remote: item).id
                        } label: {
                            CatalogPosterLabel(title: item.name, year: item.displayYearText) {
                                ServerPoster(request: request(item, id), cacheKey: "\(catalog)|\(item.id)")
                            }
                        }.buttonStyle(.plain)
                    }
                    if let source = library.plexSources.first(where: { $0.id == id }),
                       let token = try? KeychainPasswordStore.plexToken(for: id) {
                        ForEach(plex, id: \.ratingKey) { item in
                            Button {
                                if item.type == "show" || item.type == "season" { folder = item.ratingKey }
                                else { selected = library.openPlexItem(sourceID: id, remote: item)?.id }
                            } label: {
                                CatalogPosterLabel(title: item.title, year: item.year.map(String.init)) {
                                    ServerPoster(request: item.thumb.flatMap {
                                        PlexClient.posterRequest(source: source, token: token, thumb: $0)
                                    }, cacheKey: "\(catalog)|\(item.ratingKey)")
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 32)
        }
        .navigationTitle(title)
        .toolbar { if !items.isEmpty || plex.contains(where: { $0.type == "show" || $0.type == "movie" }) { ToolbarItem(placement: .topBarTrailing) { WorksSortMenu(sort: $sort) } } }.navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selected) { id in
            MediaDetailView(itemID: id, onBack: { selected = nil }).environmentObject(library)
        }
        .navigationDestination(item: $folder) { key in
            Group {
                if let folderItems {
                    MobilePersonGrid(sort: .constant(WorksSort()), title: plex.first { $0.ratingKey == key }?.title ?? title,
                                     catalog: catalog, items: [], plex: folderItems)
                } else if folderError {
                    LucentStateView(title: "无法读取服务器内容", symbol: "wifi.exclamationmark")
                } else {
                    LucentLoadingView(title: "正在读取服务器内容…")
                }
            }.task(id: key) {
                folderItems = nil
                folderError = false
                do {
                    guard let id = sourceID, let source = library.plexSources.first(where: { $0.id == id }),
                          let token = try KeychainPasswordStore.plexToken(for: id) else { throw URLError(.userAuthenticationRequired) }
                    var children: [PlexItem] = []
                    var seen = Set<String>()
                    while true {
                        try Task.checkCancellation()
                        let page = try await PlexClient.catalogPage(source: source, token: token, parentKey: key, start: children.count)
                        let fresh = page.filter { seen.insert($0.ratingKey).inserted }
                        children += fresh
                        if fresh.isEmpty || page.count < 60 { break }
                    }
                    guard !Task.isCancelled else { return }
                    folderItems = children
                } catch { if !Task.isCancelled { folderError = true } }
            }
        }
    }
}
#endif
