import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private struct ServerPlaybackVersion: Identifiable {
    let id: String
    let title: String
    let mediaSourceID: String?
    let plexPartKey: String?
    let plexPartID: Int?
    let plexMediaIndex: Int?
    var mediaSource: JellyfinItem.MediaSource? = nil
    let streams: [JellyfinItem.MediaSource.Stream]
    let plexStreams: [PlexItem.MediaEntry.Part.Stream]
    let container: String?
    let features: PlaybackMediaFeatures
    var dolbyVisionStream: JellyfinItem.MediaSource.Stream? {
        streams.first(where: DolbyVisionSupport.isDolbyVision)
    }
    var isDolbyVision: Bool {
        if dolbyVisionStream != nil { return true }
        let markers = [features.dynamicRange, features.videoCodec]
            .compactMap { $0?.lowercased() }
        return markers.contains { $0.contains("dolby vision") || $0.contains("dovi") ||
            $0.contains("dvhe") || $0.contains("dvh1") }
    }
}

private extension MediaItem {
    var isMediaServerItem: Bool {
        switch location {
        case .jellyfinItem, .embyItem, .plexItem: true
        default: false
        }
    }
}

/// Person identifiers are local to a single server (or to the TMDB catalog).
struct PersonCreditRoute: Hashable, Sendable {
    enum Origin: Hashable, Sendable {
        case local, emby(UUID), jellyfin(UUID), plex(UUID)
    }
    let origin: Origin
    let key: String
    let name: String
    let plexFilter: String
    var tmdbID: Int? { Int(key.hasPrefix("tmdb-") ? String(key.dropFirst(5)) : key) }

    init(person: JellyfinItem.Person, item: MediaItem) {
        name = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = person.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fields = raw.split(separator: ":")
        plexFilter = fields.count == 3 && fields.first == "plex" ? String(fields[1]) : "actor"
        key = fields.count == 3 && fields.first == "plex" ? String(fields[2]) : raw
        switch item.location {
        case .embyItem(let id, _): origin = .emby(id)
        case .jellyfinItem(let id, _): origin = .jellyfin(id)
        case .plexItem(let id, _, _): origin = .plex(id)
        default: origin = .local
        }
    }

    // Match Swiftfin's person filter, scoped to the active server user.
    // A TMDB supplement has a different ID space; resolve it before querying.
    static func fetchWorks(request: URLRequest, userID: String, person: Self, sortBy: String = "DateCreated", ascending: Bool = false,
                           page: @Sendable (URLRequest) async throws -> ([JellyfinItem], Int)) async throws -> [JellyfinItem] {
        guard let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        var request = request
        var id = person.key
        if id.isEmpty || id.hasPrefix("tmdb-") {
            let base = url.deletingLastPathComponent()
            let peopleURL = url.path.hasSuffix("/Users/" + userID + "/Items")
                ? base.deletingLastPathComponent().deletingLastPathComponent() : base
            guard var lookup = URLComponents(url: peopleURL.appendingPathComponent("Persons"), resolvingAgainstBaseURL: false) else {
                throw URLError(.badURL)
            }
            lookup.queryItems = [.init(name: "UserId", value: userID), .init(name: "SearchTerm", value: person.name),
                                 .init(name: "Fields", value: "ProviderIds"), .init(name: "Limit", value: "100")]
            var search = request
            search.url = lookup.url
            let matches = try await page(search).0.filter { entry in
                if let target = person.tmdbID {
                    return entry.providerIds?.first { $0.key.lowercased() == "tmdb" }?.value == String(target)
                }
                return entry.name == person.name
            }
            guard matches.count == 1 else { throw URLError(.resourceUnavailable) }
            id = matches[0].id
        }
        guard !id.isEmpty else { throw URLError(.badServerResponse) }
        var result: [JellyfinItem] = []
        var seen = Set<String>()
        var offset = 0
        while true {
            try Task.checkCancellation()
            parts.queryItems = [
                .init(name: "UserId", value: userID), .init(name: "PersonIds", value: id),
                .init(name: "Recursive", value: "true"), .init(name: "IncludeItemTypes", value: "Movie,Series"),
                .init(name: "Fields", value: "ProviderIds,Genres,Overview,ProductionYear,CommunityRating"),
                .init(name: "EnableUserData", value: "true"), .init(name: "SortBy", value: sortBy),
                .init(name: "SortOrder", value: ascending ? "Ascending" : "Descending"), .init(name: "StartIndex", value: String(offset)),
                .init(name: "Limit", value: "80")
            ]
            request.url = parts.url
            let (items, total) = try await page(request)
            let before = result.count
            result += items.filter { ($0.type == "Movie" || $0.type == "Series") && seen.insert($0.id).inserted }
            offset += items.count
            if items.isEmpty || before == result.count || offset >= total { break }
        }
        return result
    }
}

extension LibraryStore {
    func plexPeople(for item: MediaItem) async -> [JellyfinItem.Person] {
        guard case .plexItem(let id, let key, _) = item.location,
              let source = plexSources.first(where: { $0.id == id }),
              let token = try? KeychainPasswordStore.plexToken(for: id),
              let movie = try? await PlexClient.item(source: source, token: token, ratingKey: key) else { return [] }
        var seen = Set<Int>()
        var result: [JellyfinItem.Person] = []
        for (filter, credits) in [("director", movie.Director), ("writer", movie.Writer), ("actor", movie.Role)] {
            for credit in credits ?? [] {
                guard let name = credit.tag, !name.isEmpty, let personID = credit.id, seen.insert(personID).inserted else { continue }
                let role = filter == "director" ? "导演".lucentLocalized : filter == "writer" ? "编剧".lucentLocalized : credit.role
                result.append(.init(id: "plex:\(filter):\(personID)", name: name, role: role, primaryImageTag: nil))
            }
        }
        return result
    }
}

