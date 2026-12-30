import SwiftUI

struct MovieDetailView: View {
    #if os(macOS)
    @Environment(\.macPageCovered) private var macPageCovered
    #endif
    #if os(tvOS)
    @Namespace private var detailFocusScope
    @FocusState private var detailPlayFocused: Bool
    #endif
    @Environment(\.discPlaybackControlsHidden) private var discControlsHidden

    @Environment(\.displayScale) private var posterDisplayScale
    @Environment(\.contentLocalizationID) private var contentLocalizationID
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let showPerson: (JellyfinItem.Person) -> Void
    @State private var plexPeople: [JellyfinItem.Person] = []
    let item: MediaItem
    let onPlay: (MediaItem) -> Void
    let onMore: () -> Void
    @Binding var similarItemID: UUID?
    var onBack: (() -> Void)? = nil

    @State private var detail: JellyfinItem?
    @State private var overviewExpanded = false
    @State private var loadError: String?
    @State private var supplement: MediaMetadata?
    private var displayOverview: String? {
        if let text = detail?.overview, !text.isEmpty { return text }
        return supplement?.summary
    }
    private var displayPeople: [JellyfinItem.Person]? {
        if case .plexItem = item.location { return plexPeople }
        if let people = detail?.people, !people.isEmpty { return people }
        return supplement?.cast?.map {
            .init(id: "tmdb-" + String($0.id), name: $0.name, role: $0.character, primaryImageTag: $0.profilePath)
        }
    }
    @State private var artwork: TMDBService.DetailArtwork?
    @State private var artworkResolved = false
    @State private var artworkRetriedID: Int?
    @State private var serverConnection: (base: String, user: String, token: String, itemID: String, sourceID: UUID)?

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
    private var background: Color { colorScheme == .dark ? Color(red: 0.27, green: 0.22, blue: 0.20) : posterLightColor }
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

    private var server: (base: String, user: String, token: String, itemID: String, sourceID: UUID)? {
        serverConnection
    }

    private var titleLogoRequest: URLRequest? {
        server.flatMap { ServerDetailClient.logoRequest(baseAddress: $0.base, token: $0.token, itemID: $0.itemID) }
    }

    private func resolveServer() -> (base: String, user: String, token: String, itemID: String, sourceID: UUID)? {
        switch item.location {
        case .embyItem(let sourceID, let itemID):
            guard let source = library.embySources.first(where: { $0.id == sourceID }),
                  let token = try? KeychainPasswordStore.embyToken(for: sourceID) else { return nil }
            return (source.baseAddress, source.userID, token, itemID, sourceID)
        case .jellyfinItem(let sourceID, let itemID):
            guard let source = library.jellyfinSources.first(where: { $0.id == sourceID }),
                  let token = try? KeychainPasswordStore.jellyfinToken(for: sourceID) else { return nil }
            return (source.baseAddress, source.userID, token, itemID, sourceID)
        default: return nil
        }
    }

