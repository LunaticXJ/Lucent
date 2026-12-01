#if os(macOS)
import SwiftUI

/// Uses native scroll paging, preserving trackpad scrolling, accessibility and reduced motion.
struct MacHomeHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("lucent.home.autoplay") private var autoplay = true
    @Binding var index: Int
    let entries: [NativeMediaEntry]
    @ObservedObject var model: NativeHomeModel
    let open: (NativeMediaEntry) -> Void
    let theme: (String, (dark: Color, light: Color)) -> Void
    @State private var selection: String?
    @State private var scrolling = false
    @State private var lastInteraction = Date.distantPast

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(entries) { entry in
                    MacHomeHeroCard(entry: entry, model: model, open: { open(entry) },
                                    theme: { theme(entry.id, $0) })
                        .containerRelativeFrame(.horizontal)
                        .id(entry.id)
                }
            }.scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $selection)
        .onScrollPhaseChange { _, phase in
            scrolling = phase.isScrolling
            if phase.isScrolling { lastInteraction = Date() }
        }
        .frame(height: 440)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .overlay(alignment: .bottom) {
            HStack(spacing: 0) {
                ForEach(entries.indices, id: \.self) { offset in
                    let distance = abs(offset - index)
                    Button { select(offset) } label: {
                        Circle().fill(.primary.opacity(distance == 0 ? 1 : 0.5))
                            .frame(width: distance == 0 ? 8 : distance == 1 ? 6 : 4,
                                   height: distance == 0 ? 8 : distance == 1 ? 6 : 4)
                            .frame(width: 26, height: 30).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityLabel("第 \(offset + 1) 张：\(entries[offset].title)")
                    .accessibilityAddTraits(distance == 0 ? .isSelected : [])
                }
            }.padding(.horizontal, 6).background(.regularMaterial, in: Capsule()).padding(.bottom, 10)
        }
        .overlay(alignment: .leading) {
            if entries.count > 1 {
                Button("上一部", systemImage: "chevron.left") { select((index + entries.count - 1) % entries.count) }
                    .labelStyle(.iconOnly).padding(10)
            }
        }
        .overlay(alignment: .trailing) {
            if entries.count > 1 {
                Button("下一部", systemImage: "chevron.right") { select((index + 1) % entries.count) }
                    .labelStyle(.iconOnly).padding(10)
            }
        }
        .task(id: entries.map(\.id)) {
            guard !entries.isEmpty else { return }
            if let selection, entries.contains(where: { $0.id == selection }) { return }
            let restored = min(max(0, index), entries.count - 1)
            selection = entries[restored].id
        }
        .onChange(of: selection) { _, value in
            if let next = entries.firstIndex(where: { $0.id == value }), index != next { index = next }
        }
        .task(id: [String(autoplay)] + entries.map(\.id)) {
            guard autoplay else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard !scrolling, entries.count > 1, Date().timeIntervalSince(lastInteraction) >= 5 else { continue }
                select((index + 1) % entries.count, userInitiated: false)
            }
        }
    }
    private func select(_ offset: Int, userInitiated: Bool = true) {
        guard entries.indices.contains(offset) else { return }
        if userInitiated { lastInteraction = Date() }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) {
            selection = entries[offset].id
            index = offset
        }
    }
}

private struct MacHomeHeroCard: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.contentLocalizationID) private var localizationID
    let entry: NativeMediaEntry
    @ObservedObject var model: NativeHomeModel
    let open: () -> Void
    let theme: ((dark: Color, light: Color)) -> Void
    @State private var artwork: TMDBService.DetailArtwork?
    @State private var resolved = false
    @State private var detail: JellyfinItem?
    @State private var synopsis = false
    private var summary: String { detail?.overview ?? entry.overview }
    private var cacheKey: String { entry.id + "|" + localizationID }
    private var genres: [String] { detail?.genres ?? entry.remote?.genres ?? entry.local?.metadata?.genres ?? [] }
    private var date: String? {
        let raw = detail?.premiereDate ?? entry.remote?.premiereDate ?? entry.local?.metadata?.releaseDate
        return raw.flatMap { LocalizationPreferences.current.releaseDate($0) } ?? entry.yearText
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { geometry in
                NativeHeroBackground(entry: entry, preferredURL: artwork?.posterURL, onImage: { image in
                    theme(DetailPosterPalette.colors(from: image, darkFallback: .black))
                })
                    .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                LinearGradient(colors: [.black.opacity(0.12), .black.opacity(0.88)],
                               startPoint: .top, endPoint: .bottom)
            }
            VStack(alignment: .leading, spacing: 14) {
                if resolved {
                    DetailTitleArtwork(url: artwork?.logoURL, title: artwork?.localizedTitle ?? entry.title,
                                       maximumWidth: 420, maximumHeight: 125, foreground: .white)
                } else { Color.clear.frame(height: 125) }
                HStack(spacing: 10) {
                    if let rating = detail?.communityRating ?? entry.rating, rating > 0 {
                        Image(systemName: "star.fill").foregroundStyle(LucentUI.ratingTint)
                        Text(rating.formatted(.number.precision(.fractionLength(1))))
                    }
                    if let date { Text(date) }
                    if !genres.isEmpty { Text(genres.prefix(3).joined(separator: "、")).lineLimit(1) }
                }.font(.caption.weight(.semibold)).foregroundStyle(.white)
                if !summary.isEmpty {
                    Button { synopsis = true } label: {
                        Text(summary).font(.footnote).foregroundStyle(.white.opacity(0.88))
                            .lineLimit(3).multilineTextAlignment(.leading)
                    }.buttonStyle(.plain).help("查看完整简介")
                }
                // Interactive controls use the system foreground, independent of artwork text.
                Button("查看详情", systemImage: "play.fill", action: open)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 54).padding(.top, 28).padding(.bottom, 50)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .sheet(isPresented: $synopsis) { LucentSynopsisSheet(title: "简介", text: summary) { synopsis = false } }
        .task(id: cacheKey) {
            artwork = model.cachedHeroArtwork(cacheKey)
            resolved = artwork != nil
            guard !resolved else { return }
            if let id = entry.catalog.sourceID,
               let source = library.embySources.first(where: { $0.id == id }),
               let token = try? KeychainPasswordStore.embyToken(for: id), let remote = entry.remote {
                detail = try? await ServerDetailClient.item(baseAddress: source.baseAddress, userID: source.userID,
                    itemID: remote.id, token: token, fields: "ProviderIds,Overview,Genres,PremiereDate")
            } else if let id = entry.catalog.sourceID,
                      let source = library.jellyfinSources.first(where: { $0.id == id }),
                      let token = try? KeychainPasswordStore.jellyfinToken(for: id), let remote = entry.remote {
                detail = try? await ServerDetailClient.item(baseAddress: source.baseAddress, userID: source.userID,
                    itemID: remote.id, token: token, fields: "ProviderIds,Overview,Genres,PremiereDate")
            }
            guard !Task.isCancelled else { return }
            guard let token = try? KeychainPasswordStore.metadataToken(), !token.isEmpty else { resolved = true; return }
            let result = try? await TMDBService.detailArtwork(remote: detail ?? entry.remote, metadata: entry.local?.metadata,
                title: entry.title, television: entry.remote?.type == "Series" || entry.plex?.type == "show" || entry.local?.identity?.seriesName != nil,
                language: TMDBService.deviceLanguage, token: token, displayWidthPixels: LucentDisplay.maximumArtworkPixels)
            guard !Task.isCancelled else { return }
            artwork = result; resolved = true
            if let result { model.storeHeroArtwork(result, for: cacheKey) }
        }
    }
}
#endif