struct WorksSort: Hashable, Sendable {
    var option: EmbyClient.BrowseSort = .added
    var ascending = false
    var isPlex = false
    var options: [EmbyClient.BrowseSort] {
        EmbyClient.BrowseSort.mixedOptions.filter { !isPlex || $0 != .critics }
    }
    mutating func choose(_ value: EmbyClient.BrowseSort) {
        if option == value && value != .random { ascending.toggle() }
        option = value
    }
}

struct WorksSortMenu: View {
    @Binding var sort: WorksSort
    var body: some View {
        Menu {
            SwiftUI.Section {
                ForEach(sort.options) { option in
                    let direction = sort.option == option && option != .random ? (sort.ascending ? " ↑" : " ↓") : ""
                    Toggle(isOn: Binding(get: { sort.option == option }, set: { _ in sort.choose(option) })) {
                        Text(option.title.lucentLocalized + direction)
                    }
                }
            } header: { Text("排序") }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                #if !os(macOS)
                .font(.system(size: 19, weight: .medium))
                #endif
        }
        .buttonStyle(.automatic)
        .accessibilityLabel("排序")
    }
}

private struct PersonWorksPage: View {
    @State private var sort: WorksSort
    init(person: PersonCreditRoute) {
        self.person = person
        var initial = WorksSort()
        if case .plex = person.origin { initial.isPlex = true }
        _sort = State(initialValue: initial)
    }
    @EnvironmentObject private var library: LibraryStore
    let person: PersonCreditRoute
    @State private var localIDs: Set<UUID>?
    @State private var remote: [JellyfinItem] = []
    @State private var plex: [PlexItem] = []
    @State private var catalogID = ""
    @State private var failed = false
    @State private var loading = true
    @State private var retry = 0
    var body: some View {
        ZStack {
            #if os(tvOS)
            TVAmbientBackground().ignoresSafeArea()
            #endif
            if let localIDs {
                LocalCatalogCollectionView(collection: .all, detailPresented: .constant(false),
                                           personName: person.name, personItems: localIDs)
            } else if loading {
                LucentLoadingView(title: "正在读取内容").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if failed {
                LucentStateView(title: "无法读取服务器内容", symbol: "wifi.exclamationmark", actionTitle: "重试") { retry += 1 }
            } else if remote.isEmpty && plex.isEmpty {
                LucentStateView(title: "暂无影片", symbol: "film", message: person.name)
            } else {
                serverGrid
            }
        }
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        #endif
        .task(id: retry) { await load() }
        .onChange(of: sort) { _, _ in retry += 1 }
    }

    @ViewBuilder private var serverGrid: some View {
        #if os(iOS)
        MobilePersonGrid(sort: $sort, title: person.name, catalog: catalogID, items: remote, plex: plex)
        #else
        let catalog = NativeCatalog(id: catalogID, name: person.name, asset: nil)
        let entries = remote.map { NativeMediaEntry(catalog: catalog, remote: $0, plex: nil, local: nil) }
            + plex.map { NativeMediaEntry(catalog: catalog, remote: nil, plex: $0, local: nil) }
        NativeShelfGrid(shelf: NativeShelf(id: "person:" + catalogID + ":" + person.key, title: person.name, entries: entries), worksSort: $sort)
        #endif
    }

    private func load() async {
        loading = remote.isEmpty && plex.isEmpty
        failed = false
        defer { if !Task.isCancelled { loading = false } }
        do {
            switch person.origin {
            case .local:
                guard let id = person.tmdbID, id > 0 else { throw URLError(.resourceUnavailable) }
                localIDs = await library.localPersonWorks(id)
            case .emby(let id):
                guard let source = library.embySources.first(where: { $0.id == id }),
                      let token = try KeychainPasswordStore.embyToken(for: id) else { throw URLError(.userAuthenticationRequired) }
                catalogID = "emby:" + id.uuidString
                remote = try await EmbyClient.personWorks(source: source, token: token, person: person, sort: sort)
            case .jellyfin(let id):
                guard let source = library.jellyfinSources.first(where: { $0.id == id }),
                      let token = try KeychainPasswordStore.jellyfinToken(for: id) else { throw URLError(.userAuthenticationRequired) }
                catalogID = "jellyfin:" + id.uuidString
                remote = try await JellyfinClient.personWorks(source: source, token: token, person: person, sort: sort)
            case .plex(let id):
                guard let source = library.plexSources.first(where: { $0.id == id }),
                      let token = try KeychainPasswordStore.plexToken(for: id) else { throw URLError(.userAuthenticationRequired) }
                catalogID = "plex:" + id.uuidString
                plex = try await PlexClient.personWorks(source: source, token: token, person: person, sort: sort)
            }
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}

struct MediaDetailView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
    @State private var playbackWindowOwner = UUID()
    #else
    @State private var playingItem: MediaItem?
    #endif
    @State private var editingItem: MediaItem?
    @State private var showMetadata = false
    @State private var activeDownloadTask: Task<Void, Never>?
    @State private var showSubtitleImporter = false
    @State private var extras: TMDBService.Extras?
    @State private var showExtraPicker = false
    @State private var showOnlineSubtitles = false
    @State private var extraSearch = ""
    @State private var serverVersions: [ServerPlaybackVersion] = []
    @State private var selectedServerMediaSourceID: String?
    @State private var forceRemoteVersion = false
    @State private var selectedTranscodeBitrate: Int?
    @State private var selectedAudioStreamIndex: Int?
    @State private var selectedSubtitleStreamIndex: Int?
    @State private var selectedPlexPartID: Int?
    @State private var selectedPlexMediaIndex = 0
    @State private var advancedDetailItem: MediaItem?
    @State private var similarItemID: UUID?
    let itemID: UUID
    @State private var selectedPerson: PersonCreditRoute?
    var onBack: (() -> Void)? = nil

    private var item: MediaItem? { library.visibleItems.first { $0.id == itemID } }

    private func goBack() {
        if let onBack { onBack() } else { dismiss() }
    }

    var body: some View {
            Group {
                if let item {
                    if item.identity?.seriesName != nil {
                        SeriesDetailView(showPerson: { selectedPerson = PersonCreditRoute(person: $0, item: item) }, item: item, onPlay: { selected in
                            selectedServerMediaSourceID = nil
                            selectedPlexPartID = nil
                            selectedPlexMediaIndex = 0
                            selectedAudioStreamIndex = nil
                            selectedSubtitleStreamIndex = nil
                            forceRemoteVersion = false
                            selectedTranscodeBitrate = nil
                            presentPlayback(selected)
                        }, onMore: { selected in advancedDetailItem = selected }, similarItemID: $similarItemID, onBack: goBack)

                    } else {
                        MovieDetailView(showPerson: { selectedPerson = PersonCreditRoute(person: $0, item: item) }, item: item, onPlay: { selected in
                            selectedServerMediaSourceID = nil
                            selectedPlexPartID = nil
                            selectedPlexMediaIndex = 0
                            selectedAudioStreamIndex = nil
                            selectedSubtitleStreamIndex = nil
                            forceRemoteVersion = false
                            selectedTranscodeBitrate = nil
                            presentPlayback(selected)
                        }, onMore: { advancedDetailItem = item }, similarItemID: $similarItemID, onBack: goBack)

                    }
                } else {
                    LucentStateView(title: "影片已移除", symbol: "film", actionTitle: "返回", action: goBack)
                }
            }
            .lucentSecondaryPage()
            .navigationTitle("")
            #if os(iOS)
            .toolbar(.visible, for: .navigationBar)
            .navigationBarBackButtonHidden(false)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            #elseif os(tvOS)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            #endif
            .lucentMediaDestination(item: $selectedPerson) { person in
                PersonWorksPage(person: person).environmentObject(library).lucentSecondaryPage()
            }
            .lucentMediaDestination(item: $similarItemID) { id in
                MediaDetailView(itemID: id, onBack: { similarItemID = nil })
            }
            .sheet(item: $advancedDetailItem) { selected in
                NavigationStack {
                    legacyDetail(selected)
                        .navigationTitle("更多选项")
                        .lucentNavigationTitleStyle()
                        .toolbar { Button("完成") { advancedDetailItem = nil } }
                }
            }
            .task(id: advancedDetailItem?.id) {
                if let selected = advancedDetailItem { await loadServerVersions(for: selected) }
            }
            #if !os(macOS)
            .discPlaybackCover(item: $playingItem, usesDetailSurface: true) { item in
                playbackContent(for: item)
            }
            #endif
            .task(id: itemID) { await loadServerVersions() }
            .sheet(item: $editingItem) { item in
                MediaEditView(item: item).environmentObject(library)
            }
            .sheet(isPresented: $showMetadata) {
                if let item {
                    MetadataMatchView(item: item).environmentObject(library)
                }
            }
            .sheet(isPresented: $showExtraPicker) {
                NavigationStack {
                    List {
                        ForEach(library.visibleItems.filter {
                            $0.id != itemID &&
                            (extraSearch.isEmpty || $0.title.localizedCaseInsensitiveContains(extraSearch))
                        }) { candidate in
                            let included = item?.extraItemIDs?.contains(candidate.id) == true
                            Button("\(included ? "✓ " : "")\(candidate.title)") {
                                library.setExtra(parentID: itemID, extraID: candidate.id,
                                                 included: !included)
                            }
                        }
                    }
                    .searchable(text: $extraSearch, prompt: "搜索附加片段")
                    .navigationTitle("管理附加片段")
                    .lucentNavigationTitleStyle()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showExtraPicker = false }
                        }
                    }
                }
            }
            #if os(iOS)
            .sheet(isPresented: $showOnlineSubtitles) {
                if let item { SubtitleSearchView(item: item).environmentObject(library) }
            }
            #elseif os(tvOS)
            .fullScreenCover(isPresented: $showOnlineSubtitles) { onlineSubtitleSheet }
            #else
            .sheet(isPresented: $showOnlineSubtitles) { onlineSubtitleSheet }
            #endif
            .alert("无法完成操作", isPresented: Binding(
                get: { library.errorMessage != nil },
                set: { if !$0 { library.errorMessage = nil } }
            )) {
                Button("好") { library.errorMessage = nil }
            } message: {
                Text(LocalizedStringKey(library.errorMessage ?? "未知错误"))
            }
            .task(id: "\(itemID.uuidString)|\(item?.metadata?.posterPath ?? "")|\(item?.serverPosterKey ?? "")") {
                await library.ensurePoster(id: itemID)
            }
            .task(id: item?.metadata?.providerID) {
                extras = nil
                guard let item, let id = item.metadata?.providerID else { return }
                extras = try? await TMDBService.extras(id: id,
                                                       television: item.identity?.seriesName != nil,
                                                       token: KeychainPasswordStore.metadataToken)
            }
            #if !os(tvOS)
            .fileImporter(isPresented: $showSubtitleImporter, allowedContentTypes: [.item]) { result in
                switch result {
                case .success(let url): library.importSubtitle(id: itemID, from: url)
                case .failure(let error): library.errorMessage = error.localizedDescription
                }
            }
            #endif
    }

    private func presentPlayback(_ selected: MediaItem) {
        #if os(macOS)
        let video = activeVersion(for: selected)?.streams.first { $0.type?.lowercased() == "video" }
        let ratio: CGFloat?
        if let width = video?.width, let height = video?.height, width > 0, height > 0 {
            ratio = CGFloat(width) / CGFloat(height)
        } else {
            ratio = nil
        }
        MacPlaybackWindow.shared.present(owner: playbackWindowOwner, item: selected, videoAspectRatio: ratio, onClose: {}) {
            playbackContent(for: selected)
        }
        #else
        var transaction = Transaction(animation: nil); transaction.disablesAnimations = true
        withTransaction(transaction) { playingItem = selected }
        #endif
    }

    private func legacyDetail(_ item: MediaItem) -> some View {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if let localURL = library.posterURL(for: item) {
                                LocalPosterView(url: localURL)
                                    .frame(maxWidth: .infinity, minHeight: 180)
                            } else if let posterURL = item.metadata?.posterURL {
                                LucentRemoteArtwork(request: URLRequest(url: posterURL), cacheKey: "tmdb|\(posterURL.absoluteString)", fitsImage: true)
                                .frame(maxWidth: .infinity, minHeight: 180)
                            } else {
                                Image(systemName: "film.stack")
                                    .font(.system(size: 72, weight: .ultraLight))
                                    .foregroundStyle(.tint)
                                    .frame(maxWidth: .infinity, minHeight: 180)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 20))
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.title).font(.largeTitle.bold())
                                if let label = item.identity?.episodeLabel {
                                    Text(label).foregroundStyle(.secondary)
                                }
                                Text(LocalizedStringKey(item.watched ? "已看完" : item.isInProgress ? "观看中" : "未观看"))
                                    .foregroundStyle(.secondary)
                                if item.progress > 0 { ProgressView(value: item.progress) }
                                if let version = activeVersion(for: item), version.isDolbyVision {
                                    Label("Dolby Vision" + (version.dolbyVisionStream.flatMap(DolbyVisionSupport.profile)
                                            .map { " P\($0)" } ?? ""),
                                          systemImage: "sparkles.tv")
                                        .font(.subheadline.weight(.semibold))
                                    if !DolbyVisionSupport.isApplePlaybackContainer(version.container) {
                                        Text("此版本为 \(version.container?.uppercased() ?? "未知") 容器；可选择 MP4/MOV 版本以保留杜比视界播放路径。")
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }

                            HStack {
                                Button(item.isInProgress ? "继续播放" : "播放", systemImage: "play.fill") {
                                    selectedServerMediaSourceID = nil
                                    selectedPlexPartID = nil
                                    selectedPlexMediaIndex = 0
                                    selectedAudioStreamIndex = nil
                                    selectedSubtitleStreamIndex = nil
                                    forceRemoteVersion = false
                                    selectedTranscodeBitrate = nil
                                    presentPlayback(item)
                                }
                                .buttonStyle(.borderedProminent)
                                .lucentResumeFill(item.isInProgress ? item.progress : 0)
                                Button(item.isFavorite ? "取消收藏" : "收藏",
                                       systemImage: item.isFavorite ? "star.fill" : "star") {
                                    library.toggleFavorite(id: item.id)
                                }
                                .buttonStyle(.bordered)
                            }
                            if !serverVersions.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("可用版本").font(.title3.bold())
                                    ForEach(serverVersions) { version in
                                        Button {
                                            selectVersion(version, item: item)
                                        } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: !version.isDolbyVision ?
                                                      "film" : "sparkles.tv")
                                                    .frame(width: 28)
                                                VStack(alignment: .leading, spacing: 4) {
                                                    Text(version.title).font(.subheadline.weight(.semibold))
                                                    Text([version.features.resolution,
                                                          version.features.videoCodec,
                                                          version.features.dynamicRange,
                                                          version.container?.uppercased()]
                                                        .compactMap { $0 }.joined(separator: " · "))
                                                        .font(.caption).foregroundStyle(.secondary)
                                                }
                                                Spacer()
                                                Image(systemName: version.id == activeVersion(for: item)?.id ?
                                                      "checkmark.circle.fill" : "play.fill")
                                                    .font(.caption)
                                            }
                                            .padding(12)
                                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            if item.isMediaServerItem {
                                if serverVersions.count > 1 {
                                    Menu("版本与画质") {
                                        ForEach(serverVersions) { version in
                                            Menu(version.title) {
                                                ForEach([20, 10, 5, 2], id: \.self) { megabits in
                                                    Button("\(megabits) Mbps") {
                                                        playTranscoded(version: version, bitrate: megabits * 1_000_000, item: item)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                if let version = serverVersions.first(where: {
                                    $0.mediaSourceID == selectedServerMediaSourceID
                                }) ?? serverVersions.first, !version.streams.isEmpty {
                                    Menu("转码音轨") {
                                        ForEach(version.streams.filter { $0.type == "Audio" && $0.index != nil }, id: \.index) { stream in
                                            Button(stream.displayTitle ?? stream.language ?? "音轨 \(stream.index ?? 0)") {
                                                selectedAudioStreamIndex = stream.index
                                            }
                                        }
                                    }
                                    Menu("转码字幕") {
                                        Button("关闭字幕") { selectedSubtitleStreamIndex = -1 }
                                        ForEach(version.streams.filter { $0.type == "Subtitle" && $0.index != nil }, id: \.index) { stream in
                                            Button(stream.displayTitle ?? stream.language ?? "字幕 \(stream.index ?? 0)") {
                                                selectedSubtitleStreamIndex = stream.index
                                            }
                                        }
                                    }
                                }
                                if case .plexItem = item.location,
                                   let version = serverVersions.first(where: { $0.plexMediaIndex == selectedPlexMediaIndex }) {
                                    Menu("转码音轨") {
                                        ForEach(version.plexStreams.filter { $0.streamType == 2 && $0.id != nil }, id: \.id) { stream in
                                            Button(stream.displayTitle ?? stream.language ?? "音轨 \(stream.id ?? 0)") {
                                                selectedPlexPartID = version.plexPartID
                                                selectedAudioStreamIndex = stream.id
                                            }
                                        }
                                    }
                                    Menu("转码字幕") {
                                        Button("关闭字幕") {
                                            selectedPlexPartID = version.plexPartID
                                            selectedSubtitleStreamIndex = 0
                                        }
                                        ForEach(version.plexStreams.filter { $0.streamType == 3 && $0.id != nil }, id: \.id) { stream in
                                            Button(stream.displayTitle ?? stream.language ?? "字幕 \(stream.id ?? 0)") {
                                                selectedPlexPartID = version.plexPartID
                                                selectedSubtitleStreamIndex = stream.id
                                            }
                                        }
                                    }
                                }
                                Menu("转码播放") {
                                    ForEach([20, 10, 5, 2], id: \.self) { megabits in
                                        Button("\(megabits) Mbps") {
                                            forceRemoteVersion = true
                                            selectedTranscodeBitrate = megabits * 1_000_000
                                            presentPlayback(item)
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                            }
                            if library.downloadedURL(for: item) != nil {
                                Button("移除离线文件", role: .destructive) { library.removeDownload(id: item.id) }
                                    .buttonStyle(.bordered)
                            } else if item.supportsDownload {
                                Button(library.hasPausedDownload(id: item.id) ? "继续下载" : "下载到本机",
                                       systemImage: "arrow.down.circle") {
                                    activeDownloadTask = Task { await library.download(id: item.id) }
                                }
                                .buttonStyle(.bordered)
                                .disabled(library.downloading.contains(item.id))
                                if library.hasPausedDownload(id: item.id),
                                   !library.downloading.contains(item.id) {
                                    Button("删除未完成下载", role: .destructive) {
                                        library.cancelDownload(id: item.id)
                                    }
                                }
                                if library.downloading.contains(item.id) {
                                    ProgressView(value: library.downloadProgress[item.id] ?? 0)
                                    Button("暂停下载") {
                                        Task { await library.pauseDownload(id: item.id) }
                                    }
                                    Button("取消下载") {
                                        activeDownloadTask?.cancel()
                                        library.cancelDownload(id: item.id)
                                    }
                                }
                            }
                            let attachedExtras = library.visibleItems.filter {
                                (item.extraItemIDs ?? []).contains($0.id)
                            }
                            if !attachedExtras.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("附加片段").font(.title3.bold())
                                    ForEach(attachedExtras) { extra in
                                        Button(extra.title, systemImage: "play.rectangle") {
                                            selectedServerMediaSourceID = nil
                                            forceRemoteVersion = false
                                            selectedTranscodeBitrate = nil
                                            presentPlayback(extra)
                                        }
                                    }
                                }
                            }

                            VStack(alignment: .leading, spacing: 12) {
                                detailRow("来源", sourceDescription(item))
                                detailRow("添加时间", item.addedAt.lucentFormatted())
                            if let date = item.lastPlayedAt {
                                    detailRow("上次播放", date.lucentFormatted())
                                }
                                if let duration = item.duration {
                                    detailRow("时长", duration.formatted(.number.precision(.fractionLength(0))) + " 秒")
                                }
                            }
                            if let summary = item.metadata?.summary ?? item.serverSummary, !summary.isEmpty {
                                Text(summary).font(.body)
                            }
                            if let rating = item.metadata?.rating {
                                Text("TMDB 评分：\(rating.formatted(.number.precision(.fractionLength(1))))")
                                    .font(.subheadline)
                            }
                            Picker("我的评分", selection: Binding(
                                get: { item.personalRating ?? 0 },
                                set: { library.setPersonalRating(id: item.id, rating: $0 == 0 ? nil : $0) }
                            )) {
                                Text("未评分").tag(0)
                                ForEach(1...10, id: \.self) { value in
                                    Text("\(value) / 10").tag(value)
                                }
                            }
                            if let cast = extras?.credits?.cast, !cast.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("演职员").font(.title3.bold())
                                    ForEach(Array(cast.prefix(12))) { person in
                                        Button {
                                            selectedPerson = PersonCreditRoute(person: .init(id: "tmdb-" + String(person.id), name: person.name,
                                                                                         role: person.character, primaryImageTag: nil), item: item)
                                        } label: {
                                            Text(person.character.map { "\(person.name) · \($0)" } ?? person.name)
                                                .font(.subheadline)
                                        }.buttonStyle(.plain)
                                    }
                                }
                            }
                            #if !os(tvOS)
                            if let trailers = extras?.videos?.results.filter({ $0.type == "Trailer" && $0.externalURL != nil }),
                               !trailers.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("预告片").font(.title3.bold())
                                    ForEach(trailers.prefix(5)) { trailer in
                                        if let url = trailer.externalURL { Link(trailer.name, destination: url) }
                                    }
                                }
                            }
                            #endif

                            VStack(alignment: .leading, spacing: 12) {
                                if library.activeProfile?.isChild != true {
                                Button("编辑资料") { editingItem = item }
                                Button("匹配在线资料") { showMetadata = true }
                                Button("管理附加片段") { extraSearch = ""; showExtraPicker = true }
                                Button("查找在线字幕") {
                                    showOnlineSubtitles = true
                                }
                                #if !os(tvOS)
                                Button("导入字幕文件") { showSubtitleImporter = true }
                                #endif
                                if library.subtitleURL(for: item) != nil {
                                    Button("移除导入的字幕", role: .destructive) {
                                        library.removeSubtitle(id: item.id)
                                    }
                                }
                                if !library.collections.isEmpty {
                                    Menu("加入合集") {
                                        ForEach(library.collections) { collection in
                                            let included = collection.itemIDs.contains(item.id)
                                            Button(included ? "✓ \(collection.name)" : collection.name) {
                                                library.setCollectionItem(collectionID: collection.id,
                                                                          itemID: item.id, included: !included)
                                            }
                                        }
                                    }
                                }
                                let childProfiles = library.viewerProfiles.filter(\.isChild)
                                if !childProfiles.isEmpty {
                                    Menu("儿童资料可见性") {
                                        ForEach(childProfiles) { profile in
                                            let visible = !profile.blockedItemIDs.contains(item.id)
                                            Button("\(profile.displayName)：\((visible ? "可见" : "隐藏").lucentLocalized)") {
                                                library.setChildVisibility(profileID: profile.id,
                                                                           itemID: item.id, visible: !visible)
                                            }
                                        }
                                    }
                                }
                                }
                                Button(item.watched ? "标记为未观看" : "标记为已看完") {
                                    if item.watched { library.markUnwatched(id: item.id) }
                                    else { library.markWatched(id: item.id) }
                                }
                            }
                            .buttonStyle(.bordered)
                            if item.metadata != nil {
                                Text("影片资料由 TMDB 提供。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: 700, alignment: .leading)
                        .padding(24)
                        .frame(maxWidth: .infinity)
                    }
    }

    @ViewBuilder private var onlineSubtitleSheet: some View {
        if let item {
            SubtitleSearchView(item: item).environmentObject(library)
                #if os(macOS)
                .frame(minWidth: 560, minHeight: 480)
                #endif
        }
    }

    @ViewBuilder private func playbackContent(for item: MediaItem) -> some View {
        PlaybackView(item: item,
                     serverMediaSourceID: selectedServerMediaSourceID,
                     serverContainer: activeVersion(for: item)?.container,
                     serverDolbyVision: activeVersion(for: item)?.isDolbyVision == true,
                     mediaFeatures: activeVersion(for: item)?.features ?? item.localPlaybackFeatures,
                     forceRemoteVersion: forceRemoteVersion,
                     transcodeBitrate: selectedTranscodeBitrate,
                     audioStreamIndex: selectedAudioStreamIndex,
                     subtitleStreamIndex: selectedSubtitleStreamIndex,
                     plexPartID: selectedPlexPartID,
                     plexMediaIndex: selectedPlexMediaIndex,
                     serverTracks: playbackTracks(for: item),
                     onSelectEpisode: { selected in
                         selectedServerMediaSourceID = nil
                         forceRemoteVersion = false
                         selectedTranscodeBitrate = nil
                         selectedAudioStreamIndex = nil
                         selectedSubtitleStreamIndex = nil
                         selectedPlexPartID = nil
                         selectedPlexMediaIndex = 0
                         presentPlayback(selected)
                     })
        .id(item.id)
        .environmentObject(library)
    }

    private func loadServerVersions(for overrideItem: MediaItem? = nil) async {
        guard let item = overrideItem ?? item else { return }
        serverVersions = []
        do {
            switch item.location {
            case .jellyfinItem(let sourceID, let itemID):
                guard let source = library.jellyfinSources.first(where: { $0.id == sourceID }),
                      let token = try KeychainPasswordStore.jellyfinToken(for: sourceID) else { return }
                let sources = try await JellyfinClient.versions(source: source, token: token, itemID: itemID)
                serverVersions = sources.enumerated().compactMap { index, source in
                    guard let id = source.id else { return nil }
                    return ServerPlaybackVersion(id: id,
                        title: source.name ?? "版本 \(index + 1) · \(source.container ?? "视频")",
                        mediaSourceID: id, plexPartKey: nil, plexPartID: nil,
                        plexMediaIndex: nil, mediaSource: source, streams: source.mediaStreams ?? [], plexStreams: [],
                        container: source.container, features: features(for: source))
                }
            case .embyItem(let sourceID, let itemID):
                guard let source = library.embySources.first(where: { $0.id == sourceID }),
                      let token = try KeychainPasswordStore.embyToken(for: sourceID) else { return }
                let sources = try await EmbyClient.versions(source: source, token: token, itemID: itemID)
                serverVersions = sources.enumerated().compactMap { index, source in
                    guard let id = source.id else { return nil }
                    return ServerPlaybackVersion(id: id,
                        title: source.name ?? "版本 \(index + 1) · \(source.container ?? "视频")",
                        mediaSourceID: id, plexPartKey: nil, plexPartID: nil,
                        plexMediaIndex: nil, mediaSource: source, streams: source.mediaStreams ?? [], plexStreams: [],
                        container: source.container, features: features(for: source))
                }
            case .plexItem(let sourceID, let ratingKey, _):
                guard let source = library.plexSources.first(where: { $0.id == sourceID }),
                      let token = try KeychainPasswordStore.plexToken(for: sourceID) else { return }
                let versions = try await PlexClient.versions(source: source, token: token,
                                                             ratingKey: ratingKey)
                serverVersions = versions.enumerated().compactMap { index, version in
                    guard let part = version.Part?.first else { return nil }
                    let resolution = version.videoResolution ?? "视频"
                    return ServerPlaybackVersion(id: part.key,
                        title: "版本 \(index + 1) · \(resolution)",
                        mediaSourceID: nil, plexPartKey: part.key, plexPartID: part.id,
                        plexMediaIndex: index, streams: [], plexStreams: part.streams ?? [],
                        container: (part.key as NSString).pathExtension,
                        features: PlaybackMediaFeatures(
                            container: (part.key as NSString).pathExtension,
                            videoCodec: version.videoCodec,
                            defaultStyledSubtitle: part.streams?.contains(where: {
                                $0.streamType == 3 && ["ass", "ssa"].contains($0.codec?.lowercased() ?? "")
                            }) == true,
                            audioCodec: version.audioCodec,
                            dynamicRange: part.streams?.first(where: { $0.streamType == 1 })?.videoProfile,
                            resolution: version.videoResolution))
                }
            default:
                serverVersions = []
            }
        } catch {
            serverVersions = []
        }
    }

    private func features(for source: JellyfinItem.MediaSource) -> PlaybackMediaFeatures {
        source.playbackFeatures
    }

    private func selectVersion(_ version: ServerPlaybackVersion, item: MediaItem) {
        var selected = item
        if let partKey = version.plexPartKey,
           case .plexItem(let sourceID, let ratingKey, _) = item.location {
            selected.location = .plexItem(sourceID: sourceID, ratingKey: ratingKey, partKey: partKey)
        }
        selectedServerMediaSourceID = version.mediaSourceID
        selectedPlexPartID = version.plexPartID
        selectedPlexMediaIndex = version.plexMediaIndex ?? 0
        selectedAudioStreamIndex = nil
        selectedSubtitleStreamIndex = nil
        forceRemoteVersion = true
        selectedTranscodeBitrate = nil
        presentPlayback(selected)
    }

    private func activeVersion(for item: MediaItem) -> ServerPlaybackVersion? {
        switch item.location {
        case .plexItem:
            return serverVersions.first(where: { $0.plexMediaIndex == selectedPlexMediaIndex })
                ?? serverVersions.first
        default:
            return serverVersions.first(where: { $0.mediaSourceID == selectedServerMediaSourceID })
                ?? serverVersions.first
        }
    }

    private func playbackTracks(for item: MediaItem) -> ServerPlaybackTracks {
        let version: ServerPlaybackVersion?
        if case .plexItem = item.location {
            version = serverVersions.first(where: { $0.plexMediaIndex == selectedPlexMediaIndex })
        } else {
            version = serverVersions.first(where: { $0.mediaSourceID == selectedServerMediaSourceID })
                ?? serverVersions.first
        }
        guard let version else { return .empty }
        if case .plexItem = item.location {
            return ServerPlaybackTracks(
                audio: version.plexStreams.filter { $0.streamType == 2 }.compactMap { stream in
                    stream.id.map { ServerPlaybackTrack(id: $0, title: PlaybackSession.audioLabel(stream.title, detail: stream.displayTitle ?? stream.language ?? "音轨 \($0)")) }
                },
                subtitles: version.plexStreams.filter { $0.streamType == 3 }.compactMap { stream in
                    stream.id.map { ServerPlaybackTrack(id: $0, title: stream.displayTitle ?? stream.language ?? "字幕 \($0)") }
                })
        }
        return ServerPlaybackTracks(
            mediaSource: version.mediaSource,
            audio: version.streams.filter { $0.type == "Audio" }.compactMap { stream in
                stream.index.map { ServerPlaybackTrack(id: $0, title: PlaybackSession.audioLabel(stream.title, detail: stream.displayTitle ?? stream.language ?? "音轨 \($0)")) }
            },
            subtitles: version.streams.filter { $0.type == "Subtitle" }.compactMap { stream in
                stream.index.map { ServerPlaybackTrack(id: $0, title: stream.displayTitle ?? stream.language ?? "字幕 \($0)") }
            })
    }

    private func playTranscoded(version: ServerPlaybackVersion, bitrate: Int, item: MediaItem) {
        selectedServerMediaSourceID = version.mediaSourceID
        selectedPlexPartID = version.plexPartID
        selectedPlexMediaIndex = version.plexMediaIndex ?? 0
        selectedAudioStreamIndex = nil
        selectedSubtitleStreamIndex = nil
        selectedTranscodeBitrate = bitrate
        forceRemoteVersion = true
        presentPlayback(item)
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(LocalizedStringKey(title)).foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
            Text(value)
        }
        .font(.subheadline)
    }

    private func sourceDescription(_ item: MediaItem) -> String {
        switch item.location {
        case .remote(let url): return url.host ?? url.absoluteString
        case .bookmark: return "本地文件"
        case .folderFile(let id, let path):
            let name = library.folders.first { $0.id == id }?.name ?? "文件夹"
            return "\(name) / \(path)"
        case .smbFile(let id, let path):
            let name = library.smbSources.first { $0.id == id }?.name ?? "SMB"
            return "\(name) / \(path)"
        case .webDAVFile(let id, let path):
            let name = library.webDAVSources.first { $0.id == id }?.name ?? "WebDAV"
            return "\(name) / \(path)"
        case .jellyfinItem(let id, _):
            let name = library.jellyfinSources.first { $0.id == id }?.name ?? "Jellyfin"
            return name
        case .embyItem(let id, _):
            let name = library.embySources.first { $0.id == id }?.name ?? "Emby"
            return name
        case .plexItem(let id, _, _):
            let name = library.plexSources.first { $0.id == id }?.name ?? "Plex"
            return name
        case .cloudFile(let id, _, let filename):
            let name = library.cloudSources.first { $0.id == id }?.name ?? "云盘"
            return "\(name) / \(filename)"
        }
    }
}


struct LocalPosterView: View {
    let url: URL
    var body: some View {
        #if os(macOS)
        if let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "film")
        }
        #else
        if let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "film")
        }
        #endif
    }
}