    private var source: JellyfinItem.MediaSource? { detail?.mediaSources?.first }
    private var streams: [JellyfinItem.MediaSource.Stream] { source?.mediaStreams ?? [] }
    private var video: JellyfinItem.MediaSource.Stream? { streams.first { $0.type == "Video" } }
    private var resume: LucentResumeProgress? {
        let local = library.items.first { $0.id == item.id } ?? item
        let remoteDuration = detail?.runTimeTicks.map { Double($0) / 10_000_000 }
        guard let detail, local.shouldUseProgress(from: detail, dated: detail.remoteStateDate) else {
            return LucentResumeProgress(position: local.resumePosition, duration: local.duration ?? remoteDuration)
        }
        let duration = remoteDuration ?? local.duration
        let position = PlaybackProgressPolicy.current.resumePosition(
            position: Double(detail.userData?.playbackPositionTicks ?? 0) / 10_000_000,
            duration: duration, watched: detail.userData?.played ?? false)
        return LucentResumeProgress(position: position, duration: duration)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    StretchyHeroHeader(height: (max(620, geometry.size.height * detailHeroFraction) * posterDisplayScale).rounded(.up) / posterDisplayScale) { height, pull in
                        hero(width: geometry.size.width, height: height, pull: pull)
                    }
                    #if os(tvOS)
                    let sectionSpacing: CGFloat = 60
                    let contentTopInset: CGFloat = 28
                    #elseif os(macOS)
                    let sectionSpacing: CGFloat = 26
                    let contentTopInset: CGFloat = 12
                    #else
                    let sectionSpacing: CGFloat = 26
                    let contentTopInset: CGFloat = 14
                    #endif
                    VStack(alignment: .leading, spacing: sectionSpacing) {
                        #if os(iOS)
                        if let summary = displayOverview ?? item.metadata?.summary ?? item.serverSummary,
                           !summary.isEmpty {
                            Button { overviewExpanded = true } label: {
                                Text(summary)
                                    .font(.footnote)
                                    .foregroundStyle(detailInk.lucentDetailSecondary(0.88))
                                    .lineSpacing(4)
                                    .lineLimit(3)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .lucentContentButtonStyle()
                            .accessibilityHint("点按查看完整简介")
                        } else if detail == nil && loadError == nil {
                            VStack(alignment: .leading, spacing: 8) {
                                DetailSkeletonBlock().frame(height: 14)
                                DetailSkeletonBlock().frame(width: 250, height: 14)
                            }
                        }
                        #endif
                        if detail == nil && loadError == nil {
                            DetailSkeletonBlock().frame(width: 110, height: 18)
                            HStack(spacing: LucentUI.detailCardSpacing) {
                                ForEach(0..<3, id: \.self) { _ in
                                    DetailSkeletonBlock().frame(width: LucentUI.detailCastImageWidth, height: LucentUI.detailCastImageHeight)
                                }
                            }
                            DetailMediaSkeleton()
                        } else {
                            castSection
                            if let server {
                                SimilarMediaSection(selectedID: $similarItemID, item: item, ink: detailInk, sourceID: server.sourceID, itemID: server.itemID,
                                                       base: server.base, user: server.user, token: server.token)
                            }
                            mediaSection
                        }
                        if let loadError {
                            Text(loadError).font(.caption).foregroundStyle(detailInk.lucentDetailSecondary(0.65))
                        }
                    }
                    #if os(tvOS) || os(macOS)
                    .padding(.horizontal, LucentUI.detailPageInset)
                    #else
                    .padding(.horizontal, 22)
                    .frame(maxWidth: LucentUI.detailContentWidth)
                    #endif
                    .padding(.top, contentTopInset)
                    .padding(.bottom, 54)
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
                let artworkHeight = max(620, geometry.size.height * detailHeroFraction)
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
            .background(background)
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
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar { if !macPageCovered { ToolbarItem(placement: .primaryAction) { navigationActions } } }
        #endif
        .onReceive(library.$items) { values in
            if server == nil, let current = values.first(where: { $0.id == item.id }) { detail = current.localDetailItem() }
        }
        .task(id: "\(detail?.id ?? "")|\(contentLocalizationID)") {
            supplement = nil
            guard server != nil, let remote = detail,
                  remote.overview?.isEmpty != false || remote.people?.isEmpty != false ||
                  (remote.officialRating?.isEmpty != false && item.serverOfficialRating == nil && item.metadata?.officialRating == nil),
                  let id = TMDBService.artworkID(remote: remote, metadata: nil) else { return }
            let extra = try? await TMDBService.catalog(id: id, television: false, token: KeychainPasswordStore.metadataToken)
            if !Task.isCancelled { supplement = extra }
        }
        .task(id: item.id) {
            plexPeople = await library.plexPeople(for: item)
        }
        .task(id: item.id) {
            serverConnection = resolveServer()
            await load()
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
            await loadArtwork(remote: nil)
            if artwork?.posterURL == nil, let detail {
                await loadArtwork(remote: detail)
            }
        }
        .onChange(of: detail?.id) { _, _ in
            #if os(tvOS)
            guard featuredArtwork?.artwork == nil else { return }
            #endif
            guard artworkResolved, artwork?.posterURL == nil, let detail else { return }
            Task { await loadArtwork(remote: detail) }
        }
        #if !os(tvOS)
        .downloadNotice($downloadFeedback)
        #endif
        .sheet(isPresented: $overviewExpanded) {
            LucentSynopsisSheet(title: "简介", text: displayOverview ?? item.metadata?.summary ?? item.serverSummary ?? "") { overviewExpanded = false }
        }
    }

    #if !os(tvOS)
    @State private var downloadFeedback: DownloadNotice?
    #endif

    private var navigationActions: some View {
        Menu {
            Button(item.watched ? "标记为未观看" : "标记为已看完", systemImage: item.watched ? "eye.slash" : "checkmark.circle") {
                if item.watched { library.markUnwatched(id: item.id) }
                else { library.markWatched(id: item.id) }
            }
            Button(item.isFavorite ? "取消收藏" : "收藏", systemImage: item.isFavorite ? "heart.slash" : "heart") {
                library.toggleFavorite(id: item.id)
            }
            #if !os(tvOS)
            if item.supportsDownload {
                Button("下载", systemImage: "arrow.down.circle") {
                    Task {
                        let added = await library.enqueueDownloads([item.id])
                        downloadFeedback = DownloadNotice(added: added)
                    }
                }
                .disabled(library.downloadedURL(for: item) != nil || library.downloadJobs[item.id]?.active == true)
            }
            #endif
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

    private var contentRating: String? {
        if let rating = detail?.officialRating ?? item.serverOfficialRating { return rating }
        #if os(tvOS)
        if let rating = featuredArtwork?.artwork?.officialRating { return rating }
        #endif
        return artwork?.officialRating ?? supplement?.officialRating ?? item.metadata?.officialRating
    }

    #if os(tvOS)
    private var televisionMetadata: String {
        var values: [String] = []
        if let date = displayDate { values.append(date) }
        if let genres = detail?.genres, !genres.isEmpty { values.append(genres.prefix(3).joined(separator: "、")) }
        return values.joined(separator: "  ·  ")
    }
    #endif

    private var detailHeroFraction: CGFloat {
        #if os(tvOS)
        0.94
        #elseif os(macOS)
        0.87
        #else
        0.76
        #endif
    }

    private func heroArtwork(width: CGFloat, height: CGFloat, pull: CGFloat) -> some View {
        #if os(tvOS)
        let preferredPoster: URL? = nil
        #elseif os(macOS)
        let preferredPoster: URL? = server == nil && item.metadata?.backdropPath == nil ? artwork?.posterURL : nil
        #else
        let preferredPoster = (resolveServer() != nil) ? nil : artwork?.posterURL
        #endif
        let catalogBackdrop = item.metadata?.backdropPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w1280\($0)") }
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
            LinearGradient(colors: [.black.opacity(0.28), .clear],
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
        if artworkResolved {
            SeriesArtwork(baseAddress: server?.base, sourceID: server?.sourceID, token: server?.token,
                          itemID: server?.itemID, backdrop: preferredPoster == nil,
                          fallback: fallbackArtwork,
                          preferredURL: preferredPoster,
                          maximumWidth: ArtworkSize.hero(width: width, height: height - pull, scale: posterDisplayScale), fallbackToBackdrop: true,
                          targetPixelSize: ArtworkSize.backdropTarget(width: width, height: height - pull, scale: posterDisplayScale),
                          fitPortraitArtwork: fitPortraitArtwork, onImage: updatePosterColors)
        } else { DetailSkeletonBlock(cornerRadius: 0) }
    }

    private func hero(width: CGFloat, height: CGFloat, pull: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            #if !os(tvOS)
            heroArtwork(width: width, height: height, pull: pull)
            #endif
            #if os(tvOS)
            let summary = displayOverview ?? item.metadata?.summary ?? item.serverSummary ?? ""
            let heroLoading = detail == nil && loadError == nil
            let titleArtwork = artwork ?? featuredArtwork?.artwork
            TVDetailHero(summary: summary, information: technicalSummary, metadata: televisionMetadata, officialRating: contentRating,
                         rating: detail?.communityRating ?? item.metadata?.rating,
                         isLoading: heroLoading, isTitleLoading: !artworkResolved && featuredArtwork?.artwork == nil) {
                DetailTitleArtwork(url: titleArtwork?.logoURL, title: titleArtwork?.localizedTitle ?? detail?.name ?? item.title,
                                   fallbackRequest: titleLogoRequest, sourceID: server?.sourceID,
                                   maximumWidth: 480, maximumHeight: 160)
            } actions: {
                VStack(alignment: .leading, spacing: 20) {
                    LucentPlayButton(resume: resume, progressFocused: detailPlayFocused, isLoading: heroLoading) { play() }
                        .focused($detailPlayFocused)
                        .prefersDefaultFocus(true, in: detailFocusScope)
                        .task(id: !heroLoading) {
                            guard !heroLoading else { return }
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
                            Button { library.toggleFavorite(id: item.id) } label: { TVDetailActionIcon(symbol: item.isFavorite ? "heart.fill" : "heart") }
                            Button { if item.watched { library.markUnwatched(id: item.id) } else { library.markWatched(id: item.id) } } label: { TVDetailActionIcon(symbol: "flag") }
                        }
                        .lucentNativeGlassButton(expands: true)
                        .frame(width: 480)
                        .lucentDetailFocusRow()
                    }
                }
            }
            #elseif os(macOS)
            MacMediaDetailHero(summary: displayOverview ?? item.metadata?.summary ?? item.serverSummary ?? "",
                               information: [displayDate, technicalSummary.isEmpty ? nil : technicalSummary].compactMap { $0 }.joined(separator: " · "),
                               genres: detail?.genres ?? item.metadata?.genres ?? [],
                               officialRating: contentRating,
                               rating: detail?.communityRating ?? item.metadata?.rating, ink: detailInk,
                               showSynopsis: { overviewExpanded = true }) {
                DetailTitleArtwork(url: artwork?.logoURL, title: artwork?.localizedTitle ?? detail?.name ?? item.title,
                                   fallbackRequest: titleLogoRequest, sourceID: server?.sourceID,
                                   maximumWidth: LucentUI.detailTitleWidth, maximumHeight: LucentUI.detailTitleHeight)
            } actions: {
                VStack(spacing: 8) {
                    LucentPlayButton(resume: resume,
                                     isLoading: detail == nil && loadError == nil) { play() }
                    HStack(spacing: 42) {
                        Button {
                            if item.watched { library.markUnwatched(id: item.id) }
                            else { library.markWatched(id: item.id) }
                        } label: {
                            Label(item.watched ? "标记为未观看" : "标记为已看完", systemImage: item.watched ? "flag.fill" : "flag")
                                .frame(width: 54, height: 34)
                                .macDetailGlassCapsule()
                        }
                        Button { library.toggleFavorite(id: item.id) } label: {
                            Label(item.isFavorite ? "取消收藏" : "收藏", systemImage: item.isFavorite ? "heart.fill" : "heart")
                                .frame(width: 54, height: 34)
                                .macDetailGlassCapsule()
                        }
                    }
                    .labelStyle(.iconOnly)
                    .font(.system(size: 17, weight: .medium))
                    .buttonStyle(.plain)
                }
            }
            #else
            VStack(alignment: .detailPlayCenter, spacing: 12) {
                Group {
                if artworkResolved {
                    DetailTitleArtwork(url: artwork?.logoURL,
                                       title: artwork?.localizedTitle ?? detail?.name ?? item.title,
                                       fallbackRequest: titleLogoRequest, sourceID: server?.sourceID,
                                       maximumWidth: LucentUI.detailTitleWidth, maximumHeight: LucentUI.detailTitleHeight)
                } else {
                    Color.clear.frame(height: 100)
                }
                }
                if detail == nil && loadError == nil {
                    DetailSkeletonBlock().frame(width: 150, height: 14).accessibilityHidden(true)
                    DetailSkeletonBlock().frame(width: 112, height: 14).accessibilityHidden(true)
                } else {
                    let rating = detail?.communityRating ?? item.metadata?.rating
                    HStack(spacing: 7) {
                        if let rating, rating > 0 {
                            Image(systemName: "star.fill").foregroundStyle(.orange)
                            Text(rating.formatted(.number.precision(.fractionLength(1))))
                        }
                        if let date = displayDate { Text((rating.map { $0 > 0 } == true ? "·  " : "") + date) }
                        if let genres = detail?.genres, !genres.isEmpty {
                            Text((rating.map { $0 > 0 } == true || displayDate != nil ? "·  " : "") + genres.prefix(2).joined(separator: "、")).lineLimit(1)
                        }
                        ContentRatingBadge(rating: contentRating)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(detailInk)
                    if (detail != nil || loadError != nil), !technicalSummary.isEmpty {
                        Text(technicalSummary)
                            .font(.caption)
                            .foregroundStyle(detailInk.lucentDetailSecondary(0.8))
                    }
                }
                LucentPlayButton(resume: resume,
                                 isLoading: detail == nil && loadError == nil) { play() }
                #if os(tvOS)
                .prefersDefaultFocus(true, in: detailFocusScope)
                #endif
                if detail == nil && loadError == nil {
                    DetailActionSkeleton()
                } else {
                    HStack(spacing: 42) {
                        Button { library.toggleFavorite(id: item.id) } label: {
                            Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                        }
                        Button {
                            if item.watched { library.markUnwatched(id: item.id) }
                            else { library.markWatched(id: item.id) }
                        } label: { Image(systemName: "flag") }
                    }
                    .font(.title3)
                    .lucentContentButtonStyle()
                    .padding(.top, 7)
                }
            }
            .frame(maxWidth: LucentUI.detailHeroContentWidth)
            .padding(.horizontal, 28)
            .padding(.bottom, 0)
            #endif
        }
        .frame(width: width, height: height, alignment: .bottom)
        .clipped()
    }

    private var displayDate: String? {
        if let raw = detail?.premiereDate, raw.count >= 10 {
            return LocalizationPreferences.current.releaseDate(raw) ?? String(raw.prefix(10))
        }
        if let year = detail?.productionYear { return String(year) }
        return nil
    }

    private var technicalSummary: String {
        let minutes = Int((detail?.runTimeTicks.map { Double($0) / 10_000_000 } ?? item.duration ?? 0) / 60)
        let duration = minutes > 0 ? "\(minutes / 60)小时\(minutes % 60)分钟" : nil
        let size = source?.size.flatMap { $0 > 0 ? String(format: "%.2f GB", Double($0) / 1_000_000_000) : nil }
        let resolution: String? = {
            guard let width = video?.width else { return nil }
            if width >= 3840 { return "4K" }
            if width >= 1920 { return "1080p" }
            if width >= 1280 { return "720p" }
            return "\(width)p"
        }()
        let codec = video?.codec?.uppercased()
        return [duration, size, resolution, codec].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var castSection: some View {
        if let people = displayPeople, !people.isEmpty {
            VStack(alignment: .leading, spacing: LucentUI.detailTitleSpacing(14)) {
                Text("演职人员").lucentDetailSectionHeading(detailInk)
                LucentDetailCastLayout {
                    ForEach(Array(people.prefix(20)), id: \.stableID) { person in
                        Button { showPerson(person) } label: {
                            VStack(alignment: .leading, spacing: LucentUI.castCaptionSpacing) {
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
                                #if os(tvOS)
                                .hoverEffect(.highlight)
                                #endif
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(person.name).font(LucentUI.detailCastNameFont).foregroundStyle(detailInk).lineLimit(1)
                                    if let role = person.role {
                                        Text(role).font(LucentUI.detailCastRoleFont).foregroundStyle(detailInk.lucentDetailSecondary(0.65)).lineLimit(1)
                                    }
                                }
                            }
                            .frame(width: LucentUI.detailCastImageWidth, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        #if os(tvOS)
                        .buttonStyle(.borderless)
                        .buttonBorderShape(.roundedRectangle)
                        #else
                        .buttonStyle(.plain)
                        #endif
                    }
                }
            }
        }
    }

    private var mediaSection: some View {
        DetailMediaMetadataPanel(streams: streams, source: source, path: detail?.path,
                                 providerIDs: detail?.providerIds, tmdbID: item.metadata?.providerID,
                                 isSeries: false, foreground: detailInk)
    }



    private func play() {
        var selected = library.items.first { $0.id == item.id } ?? item
        selected.position = resume?.position ?? 0
        if selected.position > 0 { selected.watched = false }
        if let duration = detail?.runTimeTicks, duration > 0 {
            selected.duration = Double(duration) / 10_000_000
        }
        onPlay(selected)
    }

    private func load() async {
        guard let server else {
            detail = (library.items.first { $0.id == item.id } ?? item).localDetailItem()
            return
        }
        do {
            let requestedAt = Date()
            let loaded = try await ServerDetailClient.item(baseAddress: server.base,
                userID: server.user, itemID: server.itemID, token: server.token)
            try Task.checkCancellation()
            detail = loaded
            switch item.location {
            case .embyItem(let source, _), .jellyfinItem(let source, _):
                library.mergeServerCards([loaded], sourceID: source, requestedAt: requestedAt)
            default: break
            }
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func loadArtwork(remote: JellyfinItem?) async {
        if resolveServer() != nil {
            artworkResolved = true
            guard let remote, remote.imageTags?.primary == nil,
                  remote.backdropImageTags?.isEmpty != false else { return }
        }
        let token = KeychainPasswordStore.metadataToken
        let remoteArtworkID = TMDBService.artworkID(remote: remote, metadata: nil)
        if let remoteArtworkID {
            guard remoteArtworkID != artworkRetriedID else { return }
            artworkRetriedID = remoteArtworkID
        }
        let result = try? await TMDBService.detailArtwork(remote: remote,
            metadata: item.metadata, title: remote?.name ?? item.title, television: false,
            language: TMDBService.deviceLanguage, token: token,
            displayWidthPixels: LucentDisplay.maximumArtworkPixels)
        guard !Task.isCancelled else { return }
        if let result, result.posterURL != nil || result.backdropURL != nil || artwork == nil { artwork = result }
        artworkResolved = true
    }
}

struct SimilarMediaSection: View {
    @EnvironmentObject private var library: LibraryStore
    @Binding var selectedID: UUID?
    let item: MediaItem
    let ink: Color
    let sourceID: UUID
    let itemID: String
    let base: String
    let user: String
    let token: String
    @State private var entries: [JellyfinItem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: LucentUI.detailTitleSpacing(14)) {
            if !entries.isEmpty {
                Text("类似作品").lucentDetailSectionHeading(ink)
                cards
            }
        }
        .task(id: "\(sourceID)|\(user)|\(itemID)") {
            entries = []
            guard let results = try? await ServerDetailClient.similar(baseAddress: base, userID: user,
                                                                      itemID: itemID, token: token),
                  !Task.isCancelled else { return }
            var seen: Set<String> = [itemID]
            entries = results.filter {
                ($0.type == "Movie" || $0.type == "Series") && seen.insert($0.id).inserted
            }
        }
    }

    private func open(_ entry: JellyfinItem) {
        switch item.location {
        case .embyItem:
            selectedID = library.openEmbyItem(sourceID: sourceID, remote: entry).id
        case .jellyfinItem:
            selectedID = library.openJellyfinItem(sourceID: sourceID, remote: entry).id
        default: return
        }
    }

    @ViewBuilder private var cards: some View {
        #if os(iOS)
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: mobileHomeMovieCardSpacing) {
                ForEach(entries, id: \.id) { entry in
                    let metadata = library.cardMetadata[LibraryStore.cardKey(sourceID: sourceID, itemID: entry.id)]
                    Button { open(entry) } label: {
                        MobileHomeMovieCard(title: metadata?.title ?? entry.name,
                                            year: metadata?.year ?? entry.displayYearText,
                                            rating: metadata?.rating ?? entry.communityRating) {
                            SeriesArtwork(baseAddress: base, sourceID: sourceID, token: token, itemID: entry.id,
                                          backdrop: false, fallback: nil, maximumWidth: LucentUI.catalogPosterRequestWidth)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        #else
        if let catalog = NativeCatalog.all(in: library).first(where: { $0.sourceID == sourceID }) {
            let items = entries.map { NativeMediaEntry(catalog: catalog, remote: $0, plex: nil, local: nil) }
            #if os(tvOS)
            TelevisionHomeCardRow(entries: items) { entry in
                NativeMediaCard.home(entry)
            } onSelect: { entry in
                if let remote = entry.remote { open(remote) }
            }
            #else
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: NativeMediaCard.homeSpacing) {
                    ForEach(items) { entry in
                        Button { if let remote = entry.remote { open(remote) } } label: {
                            NativeMediaCard.home(entry)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            #endif
        }
        #endif
    }
}
