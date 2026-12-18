import SwiftUI

struct DetailSkeletonBlock: View {
    var cornerRadius: CGFloat = 12
    var body: some View { LucentSkeleton(radius: cornerRadius) }
}

struct DetailActionSkeleton: View {
    var body: some View {
        HStack(spacing: 42) {
            DetailSkeletonBlock().frame(width: 24, height: 24)
            DetailSkeletonBlock().frame(width: 24, height: 24)
        }
        .padding(.top, 8)
        .accessibilityHidden(true)
    }
}

struct DetailMediaSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DetailSkeletonBlock().frame(width: 92, height: 22)
            HStack(spacing: 12) {
                DetailSkeletonBlock(cornerRadius: 18).frame(width: LucentUI.detailSize(144), height: 84)
                DetailSkeletonBlock(cornerRadius: 18).frame(width: LucentUI.detailSize(144), height: 84)
            }
        }
        .accessibilityHidden(true)
    }
}


struct SeriesArtwork: View {
    let baseAddress: String?
    let sourceID: UUID?
    let token: String?
    let itemID: String?
    let backdrop: Bool
    let fallback: URL?
    var preferredURL: URL? = nil
    var maximumWidth: Int = 600
    var fallbackToBackdrop = false
    var targetPixelSize: CGSize? = nil
    var fitPortraitArtwork = false
    @State private var serverLoading = true
    private var decodeLimit: Int { targetPixelSize == nil ? 1600 : 4096 }
    var onImage: ((LucentPlatformImage) -> Void)? = nil
    @State private var preferredImage: LucentPlatformImage?
    @State private var preferredFailed = false
    @State private var image: LucentPlatformImage?
    @State private var localImage: LucentPlatformImage?

    private func heroImage(_ image: LucentPlatformImage) -> some View {
        Image(lucentImage: image).resizable()
            .aspectRatio(contentMode: fitPortraitArtwork && image.size.width < image.size.height ? .fit : .fill)
    }

    var body: some View {
        Group {
            if let preferredImage {
                heroImage(preferredImage)
            } else if preferredURL != nil && !preferredFailed {
                DetailSkeletonBlock(cornerRadius: 0)
            } else if let image {
                heroImage(image)
            } else if let localImage {
                heroImage(localImage)
            } else {
                DetailSkeletonBlock(cornerRadius: 0)
            }
        }
        .clipped()
        .onChange(of: preferredImage ?? image ?? localImage) { _, loaded in
            if let loaded { onImage?(loaded) }
        }
        .task(id: "\(fallback?.absoluteString ?? "")|\(preferredFailed)|\(serverLoading)|\(maximumWidth)|\(targetPixelSize?.width ?? 0)x\(targetPixelSize?.height ?? 0)") {
            guard let fallback else { localImage = nil; return }
            if !fallback.isFileURL {
                guard !serverLoading, image == nil, preferredURL == nil || preferredFailed else { return }
            }
            let key = "detail-file|\(fallback.absoluteString)"
            let limit = targetPixelSize == nil ? maximumWidth : 4096
            if let cached = ArtworkImageDecoder.cachedImage(key: key, maximumPixelSize: limit, targetPixelSize: targetPixelSize) { localImage = cached; return }
            localImage = nil
            let data: Data?
            if fallback.isFileURL {
                data = await Task.detached(priority: .utility) { try? Data(contentsOf: fallback) }.value
            } else {
                data = try? await LocalMediaCache.shared.imageData(key: "tmdb|\(fallback.absoluteString)", fetch: {
                    let (data, response) = try await TMDBRoutes.shared.data(for: URLRequest(url: fallback))
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    return data
                })
            }
            guard let data, !Task.isCancelled else { return }
            let decoded = await ArtworkImageDecoder.image(data: data, key: key, maximumPixelSize: limit, targetPixelSize: targetPixelSize)
            guard !Task.isCancelled else { return }
            localImage = decoded
        }
        .task(id: "\(preferredURL?.absoluteString ?? "")|\(targetPixelSize?.width ?? 0)x\(targetPixelSize?.height ?? 0)") {
            preferredFailed = false
            guard let preferredURL else { preferredImage = nil; return }
            if let cached = ArtworkImageDecoder.cachedImage(key: "tmdb|\(preferredURL.absoluteString)", maximumPixelSize: decodeLimit, targetPixelSize: targetPixelSize) {
                if preferredImage !== cached { preferredImage = cached }
                return
            }
            preferredImage = nil
            guard let data = try? await LocalMediaCache.shared.imageData(
                    key: "tmdb|\(preferredURL.absoluteString)", fetch: {
                        let (data, response) = try await TMDBRoutes.shared.data(for: URLRequest(url: preferredURL))
                        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                            throw URLError(.badServerResponse)
                        }
                        return data
                    }),
                  !Task.isCancelled, let decoded = await ArtworkImageDecoder.image(data: data, key: "tmdb|\(preferredURL.absoluteString)", maximumPixelSize: decodeLimit, targetPixelSize: targetPixelSize) else {
                if !Task.isCancelled { preferredFailed = true }
                return
            }
            guard !Task.isCancelled else { return }
            preferredImage = decoded
        }
        .task(id: "\(baseAddress ?? "")|\(itemID ?? "")|\(backdrop)|\(preferredURL?.absoluteString ?? "")|\(preferredFailed)|\(maximumWidth)|\(targetPixelSize?.width ?? 0)x\(targetPixelSize?.height ?? 0)") {
            serverLoading = true
            defer { serverLoading = false }
            image = nil
            guard preferredURL == nil || preferredFailed else { return }
            guard let baseAddress, let token, let itemID, let base = URL(string: baseAddress) else { return }
            let cacheSource = sourceID?.uuidString ?? baseAddress
            let path = backdrop || fallbackToBackdrop ? "Backdrop/0" : "Primary"
            var components = URLComponents(url: base.appendingPathComponent("Items")
                .appendingPathComponent(itemID).appendingPathComponent("Images")
                .appendingPathComponent(path), resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "maxWidth", value: String(maximumWidth))]
            guard let url = components?.url else { return }
            var request = URLRequest(url: url)
            request.setValue(token, forHTTPHeaderField: "X-Emby-Token")
            if let data = try? await LocalMediaCache.shared.imageData(
                key: "server|\(cacheSource)|\(itemID)|\(path)|\(maximumWidth)", fetch: {
                    let (data, response) = try await URLSession.shared.data(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        throw URLError(.badServerResponse)
                    }
                    return data
                }),
               let decoded = await ArtworkImageDecoder.image(data: data, key: "server|\(cacheSource)|\(itemID)|\(path)|\(maximumWidth)", maximumPixelSize: targetPixelSize == nil ? maximumWidth : 4096, targetPixelSize: targetPixelSize) {
                guard !Task.isCancelled else { return }
                image = decoded
            } else if backdrop {
                components?.path = base.appendingPathComponent("Items")
                    .appendingPathComponent(itemID).appendingPathComponent("Images/Primary").path
                request.url = components?.url
                if let data = try? await LocalMediaCache.shared.imageData(
                    key: "server|\(cacheSource)|\(itemID)|Primary|\(maximumWidth)", fetch: {
                        let (data, response) = try await URLSession.shared.data(for: request)
                        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                            throw URLError(.badServerResponse)
                        }
                        return data
                    }) {
                    let decoded = await ArtworkImageDecoder.image(data: data, key: "server|\(cacheSource)|\(itemID)|Primary|\(maximumWidth)", maximumPixelSize: targetPixelSize == nil ? maximumWidth : 4096, targetPixelSize: targetPixelSize)
                    guard !Task.isCancelled else { return }; image = decoded
                }
            }
        }
    }
}

struct DetailTitleArtwork: View {
    let url: URL?
    let title: String
    var fallbackRequest: URLRequest? = nil
    var sourceID: UUID? = nil
    var maximumWidth: CGFloat = 310
    var maximumHeight: CGFloat = 125
    var foreground: Color = .white
    @Environment(\.colorScheme) private var colorScheme
    @State private var image: LucentPlatformImage?
    @State private var serverImage: LucentPlatformImage?
    @Environment(\.displayScale) private var logoScale
    private var logoWidth: Int { ArtworkSize.card(maximumWidth, scale: logoScale) }
    private var cachedLogo: LucentPlatformImage? {
        url.flatMap { ArtworkImageDecoder.cachedImage(key: "tmdb|\($0.absoluteString)", maximumPixelSize: logoWidth) }
    }
    var body: some View {
        Group {
            if let image = cachedLogo ?? image ?? serverImage {
                Image(lucentImage: image).resizable().scaledToFit()
                    .frame(maxWidth: maximumWidth, maxHeight: maximumHeight)
                    .accessibilityLabel(title)
            } else {
                Text(title)
                    .font(.system(size: 38, weight: .black, design: .rounded))
                    .multilineTextAlignment(.center)
                    .lineLimit(3).minimumScaleFactor(0.65)
                    .foregroundStyle(colorScheme == .light ? Color.white : foreground)
                    .shadow(color: colorScheme == .light ? .black.opacity(0.45) : .clear, radius: 2, y: 1)
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 8)
        .task(id: "\(url?.absoluteString ?? "")|\(logoWidth)") {
            image = cachedLogo
            guard image == nil, let url else { return }
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            let loaded = await load(request, key: "tmdb|\(url.absoluteString)")
            guard !Task.isCancelled else { return }
            image = loaded
        }
        .task(id: "\(fallbackRequest?.url?.absoluteString ?? "")|\(logoWidth)") {
            serverImage = nil
            guard var request = fallbackRequest, let url = request.url else { return }
            if var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let items = components.queryItems, items.contains(where: { $0.name == "maxWidth" }) {
                components.queryItems = items.map { $0.name == "maxWidth" ? URLQueryItem(name: "maxWidth", value: String(logoWidth)) : $0 }
                request.url = components.url
            }
            let key = sourceID.map { "logo|w\(logoWidth)|\($0)|\(url.pathComponents.suffix(4).joined(separator: "/"))" }
                ?? "logo|w\(logoWidth)|\(url.absoluteString)"
            if let cached = ArtworkImageDecoder.cachedImage(key: key, maximumPixelSize: logoWidth) { serverImage = cached; return }
            let loaded = await load(request, key: key)
            guard !Task.isCancelled else { return }
            serverImage = loaded
        }
    }
    private func load(_ request: URLRequest, key: String) async -> LucentPlatformImage? {
        guard let data = try? await LocalMediaCache.shared.imageData(key: key, fetch: {
            let (data, response) = try await TMDBRoutes.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 5_000_000 else { throw URLError(.badServerResponse) }
            return data
        }), !Task.isCancelled else { return nil }
        return await ArtworkImageDecoder.image(data: data, key: key, maximumPixelSize: logoWidth)
    }
}

struct SeriesDetailView: View {
    #if os(tvOS)
    @Namespace private var detailFocusScope
    @FocusState private var detailPlayFocused: Bool
    #endif
    @Environment(\.discPlaybackControlsHidden) private var discControlsHidden