extension View {
    @ViewBuilder func lucentMediaDestination<Item: Hashable, Destination: View>(
        item: Binding<Item?>, @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        #if os(macOS)
        modifier(MacMediaSlide(item: item, destination: destination))
        #else
        navigationDestination(item: item, destination: destination)
        #endif
    }
}

#if os(macOS)
extension EnvironmentValues {
    @Entry var macSlidePage = false
    @Entry var macPageCovered = false
}

struct MacSlideTitle: PreferenceKey {
    static var defaultValue: String? { nil }

    static func reduce(value: inout String?, nextValue: () -> String?) {
        if let title = nextValue() { value = title }
    }
}

private struct MacChildPresented: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

// Allow the poster to extend under the window toolbar while clipping the
// moving pages at the sidebar boundary.
private struct MacSlideBounds: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: 0, dy: -rect.height))
    }
}

private struct MacMediaSlide<Item: Hashable, Destination: View>: ViewModifier {
    @Binding var item: Item?
    let destination: (Item) -> Destination
    @State private var hasChild = false
    @State private var pageTitle: String?
    @Environment(\.macPageCovered) private var covered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let presented = item != nil
        // Keep the previous page mounted, including its scroll position. Both
        // offsets use the detail column's actual width, independent of AppKit.
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack {
                content
                    .frame(width: width, height: proxy.size.height)
                    .environment(\.macPageCovered, covered || presented)
                    .allowsHitTesting(!presented)
                    .accessibilityHidden(presented)
                    // Slide the page without animating layout changes inside its shelves.
                    .transaction(value: presented) { $0.animation = nil }
                    .offset(x: presented ? -width : 0)
                if let item {
                    destination(item)
                        .environment(\.macSlidePage, true)
                        .onPreferenceChange(MacSlideTitle.self) { pageTitle = $0 }
                        .onPreferenceChange(MacChildPresented.self) { hasChild = $0 }
                        .frame(width: width, height: proxy.size.height)
                        .id(item)
                        .transition(.offset(x: width))
                        .zIndex(1)
                }
            }
            .animation(reduceMotion ? nil : .timingCurve(0.25, 0.1, 0.25, 1, duration: 0.48), value: presented)
        }
        .clipShape(MacSlideBounds())
        .transformPreference(MacChildPresented.self) { $0 = $0 || presented }
        .onChange(of: presented) { _, visible in
            if !visible {
                hasChild = false
                pageTitle = nil
            }
        }
        .toolbar {
            if presented && !hasChild && !covered {
                ToolbarItem(placement: .navigation) {
                    Button("返回", systemImage: "chevron.left") { item = nil }
                        .labelStyle(.iconOnly)
                        .keyboardShortcut("[", modifiers: .command)
                }
                if let pageTitle, !pageTitle.isEmpty {
                    if #available(macOS 26, *) {
                        ToolbarItem(placement: .navigation) { titleLabel(pageTitle) }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .navigation) { titleLabel(pageTitle) }
                    }
                }
            }
        }
    }

    private func titleLabel(_ title: String) -> some View {
        Text(LocalizedStringKey(title)).font(.headline).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func macCatalogDetail(itemID: Binding<UUID?>, library: LibraryStore) -> some View {
        lucentMediaDestination(item: itemID) { id in
            MediaDetailView(itemID: id, onBack: { itemID.wrappedValue = nil })
                .environmentObject(library)
        }
    }
}
#endif