    @Environment(\.displayScale) private var posterDisplayScale
    @Environment(\.contentLocalizationID) private var contentLocalizationID
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let item: MediaItem
    let onPlay: (MediaItem) -> Void
    let onMore: (MediaItem) -> Void
    var onBack: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    #if os(tvOS) || os(macOS)
    @State private var backgroundArtwork: LucentPlatformImage?
    #endif
    #if os(tvOS)
    @Environment(\.tvHomeArtworkSeed) private var homeArtworkSeed
    private var featuredArtwork: TVHomeArtworkSeed? {
        homeArtworkSeed?.localizationID == contentLocalizationID ? homeArtworkSeed : nil
    }
    @State private var posterPosition = TVArtworkScrollPosition()
    #elseif !os(macOS)
    @State private var posterLightColor = Color(red: 0.98, green: 0.95, blue: 0.96)
    private var detailBackground: Color { colorScheme == .dark ? Color(red: 0.25, green: 0.19, blue: 0.22) : posterLightColor }
    #endif

    private func updatePosterColors(_ image: LucentPlatformImage) {
        #if os(tvOS) || os(macOS)
        #if os(tvOS)
        if let seed = featuredArtwork?.backdrop, (seed.cgImage?.width ?? 0) >= (image.cgImage?.width ?? 0) { return }
        #endif
        backgroundArtwork = image
        #else
        posterLightColor = DetailPosterPalette.lightColor(from: image)
        #endif
    }
    private var detailInk: Color {
        #if os(macOS)
        .primary
        #else
        colorScheme == .dark ? .white : .black
        #endif
    }
    // Keep episode order and parsed timestamps tied to the loaded page, not focus changes.
    private struct EpisodeIndex: Sendable {
        let page: ServerEpisodeClient.SeriesPage?
        var byID: [String: Int] = [:]
        var bySeason: [Int: [JellyfinItem]] = [:]
        var seasons: [Int] = []
        var remoteDates: [String: Date] = [:]

        nonisolated init(_ page: ServerEpisodeClient.SeriesPage? = nil) {
            self.page = page
            guard let page else { return }
            for (index, episode) in page.episodes.enumerated() {
                if byID[episode.id] == nil { byID[episode.id] = index }
                if let season = episode.parentIndexNumber {
                    bySeason[season, default: []].append(episode)
                }
                remoteDates[episode.id] = episode.remoteStateDate
            }
            seasons = bySeason.keys.sorted()
        }

        func episode(_ id: String) -> JellyfinItem? {
            guard let index = byID[id] else { return nil }
            return page?.episodes[index]
        }
    }

    private struct EpisodeProgress {
        var watched: Set<String> = []
        var positions: [String: Double] = [:]
        var resumeID: String?
        var firstUnwatchedID: String?
    }

    @State private var episodeIndex = EpisodeIndex()
    @State private var progress = EpisodeProgress()
    @AppStorage(PlaybackProgressPolicy.minimumKey) private var minimumResumePercent = 5.0
    @AppStorage(PlaybackProgressPolicy.completionKey) private var completedPercent = 90.0
    private var page: ServerEpisodeClient.SeriesPage? { episodeIndex.page }
    @State private var season = 1
    private var episodePage: Int? {
        seasonEpisodes.firstIndex { $0.id == activeEpisode?.id }.map { $0 / episodeRangeSize }
    }
    #if os(iOS) || os(macOS)
    @State private var visibleEpisodeID: String?
    #endif
    #if os(tvOS)
    @FocusState private var focusedEpisodeID: String?
    @State private var episodeJump: EpisodeJump?

    private struct EpisodeJump: Equatable {
        let id: String
        let movesFocus: Bool
    }
    #endif
    @State private var showAllEpisodes = false
    @State private var editingEpisodes = false
    @State private var selectedEpisodeIDs: Set<String> = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var supplement: MediaMetadata?
    private var displayOverview: String? {
        if let text = page?.series.overview, !text.isEmpty { return text }
        return supplement?.summary
    }
    private var displayPeople: [JellyfinItem.Person]? {
        if let people = page?.series.people, !people.isEmpty { return people }
        return supplement?.cast?.map {
            .init(id: "tmdb-" + String($0.id), name: $0.name, role: $0.character, primaryImageTag: $0.profilePath)
        }
    }
    @State private var artwork: TMDBService.DetailArtwork?
    @State private var artworkResolved = false
    @State private var artworkRetriedID: Int?
    @State private var selectedEpisodeID: String?
    @State private var loadedDetailItemID: UUID?
    @State private var synopsisSheet: SynopsisSheet?
    @State private var serverConnection: (base: String, user: String, token: String,
                                          sourceID: UUID, emby: Bool)?
    @State private var localEpisodesByID: [String: MediaItem] = [:]

    private struct SynopsisSheet: Identifiable {
        let title: String
        let text: String
        var id: String { title }
    }

    private var server: (base: String, user: String, token: String, sourceID: UUID, emby: Bool)? {
        serverConnection
    }

    private func resolveServer() -> (base: String, user: String, token: String,
                                     sourceID: UUID, emby: Bool)? {
        switch item.location {
        case .embyItem(let sourceID, _):
            guard let source = library.embySources.first(where: { $0.id == sourceID }),
                  let token = try? KeychainPasswordStore.embyToken(for: sourceID) else { return nil }
            return (source.baseAddress, source.userID, token, sourceID, true)
        case .jellyfinItem(let sourceID, _):
            guard let source = library.jellyfinSources.first(where: { $0.id == sourceID }),
                  let token = try? KeychainPasswordStore.jellyfinToken(for: sourceID) else { return nil }
            return (source.baseAddress, source.userID, token, sourceID, false)
        default: return nil
        }
    }

    private var remoteID: String? {
        switch item.location {
        case .embyItem(_, let id), .jellyfinItem(_, let id): id
        default: nil
        }
    }
    private var episodes: [JellyfinItem] { page?.episodes ?? [] }
    private var seasons: [Int] { episodeIndex.seasons }
    private var seasonEpisodes: [JellyfinItem] { episodeIndex.bySeason[season] ?? [] }
    private var episodeRangeSize: Int {
        #if os(macOS)
        5
        #else
        10
        #endif
    }
    private var activeEpisode: JellyfinItem? {
        if let selectedEpisodeID, let selected = episodeIndex.episode(selectedEpisodeID) { return selected }
        if !isSeriesEntry, let entered = episodeIndex.episode(remoteID ?? item.id.uuidString) { return entered }
        if let id = progress.resumeID { return episodeIndex.episode(id) }
        if let remoteID, let entered = episodeIndex.episode(remoteID) { return entered }
        if let id = progress.firstUnwatchedID { return episodeIndex.episode(id) }
        return episodes.first
    }
    private var activeLocalItem: MediaItem? {
        guard let activeEpisode else { return nil }
        return localItem(for: activeEpisode)
    }
    private func localItem(for episode: JellyfinItem) -> MediaItem? {
        localEpisodesByID[episode.id]
    }
    private var activeProgressSeconds: Double {
        activeEpisode.map(episodeProgressSeconds) ?? item.resumePosition
    }
    private var activeIsInProgress: Bool {
        if let episode = activeEpisode { return activeProgressSeconds > 0 && !episodeWatched(episode) }
        return item.isInProgress
    }
    private var activeEpisodeLabel: String? {
        guard let episode = activeEpisode, let number = episode.indexNumber else { return nil }
        let episodeSeason = episode.parentIndexNumber ?? season
        if episodeSeason == 0 { return MediaIdentity.specialEpisodeTitle(number) }
        return String(format: "第%lld季·第%lld集".lucentLocalized, episodeSeason, number)
    }
    private func revealActiveEpisode() {
        guard let episode = activeEpisode else { return }
        if let number = episode.parentIndexNumber { season = number }
    }
    private var activeSource: JellyfinItem.MediaSource? { activeEpisode?.mediaSources?.first }
    private var activeStreams: [JellyfinItem.MediaSource.Stream] { activeSource?.mediaStreams ?? [] }
    private var activeVideo: JellyfinItem.MediaSource.Stream? {
        activeStreams.first { $0.type == "Video" }
    }
    private var seriesName: String { page?.series.name ?? item.identity?.seriesName ?? item.title }
    private var isSeriesEntry: Bool {
        if case .episode(_, _, let number, _) = item.identity { return number == 0 }
        return false
    }

    private var isSeriesWatched: Bool {
        !episodes.isEmpty && progress.firstUnwatchedID == nil
    }

    private func toggleSeriesWatched() {
        let watched = !isSeriesWatched
        let entries = episodes.compactMap { episode -> MediaItem? in
            guard episodeWatched(episode) != watched || (!watched && episodeProgressSeconds(episode) > 0) else { return nil }
            if let local = localItem(for: episode) { return local }
            guard let server else { return nil }
            return library.serverEpisodeForWatchedUpdate(episode, sourceID: server.sourceID, emby: server.emby)
        }
        library.setSeriesEpisodesWatched(entries, watched: watched)
    }

    private var seriesFavoriteItem: MediaItem? {
        guard let server, let seriesID = page?.series.id else {
            return remoteID != nil && isSeriesEntry ? item : nil
        }
        return library.items.first { candidate in
            switch candidate.location {
            case .embyItem(let id, let key): return server.emby && id == server.sourceID && key == seriesID
            case .jellyfinItem(let id, let key): return !server.emby && id == server.sourceID && key == seriesID
            default: return false
            }
        }
    }

    private var canFavoriteSeries: Bool {
        if remoteID != nil { return isSeriesEntry || (server != nil && page?.series != nil) }
        return library.localLibraryItems.contains { $0.id == item.id }
    }

    private var isSeriesFavorite: Bool {
        if remoteID != nil { return seriesFavoriteItem?.isFavorite == true }
        return library.localLibraryItems.contains {
            $0.catalogGroupID == item.catalogGroupID && $0.seriesFavorite == true
        }
    }

    private func toggleSeriesFavorite() {
        guard canFavoriteSeries else { return }
        if remoteID == nil {
            library.setLocalSeriesFavorite(groupID: item.catalogGroupID, anchorID: item.id, favorite: !isSeriesFavorite)
        } else if let existing = seriesFavoriteItem {
            library.toggleFavorite(id: existing.id)
        } else if let server, let series = page?.series {
            let entry = server.emby
                ? library.openEmbyItem(sourceID: server.sourceID, remote: series)
                : library.openJellyfinItem(sourceID: server.sourceID, remote: series)
            if !entry.isFavorite { library.toggleFavorite(id: entry.id) }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    StretchyHeroHeader(height: (max(550, geometry.size.height * detailHeroFraction) * posterDisplayScale).rounded(.up) / posterDisplayScale) { height, pull in
                        hero(height: height, width: geometry.size.width, pull: pull)
                    }
                    #if os(tvOS)
                    let sectionSpacing: CGFloat = 60
                    let contentTopInset: CGFloat = 28
                    #elseif os(macOS)
                    let sectionSpacing: CGFloat = 26
                    let contentTopInset: CGFloat = 12
                    #else
                    let sectionSpacing: CGFloat = 24
                    let contentTopInset: CGFloat = 14
                    #endif
                    VStack(alignment: .leading, spacing: sectionSpacing) {
                        #if os(iOS)
                        if let summary = displayOverview ?? (isSeriesEntry ? item.metadata?.summary ?? item.serverSummary : nil),
                           !summary.isEmpty { synopsisPreview(summary, title: "剧集简介", lines: 3) }
                        else if loading {
                            VStack(alignment: .leading, spacing: 8) {
                                DetailSkeletonBlock().frame(height: 14)
                                DetailSkeletonBlock().frame(width: 250, height: 14)
                            }
                        }
                        #endif
                        episodeSection
                        castSection
                        #if os(macOS)
                        if let server, let seriesID = page?.series.id {
                            MacSimilarMediaSection(item: item, itemID: seriesID,
                                                   base: server.base, user: server.user, token: server.token)
                        }
                        #endif
                        if loading { DetailMediaSkeleton() }
                        else { mediaSection }
                    }
                    #if os(tvOS) || os(macOS)
                    .padding(.horizontal, LucentUI.detailPageInset)
                    #else
                    .padding(.horizontal, 22)
                    .frame(maxWidth: LucentUI.detailContentWidth)
                    #endif
                    .padding(.top, contentTopInset).padding(.bottom, 48)
                    .frame(maxWidth: .infinity)
                }
                .frame(width: geometry.size.width, alignment: .leading)
            }
            #if os(tvOS)
            .contentMargins(.horizontal, 0, for: .scrollContent)
            #endif
            #if os(tvOS)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, offset in
                posterPosition.offset = offset
            }
            .background {
                let artworkHeight = max(550, geometry.size.height * detailHeroFraction)
                let seed = featuredArtwork?.backdrop
                let requiredWidth = ArtworkSize.hero(width: geometry.size.width, height: artworkHeight, scale: posterDisplayScale)
                TVPinnedDetailArtwork(image: backgroundArtwork ?? seed,
                                      foregroundFadeHeight: artworkHeight, artworkPosition: posterPosition) {
                    if (seed?.cgImage?.width ?? 0) < requiredWidth {
                        heroArtwork(width: geometry.size.width, height: artworkHeight, pull: 0)
                    }
                }
            }
            #elseif os(macOS)
            .background { MacDetailArtworkBackground(image: backgroundArtwork) }
            #else
            .background(detailBackground)
            #endif
            .detailDiscPageSurface()
            .ignoresSafeArea(edges: .top)
            .lucentHideTopScrollEdge()
            .coordinateSpace(name: "lucentHeroScroll")
        }
        #if os(iOS)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { if !discControlsHidden { navigationActions } } }
        #elseif os(tvOS)
        .ignoresSafeArea()
        .focusScope(detailFocusScope)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.hidden, for: .navigationBar)
        #else
        .accessibilityHidden(showAllEpisodes)
        .allowsHitTesting(!showAllEpisodes)
        .overlay {
            if showAllEpisodes {
                allEpisodesPage(onBack: { showAllEpisodes = false })
            }
        }
        .navigationBarBackButtonHidden(showAllEpisodes)
        .toolbarBackgroundVisibility(showAllEpisodes ? .visible : .hidden, for: .windowToolbar)
        .toolbar {
            if showAllEpisodes {
                ToolbarItem(placement: .navigation) {
                    Button("返回剧集详情", systemImage: "chevron.left") { showAllEpisodes = false }
                        .labelStyle(.iconOnly)
                }
                if #available(macOS 26, *) {
                    ToolbarItem(placement: .navigation) { episodeGridTitle }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .navigation) { episodeGridTitle }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                if showAllEpisodes { episodeGridEditButton }
                else { navigationActions }
            }
        }
        #endif
        .task(id: "\(page?.series.id ?? "")|\(contentLocalizationID)") {
            supplement = nil
            guard remoteID != nil, let remote = page?.series,
                  remote.overview?.isEmpty != false || remote.people?.isEmpty != false,
                  let id = TMDBService.artworkID(remote: remote, metadata: nil) else { return }
            let extra = try? await TMDBService.catalog(id: id, television: true, token: KeychainPasswordStore.metadataToken)
            if !Task.isCancelled { supplement = extra }
        }
        .task(id: item.id) {
            guard loadedDetailItemID != item.id || page == nil else { return }
            selectedEpisodeID = nil
            serverConnection = resolveServer()
            await load()
            guard !Task.isCancelled else { return }
            loadedDetailItemID = item.id
            revealActiveEpisode()
        }
        .onChange(of: activeEpisode?.id) { _, _ in revealActiveEpisode() }
        .onChange(of: minimumResumePercent) { _, _ in refreshEpisodeProgress() }
        .onChange(of: completedPercent) { _, _ in refreshEpisodeProgress() }
        .onReceive(library.$items) { items in
            let sourceID: UUID
            switch item.location {
            case .embyItem(let id, _), .jellyfinItem(let id, _): sourceID = id
            default: updateLocalPage(received: items); return
            }
            var indexed: [String: MediaItem] = [:]
            for local in items {
                switch local.location {
                case .embyItem(let id, let episodeID) where id == sourceID:
                    indexed[episodeID] = local
                case .jellyfinItem(let id, let episodeID) where id == sourceID:
                    indexed[episodeID] = local
                default: break
                }
            }
            localEpisodesByID = indexed
            refreshEpisodeProgress()
        }
        .task(id: "\(item.id)|\(item.metadata?.providerID ?? 0)|\(contentLocalizationID)") {
            #if os(tvOS)
            if let cached = featuredArtwork?.artwork {
                artwork = cached
                artworkResolved = true
                return
            }
            #endif
            artwork = nil
            artworkResolved = false
            artworkRetriedID = nil
            await loadArtwork(remote: page?.series)
            if artwork?.posterURL == nil, let series = page?.series, !Task.isCancelled {
                await loadArtwork(remote: series)
            }
        }
        .onChange(of: page?.series.id) { _, _ in
            #if os(tvOS)
            guard featuredArtwork?.artwork == nil else { return }
            #endif
            guard artwork?.posterURL == nil, let series = page?.series,
                  artworkResolved || needsParentSeriesArtwork else { return }
            Task { await loadArtwork(remote: series) }
        }
        #if !os(macOS)
        .navigationDestination(isPresented: $showAllEpisodes) {
            allEpisodesPage(onBack: { showAllEpisodes = false }).lucentSecondaryPage()
        }
        #endif
        .sheet(item: $synopsisSheet) { synopsis in
            synopsisSheetView(synopsis)
        }
    }

    private var navigationActions: some View {
        Menu {
                        Button(isSeriesWatched ? "标记为未观看" : "标记为已看完",
                               systemImage: isSeriesWatched ? "eye.slash" : "checkmark.circle") { toggleSeriesWatched() }
                            .disabled(episodes.isEmpty || loading)
                        Button(isSeriesFavorite ? "取消收藏" : "收藏", systemImage: isSeriesFavorite ? "heart.slash" : "heart") { toggleSeriesFavorite() }
                            .disabled(!canFavoriteSeries)

        } label: { Image(systemName: "ellipsis") }
        #if os(macOS)
        .menuIndicator(.hidden)
        #endif
        .accessibilityLabel("更多")
    }

    private var topControls: some View {
                HStack {
                    LucentToolbarButton(symbol: "chevron.left", label: "返回", role: colorScheme == .light ? .standard : .videoOverlay) { if let onBack { onBack() } else { dismiss() } }
                    Spacer()
                    navigationActions
                }
        .font(.title3.weight(.semibold))
        .lucentContentButtonStyle()
        .padding(.horizontal, 26)
    }

    private var needsParentSeriesArtwork: Bool { remoteID != nil && !isSeriesEntry }

    private var seriesArtworkID: String? {
        page?.series.id ?? (isSeriesEntry ? remoteID : nil)
    }

    private var titleLogoRequest: URLRequest? {
        guard let server, let id = seriesArtworkID else { return nil }
        return ServerDetailClient.logoRequest(baseAddress: server.base, token: server.token, itemID: id)
    }

    #if os(tvOS)
    private var televisionMetadata: String {
        var values: [String] = []

        if let genres = page?.series.genres, !genres.isEmpty { values.append(genres.prefix(3).joined(separator: "、")) }
        return values.joined(separator: "  ·  ")
    }
    #endif

    private var detailHeroFraction: CGFloat {
        #if os(tvOS)
        0.94
        #elseif os(macOS)
        0.87
        #else
        0.68
        #endif
    }

    private func heroArtwork(width: CGFloat, height: CGFloat, pull: CGFloat) -> some View {
        #if os(tvOS)
        let preferredPoster: URL? = nil
        #elseif os(macOS)
        let preferredPoster: URL? = remoteID == nil && item.metadata?.backdropPath == nil ? artwork?.posterURL : nil
        #else
        let preferredPoster = (remoteID != nil) ? nil : artwork?.posterURL
        #endif
        let catalogBackdrop = needsParentSeriesArtwork ? nil : item.metadata?.backdropPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w1280\($0)") }
        #if os(tvOS)
        let fallbackArtwork = catalogBackdrop ?? artwork?.backdropURL ?? artwork?.posterURL
        let fitPortraitArtwork = true
        #else
        let fallbackArtwork = catalogBackdrop ?? artwork?.backdropURL ?? artwork?.posterURL
        let fitPortraitArtwork = false
        #endif
        return ZStack {
            detailArtworkView(preferredPoster: preferredPoster, fallbackArtwork: fallbackArtwork,
                              width: width, height: height, pull: pull, fitPortraitArtwork: fitPortraitArtwork)
            .frame(width: width, height: height)
            .scaleEffect(1 + min(pull / max(height - pull, 1), 0.4), anchor: .top)
            .clipped()
            #if os(iOS)
            .visualEffect { effect, geometry in
                effect.offset(y: max(0, -geometry.frame(in: .scrollView(axis: .vertical)).minY))
            }
            #endif
            #if !os(tvOS)
            LinearGradient(colors: [.black.opacity(0.25), .clear],
                           startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.30))
            #endif
        }
        .frame(width: width, height: height)
        #if os(tvOS)
        .mask { TVDetailArtworkFade(artworkHeight: height, artworkPosition: posterPosition) }
        #elseif os(macOS)
        .pinnedHeroArtworkWithShortFade(fadeFraction: 0.30)
        #else
        .mask { HeroArtworkFade() }
        #endif
    }

    @ViewBuilder private func detailArtworkView(preferredPoster: URL?, fallbackArtwork: URL?,
                                                width: CGFloat, height: CGFloat, pull: CGFloat,
                                                fitPortraitArtwork: Bool) -> some View {
        if artworkResolved || seriesArtworkID != nil {
            SeriesArtwork(baseAddress: server?.base, sourceID: server?.sourceID, token: server?.token,
                          itemID: seriesArtworkID, backdrop: preferredPoster == nil,
                          fallback: fallbackArtwork,
                          preferredURL: preferredPoster,
                          maximumWidth: ArtworkSize.hero(width: width, height: height - pull, scale: posterDisplayScale), fallbackToBackdrop: true,
                          targetPixelSize: ArtworkSize.backdropTarget(width: width, height: height - pull, scale: posterDisplayScale),
                          fitPortraitArtwork: fitPortraitArtwork, onImage: updatePosterColors)
        } else { DetailSkeletonBlock(cornerRadius: 0) }
    }

    private func hero(height: CGFloat, width: CGFloat, pull: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            #if !os(tvOS)
            heroArtwork(width: width, height: height, pull: pull)
            #endif
            #if os(tvOS)
            let summary = displayOverview ?? item.metadata?.summary ?? item.serverSummary ?? ""
            let heroLoading = loading
            let titleArtwork = artwork ?? featuredArtwork?.artwork
            TVDetailHero(summary: summary, information: details, metadata: televisionMetadata, rating: page?.series.communityRating ?? item.metadata?.rating,
                         isLoading: heroLoading, isTitleLoading: !artworkResolved && featuredArtwork?.artwork == nil) {
                DetailTitleArtwork(url: titleArtwork?.logoURL, title: titleArtwork?.localizedTitle ?? seriesName,
                                   maximumWidth: 480, maximumHeight: 160, foreground: .white)
            } actions: {
                VStack(alignment: .leading, spacing: 20) {
                    LucentPlayButton(resumeTime: activeIsInProgress ? clock(activeProgressSeconds) : nil, episodeLabel: activeEpisodeLabel, startingTitle: seriesName, enabled: !isSeriesEntry || activeEpisode != nil, isLoading: heroLoading) { play(activeEpisode) }
                        .focused($detailPlayFocused)
                        .prefersDefaultFocus(true, in: detailFocusScope)
                        .task(id: !heroLoading && (!isSeriesEntry || activeEpisode != nil)) {
                            guard !heroLoading && (!isSeriesEntry || activeEpisode != nil) else { return }
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            detailPlayFocused = true
                        }
                        .frame(width: 480)
                        .lucentDetailFocusRow()
                    if heroLoading {
                        TVDetailActionSkeleton()
                    } else {
                        HStack(spacing: 28) {
                            Button { toggleSeriesFavorite() } label: { TVDetailActionIcon(symbol: isSeriesFavorite ? "heart.fill" : "heart") }.disabled(!canFavoriteSeries)
                            Button { toggleSeriesWatched() } label: { TVDetailActionIcon(symbol: isSeriesWatched ? "flag.fill" : "flag") }.disabled(episodes.isEmpty || loading)
                        }
                        .lucentNativeGlassButton(expands: true)
                        .frame(width: 480)
                        .lucentDetailFocusRow()
                    }
                }
            }
            #elseif os(macOS)
            MacMediaDetailHero(summary: displayOverview ?? item.metadata?.summary ?? item.serverSummary ?? "",
                               information: details, genres: page?.series.genres ?? item.metadata?.genres ?? [],
                               rating: page?.series.communityRating ?? item.metadata?.rating, ink: detailInk,
                               showSynopsis: { synopsisSheet = .init(title: "剧集简介", text: displayOverview ?? item.metadata?.summary ?? item.serverSummary ?? "") }) {
                DetailTitleArtwork(url: artwork?.logoURL, title: artwork?.localizedTitle ?? seriesName,
                                   fallbackRequest: titleLogoRequest, sourceID: server?.sourceID, maximumWidth: LucentUI.detailTitleWidth,
                                   maximumHeight: LucentUI.detailTitleHeight, foreground: detailInk)
            } actions: {
                VStack(spacing: 8) {
                    LucentPlayButton(resumeTime: activeIsInProgress ? clock(activeProgressSeconds) : nil,
                                     episodeLabel: activeEpisodeLabel, enabled: !isSeriesEntry || activeEpisode != nil,
                                     isLoading: loading) { play(activeEpisode) }
                    HStack(spacing: 42) {
                        Button { toggleSeriesWatched() } label: {
                            Label(isSeriesWatched ? "标记为未观看" : "标记为已看完", systemImage: isSeriesWatched ? "flag.fill" : "flag")
                                .frame(width: 54, height: 34)
                                .macDetailGlassCapsule()
                        }
                        .disabled(episodes.isEmpty || loading)
                        Button { toggleSeriesFavorite() } label: {
                            Label(isSeriesFavorite ? "取消收藏" : "收藏", systemImage: isSeriesFavorite ? "heart.fill" : "heart")
                                .frame(width: 54, height: 34)
                                .macDetailGlassCapsule()
                        }
                        .disabled(!canFavoriteSeries)
                    }
                    .labelStyle(.iconOnly)
                    .font(.system(size: 17, weight: .medium))
                    .buttonStyle(.plain)
                }
            }
            #else
            VStack(spacing: 13) {
                Group {
                if artworkResolved {
                    DetailTitleArtwork(url: artwork?.logoURL,
                                       title: artwork?.localizedTitle ?? seriesName,
                                       fallbackRequest: titleLogoRequest, sourceID: server?.sourceID, maximumWidth: LucentUI.detailTitleWidth, maximumHeight: LucentUI.detailTitleHeight, foreground: detailInk)
                } else {
                    Color.clear.frame(height: 100)
                }
                }
                if page == nil && loadError == nil {
                    DetailSkeletonBlock().frame(width: 150, height: 14).accessibilityHidden(true)
                    DetailSkeletonBlock().frame(width: 112, height: 14).accessibilityHidden(true)
                } else {
                    let rating = page?.series.communityRating ?? item.metadata?.rating
                    HStack(spacing: 7) {
                        if let rating, rating > 0 {
                            Image(systemName: "star.fill").foregroundStyle(.orange)
                            Text(rating.formatted(.number.precision(.fractionLength(1))))
                        }
                        if let genres = page?.series.genres, !genres.isEmpty {
                            Text((rating.map { $0 > 0 } == true ? "·  " : "") + genres.prefix(3).joined(separator: "、")).lineLimit(1)
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(detailInk)
                    if !details.isEmpty {
                        Text(details)
                            .font(.caption).foregroundStyle(detailInk.lucentDetailSecondary(0.82))
                    }
                }
                LucentPlayButton(resumeTime: activeIsInProgress ? clock(activeProgressSeconds) : nil,
                    episodeLabel: activeEpisodeLabel, enabled: !isSeriesEntry || activeEpisode != nil,
                    isLoading: loading) { play(activeEpisode) }
                #if os(tvOS)
                .prefersDefaultFocus(true, in: detailFocusScope)
                #endif
                if loading {
                    DetailActionSkeleton()
                } else {
                    HStack(spacing: 42) {
                        Button { toggleSeriesFavorite() } label: {
                            Image(systemName: isSeriesFavorite ? "heart.fill" : "heart")
                        }
                        .disabled(!canFavoriteSeries)
                        Button { toggleSeriesWatched() } label: {
                            Image(systemName: isSeriesWatched ? "flag.fill" : "flag")
                        }
                        .accessibilityLabel(isSeriesWatched ? "标记为未观看" : "标记为已看完")
                        .disabled(episodes.isEmpty || loading)
                    }
                    .font(.title3).lucentContentButtonStyle().padding(.top, 8)
                }
            }
            .padding(.horizontal, 28).padding(.bottom, 0).frame(maxWidth: LucentUI.detailHeroContentWidth)
            #endif
        }
        .frame(width: width, height: height, alignment: .bottom)
        .clipped()
    }

    private var details: String {
        let minutes = activeEpisode?.runTimeTicks.map { Int(Double($0) / 600_000_000) }
        let size = activeSource?.size.flatMap { $0 > 0 ? String(format: "%.2f GB", Double($0) / 1_000_000_000) : nil }
        let resolution: String? = {
            guard let width = activeVideo?.width else { return nil }
            if width >= 3840 { return "4K" }
            if width >= 1920 { return "1080p" }
            if width >= 1280 { return "720p" }
            return nil
        }()
        return [activeDisplayDate, minutes.flatMap { $0 > 0 ? "\($0) 分钟" : nil },
                size, resolution, activeVideo?.codec?.uppercased()]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var activeDisplayDate: String? {
        if let raw = activeEpisode?.premiereDate, raw.count >= 10 {
            return LocalizationPreferences.current.releaseDate(raw) ?? String(raw.prefix(10))
        }
        return nil
    }

    private func synopsisPreview(_ text: String, title: String, lines: Int,
                                 font: Font = .footnote, opacity: Double = 0.84) -> some View {
        Button {
            synopsisSheet = .init(title: title, text: text)
        } label: {
            Text(text)
                .font(font)
                .foregroundStyle(detailInk.lucentDetailSecondary(opacity))
                .lineSpacing(4)
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .lucentContentButtonStyle()
        .accessibilityHint("点按查看完整简介")
    }

    private func synopsisSheetView(_ synopsis: SynopsisSheet) -> some View {
        LucentSynopsisSheet(title: synopsis.title, text: synopsis.text) { synopsisSheet = nil }
    }

    private var episodeSection: some View {
        VStack(alignment: .leading, spacing: LucentUI.detailTitleSpacing(15)) {
            if loading {
                HStack {
                    DetailSkeletonBlock().frame(width: 78, height: 22)
                    Spacer()
                    DetailSkeletonBlock().frame(width: 80, height: 17)
                }
                .accessibilityHidden(true)
            } else {
                HStack {
                    Menu {
                        Picker("季", selection: Binding(
                            get: { season },
                            set: { season = $0 }
                        )) {
                            ForEach(seasons, id: \.self) { number in
                                Text(MediaIdentity.seasonTitle(number)).tag(number)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        HStack(spacing: 5) { Text(MediaIdentity.seasonTitle(season)); Image(systemName: "chevron.down").font(.caption) }
                    }
                    .disabled(seasons.isEmpty)
                    #if os(macOS)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    #endif
                    #if os(tvOS)
                    .lucentNativeGlassButton()
                    #endif
                    Spacer()
                    #if os(tvOS)
                    HStack(spacing: 6) {
                        Button("跳至第一集", systemImage: "backward.end") { jumpToSeasonEdge(last: false) }
                            .labelStyle(.iconOnly)
                            .disabled(seasonEpisodes.isEmpty)
                        Button("跳至最后一集", systemImage: "forward.end") { jumpToSeasonEdge(last: true) }
                            .labelStyle(.iconOnly)
                            .disabled(seasonEpisodes.isEmpty)
                        Button("查看全部") { showAllEpisodes = true }
                            .disabled(seasonEpisodes.isEmpty)
                    }
                    .lucentNativeGlassButton()
                    #elseif os(macOS)
                    HStack(spacing: 16) {
                        Button("跳至第一集", systemImage: "arrow.left.to.line") { scrollToEpisode(at: 0) }
                            .labelStyle(.iconOnly)
                        Button("跳至最后一集", systemImage: "arrow.right.to.line") {
                            scrollToEpisode(at: seasonEpisodes.count - 1)
                        }
                        .labelStyle(.iconOnly)
                        Button {
                            showAllEpisodes = true
                        } label: {
                            Text("更多")
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .disabled(seasonEpisodes.isEmpty)
                    #else
                    Button { showAllEpisodes = true } label: {
                        HStack(spacing: 3) { Text("查看全部"); Image(systemName: "chevron.right") }
                    }
                        .font(.subheadline.weight(.semibold))
                        .disabled(episodes.isEmpty)
                    #endif
                }
                .font(LucentUI.detailSectionTitleFont)
                #if os(macOS)
                .foregroundStyle(.primary)
                #elseif os(iOS)
                .foregroundStyle(detailInk)
                #endif
                .lucentDetailFocusRow()
            }
            if loading {
                HStack(spacing: LucentUI.episodeCardSpacing) {
                    ForEach(0..<2, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            DetailSkeletonBlock().frame(width: LucentUI.detailEpisodeImageWidth, height: LucentUI.detailEpisodeImageHeight)
                            DetailSkeletonBlock().frame(width: 160, height: 14)
                            DetailSkeletonBlock().frame(width: 190, height: 12)
                        }
                    }
                }
                .accessibilityLabel("正在加载剧集")
            }
            else if let loadError { Text(loadError).font(.footnote).foregroundStyle(detailInk.lucentDetailSecondary(0.72)) }
            else if episodes.isEmpty { Text("暂无剧集信息").foregroundStyle(detailInk.lucentDetailSecondary(0.7)) }
            else {
                #if os(tvOS)
                ScrollViewReader { proxy in
                    episodeShelf
                        .task(id: episodeJump) {
                            guard let jump = episodeJump else { return }
                            defer { episodeJump = nil }
                            guard seasonEpisodes.contains(where: { $0.id == jump.id }) else { return }
                            proxy.scrollTo(jump.id, anchor: jump.movesFocus ? .center : .leading)
                            if jump.movesFocus { focusedEpisodeID = jump.id }
                        }
                        .onChange(of: season) { _, _ in
                            if episodeJump == nil, let firstID = seasonEpisodes.first?.id {
                                proxy.scrollTo(firstID, anchor: .leading)
                            }
                        }

                }
                #elseif os(macOS)
                if seasonEpisodes.count > episodeRangeSize {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(0..<((seasonEpisodes.count + episodeRangeSize - 1) / episodeRangeSize), id: \.self) { section in
                                let start = section * episodeRangeSize
                                Button {
                                    scrollToEpisode(at: start)
                                } label: {
                                    Text("\(start + 1)–\(min(start + episodeRangeSize, seasonEpisodes.count))")
                                        .font(.caption.weight(episodePage == section ? .semibold : .regular))
                                        .macDetailMaterialCapsule()
                                        .background(episodePage == section ? Color.gray.opacity(0.35) : .clear, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(episodePage == section ? .isSelected : [])
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollContentBackground(.hidden)
                }
                episodeShelf
                #else
                episodeShelf
                #endif
                #if !os(macOS)
                if seasonEpisodes.count > 10 {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(0..<Int(ceil(Double(seasonEpisodes.count) / 10)), id: \.self) { index in
                                    Button {
                                        #if os(tvOS)
                                        jumpToEpisodePage(index)
                                        #elseif os(iOS)
                                        let target = seasonEpisodes[index * 10].id
                                        selectedEpisodeID = target
                                        withAnimation { visibleEpisodeID = target }
                                        #endif
                                    } label: {
                                        let title = "\(index * 10 + 1)–\(min((index + 1) * 10, seasonEpisodes.count))"
                                        #if os(tvOS)
                                        TelevisionEpisodeRangeTitle(title: title, selected: episodePage == index)
                                        #else
                                        Text(title)
                                            .font(.caption.weight(episodePage == index ? .semibold : .regular))
                                        #endif
                                    }
                                    .lucentNativeGlassButton()
                                    .tint(episodePage == index ? .gray : nil)
                                    .id(index)
                                    .accessibilityAddTraits(episodePage == index ? .isSelected : [])
                                }
                            }
                        }
                        .lucentGlassScrollSurface()
                        .font(.caption)
                        .lucentDetailFocusRow()
                        #if os(iOS) || os(tvOS)
                        .onChange(of: episodePage) { _, page in
                            if let page { proxy.scrollTo(page, anchor: .center) }
                        }
                        #endif
                    }
                }
                #endif
            }
        }
    }

    private var episodeShelf: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: LucentUI.episodeCardSpacing) {
                ForEach(seasonEpisodes, id: \.id) { episode in
                    episodeCard(episode).id(episode.id)
                }
            }
            #if os(iOS) || os(macOS)
            .scrollTargetLayout()
            #endif
        }
        #if os(iOS) || os(macOS)
        .scrollPosition(id: $visibleEpisodeID, anchor: .leading)
        .onChange(of: season) { _, _ in
            if !seasonEpisodes.contains(where: { $0.id == visibleEpisodeID }) {
                visibleEpisodeID = seasonEpisodes.first?.id
            }
        }
        #elseif os(tvOS)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .scrollClipDisabled()
        .lucentDetailFocusRow()
        #endif
    }

    #if os(macOS)
    private func scrollToEpisode(at index: Int) {
        guard seasonEpisodes.indices.contains(index) else { return }
        selectedEpisodeID = seasonEpisodes[index].id
        withAnimation(.easeInOut(duration: 0.25)) {
            visibleEpisodeID = seasonEpisodes[index].id
        }
    }
    #endif

    #if os(tvOS)
    private func jumpToSeasonEdge(last: Bool) {
        let episodes = seasonEpisodes
        guard let episode = last ? episodes.last : episodes.first else { return }
        selectedEpisodeID = episode.id
        episodeJump = EpisodeJump(id: episode.id, movesFocus: true)
    }

    private func jumpToEpisodePage(_ page: Int) {
        let episodes = seasonEpisodes
        let index = page * 10
        guard episodes.indices.contains(index) else { return }
        selectedEpisodeID = episodes[index].id
        episodeJump = EpisodeJump(id: episodes[index].id, movesFocus: true)
    }
    #endif

    private func episodeCard(_ episode: JellyfinItem) -> some View {
        #if os(tvOS)
        let titleSpacing: CGFloat = 20
        #else
        let titleSpacing: CGFloat = 7
        #endif
        return VStack(alignment: .leading, spacing: titleSpacing) {
            Button { selectOrPlay(episode) } label: {
                VStack(alignment: .leading, spacing: 7) {
                    SeriesArtwork(baseAddress: server?.base, sourceID: server?.sourceID, token: server?.token,
                                  itemID: episode.id, backdrop: false, fallback: nil, preferredURL: episodeArtworkURL(episode),
                                  maximumWidth: episodeImageWidth)
                        .frame(width: LucentUI.detailEpisodeImageWidth, height: LucentUI.detailEpisodeImageHeight).clipShape(RoundedRectangle(cornerRadius: 14))
                        .overlay {
                            if episode.id == activeEpisode?.id {
                                Image(systemName: "play.fill")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: LucentUI.detailSize(44), height: LucentUI.detailSize(44))
                                    #if os(tvOS)
                                    .shadow(color: .black.opacity(0.65), radius: 3, y: 2)
                                    #else
                                    .background(.black.opacity(0.55), in: Circle())
                                    #endif
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if episodeWatched(episode) {
                                Image(systemName: "checkmark").font(.caption.bold())
                                    .foregroundStyle(.black).padding(6).background(.white, in: Circle())
                                    .padding(8)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if let duration = episode.runTimeTicks, duration > 0,
                               episodeProgressSeconds(episode) > 0 {
                                GeometryReader { proxy in
                                    Capsule().fill(.white.opacity(0.6))
                                        .overlay(alignment: .leading) {
                                            Capsule().fill(.white)
                                                .frame(width: proxy.size.width * min(1,
                                                    episodeProgressSeconds(episode) * 10_000_000 / Double(duration)))
                                        }
                                }
                                .frame(height: 3).padding(.horizontal, 10).padding(.bottom, 8)
                            }
                        }
                        .overlay {
                            if episode.id == activeEpisode?.id {
                                let outline = RoundedRectangle(cornerRadius: 14)
                                #if os(tvOS)
                                outline.strokeBorder(.white, lineWidth: 4)
                                    .allowsHitTesting(false)
                                #else
                                outline.stroke(.white, lineWidth: 2)
                                #endif
                            }
                        }
                    #if !os(tvOS)
                    Text("E\(String(format: "%02d", episode.indexNumber ?? 0)) · \(episode.name)")
                        .font(LucentUI.posterCaptionTitleFont.weight(.semibold)).lineLimit(2)
                    #endif
                }
            }
            .lucentContentButtonStyle()
            .accessibilityAddTraits(episode.id == activeEpisode?.id ? .isSelected : [])
            #if os(tvOS)
            .focused($focusedEpisodeID, equals: episode.id)
            .accessibilityLabel(Text(episode.name))
            #endif
            #if os(tvOS)
            Text(episode.indexNumber.map { "\($0). \(episode.name)" } ?? episode.name)
                .font(.system(size: 26, weight: .semibold))
                .lineLimit(1)
                .accessibilityHidden(true)
            #else
            if let summary = episode.overview, !summary.isEmpty {
                synopsisPreview(summary, title: "第 \(episode.indexNumber ?? 0) 集简介", lines: 3,
                                font: LucentUI.detailMetadataFont, opacity: 0.78)
            }
            #endif
        }
        .frame(width: LucentUI.detailEpisodeImageWidth, alignment: .leading)
    }

    @ViewBuilder private var castSection: some View {
        if let people = displayPeople?.filter({ $0.role != nil || !$0.name.isEmpty }), !people.isEmpty {
            VStack(alignment: .leading, spacing: LucentUI.detailTitleSpacing(14)) {
                Text("演职人员").lucentDetailSectionHeading(detailInk)
                LucentDetailCastLayout {
                    ForEach(Array(people.prefix(16)), id: \.stableID) { person in
                        VStack(alignment: .leading, spacing: 5) {
                            Group {
                                if person.primaryImageTag != nil {
                                    SeriesArtwork(baseAddress: server?.base, sourceID: server?.sourceID, token: server?.token,
                                                  itemID: person.id, backdrop: false, fallback: nil,
                                                  preferredURL: (server == nil || person.id?.hasPrefix("tmdb-") == true) ? person.primaryImageTag.flatMap { URL(string: "https://image.tmdb.org/t/p/w185\($0)") } : nil)
                                } else {
                                    RoundedRectangle(cornerRadius: 13)
                                        .fill(.white.opacity(0.12))
                                        .overlay(Text(String(person.name.prefix(1)))
                                            .font(.title2.weight(.medium))
                                            .foregroundStyle(detailInk.lucentDetailSecondary(0.8)))
                                }
                            }
                            .frame(width: LucentUI.detailCastImageWidth, height: LucentUI.detailCastImageHeight)
                            .clipShape(RoundedRectangle(cornerRadius: 13))
                            Text(person.name).font(LucentUI.detailCastNameFont).foregroundStyle(detailInk).lineLimit(1)
                            if let role = person.role {
                                Text(role).font(LucentUI.detailCastRoleFont).foregroundStyle(detailInk.lucentDetailSecondary(0.6)).lineLimit(1)
                            }
                        }
                        .frame(width: LucentUI.detailCastImageWidth, alignment: .leading)
                        .modifier(LucentDetailCardFocus())
                    }
                }
            }
        }
    }

    private var mediaSection: some View {
        DetailMediaMetadataPanel(streams: activeStreams, source: activeSource,
                                 path: activeSource?.path.flatMap { $0.isEmpty ? nil : $0 } ?? activeEpisode?.path,
                                 providerIDs: page?.series.providerIds,
                                 tmdbID: item.metadata?.providerID, isSeries: true, foreground: detailInk)
    }

    #if os(macOS)
    private var episodeGridTitle: some View {
        Text(MediaIdentity.seasonTitle(season))
            .font(.headline)
            .foregroundStyle(.primary)
            .padding(.leading, 8)
            .accessibilityAddTraits(.isHeader)
    }
    #endif

    private var allEpisodesColumns: [GridItem] {
        #if os(tvOS)
        Array(repeating: GridItem(.flexible(), spacing: 42), count: 4)
        #elseif os(macOS)
        [GridItem(.adaptive(minimum: 200), spacing: 20)]
        #else
        Array(repeating: GridItem(.flexible(), spacing: 20), count: LucentUI.libraryColumnCount == 6 ? 4 : 2)
        #endif
    }

    #if os(tvOS)
    private var televisionEpisodeHeader: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(seriesName).font(.title2.bold()).lineLimit(1)
            HStack(spacing: 24) {
                Menu {
                    Picker("季", selection: Binding(get: { season }, set: {
                        season = $0
                        selectedEpisodeIDs.removeAll()
                    })) {
                        ForEach(seasons, id: \.self) { number in
                            Text(MediaIdentity.seasonTitle(number)).tag(number)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Label(MediaIdentity.seasonTitle(season), systemImage: "rectangle.stack")
                }
                Text("\(seasonEpisodes.count) 集").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if editingEpisodes {
                    Text("已选择 \(selectedEpisodeIDs.count) 项").font(.callout).monospacedDigit()
                    Button(selectedEpisodeIDs.count == seasonEpisodes.count ? "取消全选" : "全选") {
                        if selectedEpisodeIDs.count == seasonEpisodes.count { selectedEpisodeIDs.removeAll() }
                        else { selectedEpisodeIDs = Set(seasonEpisodes.map(\.id)) }
                    }
                    Menu {
                        episodeBatchActions
                    } label: {
                        Label("操作", systemImage: "ellipsis.circle")
                    }
                    .disabled(selectedEpisodeIDs.isEmpty)
                    Button("完成") { editingEpisodes = false; selectedEpisodeIDs.removeAll() }
                } else {
                    Button("多选", systemImage: "checkmark.circle") { editingEpisodes = true }
                        .disabled(seasonEpisodes.isEmpty)
                }
            }
            .labelStyle(.titleAndIcon)
            .lucentNativeGlassButton()
            .focusSection()
        }
        .padding(.top, 24)
        .padding(.bottom, 42)
    }
    #endif

    private var episodeGridSpacing: CGFloat {
        #if os(tvOS)
        48
        #else
        26
        #endif
    }

    private func allEpisodesPage(onBack: @escaping () -> Void) -> some View {
        ScrollView {
            #if os(tvOS)
            televisionEpisodeHeader
            #elseif !os(macOS)
            HStack {
                Menu {
                    Picker("季", selection: Binding(
                        get: { season },
                        set: {
                            season = $0
                            selectedEpisodeIDs.removeAll()
                        }
                    )) {
                        ForEach(seasons, id: \.self) { number in
                            Text(MediaIdentity.seasonTitle(number)).tag(number)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 9) {
                        Text(MediaIdentity.seasonTitle(season)).font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16).frame(height: 42)
                }
                .lucentContentButtonStyle()
                .modifier(LucentGlass(shape: Capsule()))
                Spacer()
                Text("\(seasonEpisodes.count) 集")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.top, 16)
            #endif
            LazyVGrid(columns: allEpisodesColumns,
                      alignment: .center, spacing: episodeGridSpacing) {
                ForEach(seasonEpisodes, id: \.id) { episode in
                    Button {
                        if editingEpisodes {
                            if selectedEpisodeIDs.contains(episode.id) { selectedEpisodeIDs.remove(episode.id) }
                            else { selectedEpisodeIDs.insert(episode.id) }
                        } else {
                            selectOrPlay(episode)
                            onBack()
                        }
                    } label: {
                        fullEpisodeCard(episode)
                    }
                    .lucentContentButtonStyle()
                    .id(episode.id)
                }
            }
            #if os(tvOS)
            .padding(.bottom, 56)
            #else
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, editingEpisodes ? 100 : 26)
            #endif
        }
        #if os(tvOS)
        .tvPageMargins()
        .background { TVAmbientBackground() }
        .toolbar(.hidden, for: .navigationBar)
        #else
        .background(LucentUI.page.ignoresSafeArea())
        #if !os(macOS)
        .navigationTitle("\(seriesName) \(MediaIdentity.seasonTitle(season))")
        .lucentNavigationTitleStyle()
        #if os(iOS)
        .navigationBarBackButtonHidden(false)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) { episodeGridEditButton }
        }
        #endif
        .overlay(alignment: .bottom) {
            if editingEpisodes { episodeBatchBar }
        }
        #endif
        .onDisappear { editingEpisodes = false; selectedEpisodeIDs.removeAll() }
    }

    @ViewBuilder private var episodeGridEditButton: some View {
        if editingEpisodes {
            Button("完成") { editingEpisodes = false; selectedEpisodeIDs.removeAll() }
        } else {
            #if os(macOS)
            Button("编辑剧集", systemImage: "checkmark.circle") { editingEpisodes = true }
                .labelStyle(.iconOnly)
            #else
            Button("编辑剧集", systemImage: "ellipsis") { editingEpisodes = true }
            #endif
        }
    }

    @ViewBuilder private var episodeBatchActions: some View {
        Button("添加到收藏夹", systemImage: "star.fill") { batchEpisodes(.favorite) }
        Button("从收藏夹中移除", systemImage: "star") { batchEpisodes(.unfavorite) }
        Button("标记为已观看", systemImage: "flag.fill") { batchEpisodes(.watched) }
        Button("标记为未观看", systemImage: "flag") { batchEpisodes(.unwatched) }
    }

    private var episodeBatchBar: some View {
        HStack(spacing: 10) {
            Button(selectedEpisodeIDs.count == seasonEpisodes.count ? "取消全选" : "全选") {
                if selectedEpisodeIDs.count == seasonEpisodes.count { selectedEpisodeIDs.removeAll() }
                else { selectedEpisodeIDs = Set(seasonEpisodes.map(\.id)) }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 18).frame(height: 48)
            .modifier(LucentGlass(shape: Capsule()))
            Spacer(minLength: 0)
            Text("已选择 \(selectedEpisodeIDs.count) 项")
                .font(.subheadline)
                .monospacedDigit()
                .padding(.horizontal, 16).frame(height: 48)
                .modifier(LucentGlass(shape: Capsule()))
            Spacer(minLength: 0)
            Menu {
                episodeBatchActions
                #if !os(tvOS)
                Button("下载", systemImage: "arrow.down") { batchEpisodes(.download) }
                #endif
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .frame(width: 48, height: 48)
                    .modifier(LucentGlass(shape: Circle()))
            }
            #if os(macOS)
            .menuIndicator(.hidden)
            #endif
            .disabled(selectedEpisodeIDs.isEmpty)
        }
        .foregroundStyle(.primary)
        .lucentContentButtonStyle()
        .padding(.horizontal, 26)
        .padding(.bottom, 12)
    }

    private func fullEpisodeCard(_ episode: JellyfinItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SeriesArtwork(baseAddress: server?.base, sourceID: server?.sourceID, token: server?.token,
                          itemID: episode.id, backdrop: false, fallback: nil, preferredURL: episodeArtworkURL(episode),
                                  maximumWidth: episodeImageWidth)
                .frame(maxWidth: .infinity)
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 13))
                .overlay(alignment: .topLeading) {
                    if editingEpisodes {
                        #if os(tvOS)
                        Image(systemName: selectedEpisodeIDs.contains(episode.id) ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 32, weight: .semibold))
                            .padding(6).background(.regularMaterial, in: Circle()).padding(12)
                        #else
                        Image(systemName: selectedEpisodeIDs.contains(episode.id) ? "checkmark.square.fill" : "square")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(selectedEpisodeIDs.contains(episode.id) ? LucentUI.selectionTint : .white)
                            .padding(10)
                        #endif
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if episodeWatched(episode) {
                        #if os(tvOS)
                        Image(systemName: "checkmark").font(.caption.bold())
                            .padding(8).background(.regularMaterial, in: Circle()).padding(12)
                        #else
                        Image(systemName: "checkmark").font(.caption.bold())
                            .foregroundStyle(.black).padding(5).background(.white.opacity(0.85), in: Circle())
                            .padding(8)
                        #endif
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    #if os(macOS) || os(tvOS)
                    let position = episodeProgressSeconds(episode)
                    let duration = localItem(for: episode)?.duration ?? episode.runTimeTicks.map { Double($0) / 10_000_000 }
                    if position > 0 && !episodeWatched(episode) {
                        LucentPlaybackProgressOverlay(position: position, duration: duration, compact: true)
                    } else if let rating = episode.communityRating {
                        LucentRatingBadge(rating: rating).padding(3)
                    }
                    #else
                    if let rating = episode.communityRating {
                        LucentRatingBadge(rating: rating).padding(3)
                    }
                    #endif
                }
                .overlay(RoundedRectangle(cornerRadius: 13)
                    .strokeBorder(selectedEpisodeIDs.contains(episode.id) ? LucentUI.selectionTint :
                                  episode.id == activeEpisode?.id ? Color.primary : Color.primary.opacity(0.12),
                                  lineWidth: selectedEpisodeIDs.contains(episode.id) ||
                                  episode.id == activeEpisode?.id ? 2 : 0.5))
            #if os(tvOS)
            Text("E\(String(format: "%02d", episode.indexNumber ?? 0)) · \(episode.name)")
                .font(.system(size: 27, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.bottom, 8)
            #elseif os(macOS)
            Text("E\(String(format: "%02d", episode.indexNumber ?? 0)) · \(episode.name)")
                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .foregroundStyle(.primary)
            #else
            Text("\(episode.indexNumber ?? 0). \(episode.name)")
                .font(.footnote.weight(.semibold)).lineLimit(2)
                .foregroundStyle(.primary)
            #endif
        }
    }

    private func refreshEpisodeProgress() {
        let policy = PlaybackProgressPolicy(minimumPercent: minimumResumePercent, completedPercent: completedPercent)
        var result = EpisodeProgress()
        var latestPlay: Date?
        var longestPosition: Double = 0
        for episode in episodes {
            let local = localItem(for: episode)
            let position: Double
            let duration: Double?
            let played: Bool
            if let local, (local.stateUpdatedAt ?? .distantPast) >= (episodeIndex.remoteDates[episode.id] ?? .distantPast) {
                position = local.position
                duration = local.duration
                played = local.watched
            } else {
                position = Double(episode.userData?.playbackPositionTicks ?? 0) / 10_000_000
                duration = episode.runTimeTicks.map { Double($0) / 10_000_000 }
                played = episode.userData?.played == true
            }
            if played || policy.isCompleted(position: position, duration: duration) {
                result.watched.insert(episode.id)
                continue
            }
            if result.firstUnwatchedID == nil { result.firstUnwatchedID = episode.id }
            let resume = policy.resumePosition(position: position, duration: duration, watched: false)
            guard resume > 0 else { continue }
            result.positions[episode.id] = resume
            // Prefer the most recently played local entry, then the furthest remote progress.
            if let date = local?.lastPlayedAt, date > (latestPlay ?? .distantPast) {
                latestPlay = date
                result.resumeID = episode.id
            } else if latestPlay == nil && resume > longestPosition {
                longestPosition = resume
                result.resumeID = episode.id
            }
        }
        progress = result
    }

    private func episodeWatched(_ episode: JellyfinItem) -> Bool {
        progress.watched.contains(episode.id)
    }

    private func episodeProgressSeconds(_ episode: JellyfinItem) -> Double {
        progress.positions[episode.id] ?? 0
    }

    private enum EpisodeBatchAction { case favorite, unfavorite, watched, unwatched, download }

    private func batchEpisodes(_ action: EpisodeBatchAction) {
        let selected = seasonEpisodes.filter { selectedEpisodeIDs.contains($0.id) }
        let items = selected.compactMap { mediaItem(for: $0) }
        for entry in items {
            switch action {
            case .favorite:
                if !entry.isFavorite { library.toggleFavorite(id: entry.id) }
            case .unfavorite:
                if entry.isFavorite { library.toggleFavorite(id: entry.id) }
            case .watched: library.markWatched(id: entry.id)
            case .unwatched: library.markUnwatched(id: entry.id)
            case .download: break
            }
        }
        if action == .download {
            Task {
                for entry in items where library.downloadedURL(for: entry) == nil {
                    await library.download(id: entry.id)
                }
            }
        }
        selectedEpisodeIDs.removeAll()
        editingEpisodes = false
    }

    private func play(_ episode: JellyfinItem?) {
        guard let episode else {
            if !isSeriesEntry { onPlay(item) }
            return
        }
        if let selected = mediaItem(for: episode) { onPlay(selected) }
    }

    private func selectOrPlay(_ episode: JellyfinItem) {
        if activeEpisode?.id == episode.id {
            play(episode)
        } else {
            selectedEpisodeID = episode.id
        }
    }

    private func mediaItem(for episode: JellyfinItem) -> MediaItem? {
        if server == nil { return localItem(for: episode) }
        guard let server else { return nil }
        var selected = server.emby
            ? library.openEmbyItem(sourceID: server.sourceID, remote: episode)
            : library.openJellyfinItem(sourceID: server.sourceID, remote: episode)
        if let ticks = episode.userData?.playbackPositionTicks {
            selected.position = max(selected.position, Double(ticks) / 10_000_000)
        }
        if let duration = episode.runTimeTicks {
            selected.duration = Double(duration) / 10_000_000
        }
        return selected
    }

    private func clock(_ seconds: Double) -> String {
        let time = Int(max(0, seconds))
        if time >= 3600 { return String(format: "%d:%02d:%02d", time / 3600, time / 60 % 60, time % 60) }
        return String(format: "%02d:%02d", time / 60, time % 60)
    }

    private func updateLocalPage(received: [MediaItem]? = nil) {
        // @Published emits before the stored array is replaced. Use the received
        // values to avoid showing the previous probe result or playback position.
        let allowed = Set(library.localLibraryItems.map(\.id))
        let values = received ?? library.localLibraryItems
        let current = values.first { $0.id == item.id } ?? item
        let group = values.filter {
            allowed.contains($0.id) && $0.missingSince == nil && ($0.catalogGroupID == current.catalogGroupID ||
                ($0.metadata == nil && $0.identity?.seriesName == current.identity?.seriesName))
        }.sorted { ($0.identity?.episodeSortOrder ?? 0) < ($1.identity?.episodeSortOrder ?? 0) }
        localEpisodesByID = Dictionary(uniqueKeysWithValues: group.map { ($0.id.uuidString, $0) })
        if let series = (group.first(where: { $0.metadata != nil }) ?? item).localDetailItem(asSeries: true) {
            episodeIndex = EpisodeIndex(.init(series: series, episodes: group.compactMap { $0.localDetailItem() }))
            refreshEpisodeProgress()
        }
    }

    private var episodeImageWidth: Int {
        ArtworkSize.card(LucentUI.detailEpisodeImageWidth, scale: posterDisplayScale)
    }

    private func episodeArtworkURL(_ episode: JellyfinItem) -> URL? {
        guard server == nil else { return nil }
        let path = localItem(for: episode)?.catalogEpisode?.stillPath ?? item.metadata?.backdropPath ?? item.metadata?.posterPath
        guard let path else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w780\(path)")
    }

    private func load() async {
        guard let server, let remoteID else {
            updateLocalPage()
            if let currentSeason = activeEpisode?.parentIndexNumber { season = currentSeason }
            #if os(iOS) || os(macOS)
            if let index = seasonEpisodes.firstIndex(where: { $0.id == activeEpisode?.id }) {
                visibleEpisodeID = seasonEpisodes[index].id
            }
            #endif
            return
        }
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            let requestedAt = Date()
            let loaded = try await ServerEpisodeClient.seriesPage(baseAddress: server.base,
                userID: server.user, itemID: remoteID, token: server.token)
            try Task.checkCancellation()
            let index = await Task.detached(priority: .userInitiated) { EpisodeIndex(loaded) }.value
            try Task.checkCancellation()
            episodeIndex = index
            refreshEpisodeProgress()
            if let loaded { library.mergeServerCards([loaded.series], sourceID: server.sourceID, requestedAt: requestedAt) }
            if let currentSeason = activeEpisode?.parentIndexNumber { season = currentSeason }
            let currentIndex = seasonEpisodes.firstIndex { $0.id == activeEpisode?.id } ?? 0
            #if os(tvOS)
            if currentIndex > 0, let currentID = activeEpisode?.id {
                episodeJump = EpisodeJump(id: currentID, movesFocus: false)
            }
            #elseif os(iOS) || os(macOS)
            visibleEpisodeID = seasonEpisodes.indices.contains(currentIndex) ? seasonEpisodes[currentIndex].id : nil
            #endif
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func loadArtwork(remote: JellyfinItem?) async {
        if remoteID != nil {
            artworkResolved = true
            guard let remote, remote.imageTags?.primary == nil,
                  remote.backdropImageTags?.isEmpty != false else { return }
        }
        guard !needsParentSeriesArtwork || remote != nil else { return }
        let token = KeychainPasswordStore.metadataToken
        let remoteArtworkID = TMDBService.artworkID(remote: remote, metadata: nil)
        if let remoteArtworkID {
            guard remoteArtworkID != artworkRetriedID else { return }
            artworkRetriedID = remoteArtworkID
        }
        let result = try? await TMDBService.detailArtwork(remote: remote,
            metadata: needsParentSeriesArtwork ? nil : item.metadata, title: seriesName, television: true,
            language: TMDBService.deviceLanguage, token: token,
            displayWidthPixels: LucentDisplay.maximumArtworkPixels)
        guard !Task.isCancelled else { return }
        if let result, result.posterURL != nil || result.backdropURL != nil || artwork == nil { artwork = result }
        artworkResolved = true
    }
}

private struct MediaInfoCardRow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1)),
                      height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for card in subviews {
            let width = card.sizeThatFits(.unspecified).width
            card.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

#if os(macOS)
private extension View {
    func macDetailMaterialCapsule() -> some View {
        padding(.horizontal, 10)
            .frame(minHeight: 30)
            .macDetailGlassCapsule()
    }
}
#endif

struct DetailMediaMetadataPanel: View {
    let streams: [JellyfinItem.MediaSource.Stream]
    let source: JellyfinItem.MediaSource?
    let path: String?
    let providerIDs: [String: String]?
    let tmdbID: Int?
    let isSeries: Bool

    private struct ExternalLink: Identifiable {
        let title: String
        let url: URL
        var id: String { title }
    }

    private func provider(_ key: String) -> String? {
        providerIDs?.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    private var links: [ExternalLink] {
        var result: [ExternalLink] = []
        if let id = provider("Douban"), id.allSatisfy(\.isNumber),
           let url = URL(string: "https://movie.douban.com/subject/\(id)/") {
            result.append(.init(title: "豆瓣", url: url))
        }
        if let id = provider("Imdb"), id.range(of: "^tt[0-9]+$", options: .regularExpression) != nil,
           let url = URL(string: "https://www.imdb.com/title/\(id)/") {
            result.append(.init(title: "IMDb", url: url))
        }
        let resolvedTMDB = provider("Tmdb") ?? tmdbID.map(String.init)
        if let id = resolvedTMDB, !id.isEmpty, id.allSatisfy(\.isNumber) {
            let type = isSeries ? "tv" : "movie"
            if let url = URL(string: "https://www.themoviedb.org/\(type)/\(id)") {
                result.append(.init(title: "TheMovieDb", url: url))
            }
            if let url = URL(string: "https://trakt.tv/search/tmdb/\(id)?id_type=\(type)") {
                result.append(.init(title: "Trakt", url: url))
            }
        }
        return result
    }

    @Environment(\.colorScheme) private var colorScheme
    var foreground: Color = .white

    var body: some View {
        VStack(alignment: .leading, spacing: mediaInfoSectionSpacing) {
            #if !os(tvOS)
            if !links.isEmpty {
                VStack(alignment: .leading, spacing: LucentUI.detailTitleSpacing(14)) {
                    Text("链接").lucentDetailSectionHeading(foreground)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(links) { link in
                                Link(destination: link.url) {
                                    Label(link.title, systemImage: "link")
                                        .font(LucentUI.detailMetadataFont)
                                        #if os(macOS)
                                        .macDetailMaterialCapsule()
                                        #endif
                                }
                                #if os(macOS)
                                .buttonStyle(.plain)
                                #else
                                .lucentNativeGlassButton()
                                .frame(minHeight: 30)
                                .clipShape(Capsule())
                                #endif
                            }
                        }
                    }
                    .lucentGlassScrollSurface()
                    #if os(macOS)
                    .scrollContentBackground(.hidden)
                    .scrollClipDisabled(false)
                    #endif
                    .lucentDetailFocusRow()
                }
            }
            #endif
            VStack(alignment: .leading, spacing: LucentUI.detailTitleSpacing(14)) {
                Text("媒体信息").lucentDetailSectionHeading(foreground)
                if streams.isEmpty {
                    Text("暂无媒体流信息").font(.subheadline).foregroundStyle(foreground.lucentDetailSecondary(0.65))
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        MediaInfoCardRow(spacing: trackCardSpacing) {
                            ForEach(Array(streams.enumerated()), id: \.offset) { _, stream in
                                streamCard(stream)
                            }
                        }
                        #if os(tvOS)
                        .padding(.vertical, 16)
                        #else
                        .padding(.vertical, 2)
                        #endif
                    }
                    #if os(tvOS)
                    .contentMargins(.horizontal, 0, for: .scrollContent)
                    #else
                    .contentMargins(.trailing, 22)
                    #endif
                    .lucentGlassScrollSurface()
                    .lucentDetailFocusRow()
                }
                if let path, !path.isEmpty {
                    VStack(spacing: 4) {
                        Text((path as NSString).lastPathComponent).lineLimit(2)
                        HStack(spacing: 8) {
                            if let container = MediaInfoLabels.container(source?.container, filename: path) { Text(container) }
                            if let size = source?.size, size > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                            }
                        }
                    }
                    .font(LucentUI.detailMetadataFont)
                    .foregroundStyle(foreground.lucentDetailSecondary(0.6))
                    .frame(maxWidth: .infinity)
                    .padding(14)
                    .modifier(LucentGlass(shape: RoundedRectangle(cornerRadius: 18)))
                }
            }
        }
    }

    private var mediaInfoSectionSpacing: CGFloat {
        #if os(tvOS)
        60
        #else
        24
        #endif
    }

    private var mediaInfoTrackWidth: CGFloat {
        #if os(tvOS)
        416
        #else
        238
        #endif
    }

    private var trackCardSpacing: CGFloat {
        #if os(tvOS)
        34
        #else
        12
        #endif
    }

    private var metadataLabelWidth: CGFloat {
        #if os(tvOS)
        116
        #else
        72
        #endif
    }

    private func streamCard(_ stream: JellyfinItem.MediaSource.Stream) -> some View {
        let kind = stream.type ?? "媒体流"
        #if os(tvOS)
        let rowSpacing: CGFloat = 13
        #else
        let rowSpacing: CGFloat = 9
        #endif
        return VStack(alignment: .leading, spacing: rowSpacing) {
            HStack(spacing: 8) {
                Image(systemName: kind == "Video" ? "video" : kind == "Audio" ? "speaker.wave.2" : "captions.bubble")
                Text(LocalizedStringKey(kind == "Video" ? "视频" : kind == "Audio" ? "音频" : "字幕"))
                Spacer()
                if stream.isDefault == true { Image(systemName: "checkmark") }
            }
            #if os(tvOS)
            .font(.system(size: 27, weight: .semibold))
            #else
            .font(.headline)
            #endif
            .foregroundStyle(foreground)
            metadataRow("标题", stream.displayTitle)
            metadataRow("语言", stream.language)
            metadataRow("编码", stream.codec)
            if let width = stream.width, let height = stream.height {
                metadataRow("分辨率", "\(width)×\(height)")
            }
            if let rate = stream.averageFrameRate { metadataRow("帧率", rate.formatted(.number.locale(LocalizationPreferences.current.displayLocale))) }
            if let rate = stream.bitRate { metadataRow("比特率", "\(rate / 1000) kbps") }
            metadataRow("动态范围", stream.videoRangeType)
            metadataRow("配置", stream.profile)
            if let level = stream.level { metadataRow("等级", level.formatted(.number.locale(LocalizationPreferences.current.displayLocale))) }
            metadataRow("长宽比", stream.aspectRatio)
            if let channels = stream.channels { metadataRow("声道", "\(channels)") }
            metadataRow("布局", stream.channelLayout)
            if let sampleRate = stream.sampleRate { metadataRow("采样率", "\(sampleRate) Hz") }
            if let external = stream.isExternal { metadataRow("外部", external ? "是" : "否") }
            if let selected = stream.isDefault { metadataRow("默认", selected ? "是" : "否") }
            metadataRow("色域", stream.colorSpace)
            metadataRow("色偏", stream.colorTransfer)
            metadataRow("基色", stream.colorPrimaries)
            metadataRow("像素格式", stream.pixelFormat)
        }
        .padding(17)
        .frame(width: mediaInfoTrackWidth, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: LucentUI.mediaInfoCardHeight, maxHeight: .infinity, alignment: .topLeading)
        .modifier(LucentGlass(shape: RoundedRectangle(cornerRadius: 24)))
        .modifier(LucentDetailCardFocus(scale: 1.04))
    }

    @ViewBuilder private func metadataRow(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(alignment: .top, spacing: 9) {
                Text(LocalizedStringKey(label))
                    #if os(macOS)
                    .foregroundStyle(.primary)
                    #else
                    .foregroundStyle(foreground.opacity(0.9))
                    #endif
                    #if os(tvOS)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    #endif
                    .frame(width: metadataLabelWidth, alignment: .leading)
                Text(label == "语言" ? LocalizationPreferences.current.displayLocale.localizedString(forLanguageCode: value) ?? value : (value == "是" || value == "否" ? value.lucentLocalized : value)).foregroundStyle(foreground.lucentDetailSecondary(0.62)).lineLimit(2)
                Spacer(minLength: 0)
            }
            .font(LucentUI.detailMetadataFont)
        }
    }
}

#if os(tvOS)
private struct TelevisionEpisodeRangeTitle: View {
    let title: String
    let selected: Bool
    @Environment(\.isFocused) private var focused

    var body: some View {
        Text(title)
            .font(.caption.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected && !focused ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
    }
}
#endif
