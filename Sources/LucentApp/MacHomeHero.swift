#if os(macOS)
import SwiftUI

/// Presents one featured title at a time, with optional crossfades between titles.
struct MacHomeHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("lucent.home.autoplay") private var autoplay = true
    @Binding var index: Int
    let entries: [NativeMediaEntry]
    @ObservedObject var model: NativeHomeModel
    let height: CGFloat
    let isVisible: Bool
    let open: (NativeMediaEntry) -> Void
    let theme: (String, NSImage, ColorScheme?) -> Void
    @State private var hovered = false
    @State private var lastInteraction = Date.distantPast

    var body: some View {
        ZStack {
            if !entries.isEmpty {
                let entry = entries[min(max(index, 0), entries.count - 1)]
                MacHomeHeroCard(entry: entry, model: model,
                                open: { open(entry) }, theme: { theme(entry.id, $0, $1) })
                    .id(entry.id)
                    .transition(.opacity)
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 28).onEnded { value in
            guard abs(value.translation.width) > abs(value.translation.height) else { return }
            select(index + (value.translation.width < 0 ? 1 : -1))
        })
        .frame(height: height)
        .clipped()
        .overlay(alignment: .bottom) {
            HStack(spacing: 0) {
                ForEach(entries.indices, id: \.self) { offset in
                    let distance = abs(offset - index)
                    Button { select(offset) } label: {
                        Circle().fill(.primary.opacity(distance == 0 ? 1 : 0.5))
                            .frame(width: 6, height: 6)
                            .frame(width: 15, height: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityLabel("第 \(offset + 1) 张：\(entries[offset].title)")
                    .accessibilityAddTraits(distance == 0 ? .isSelected : [])
                }
            }.padding(.bottom, 4)
        }
        .overlay(alignment: .leading) {
            if hovered && entries.count > 1 {
                arrow("chevron.left", label: "上一部", offset: -1)
                    .padding(16)
            }
        }
        .overlay(alignment: .trailing) {
            if hovered && entries.count > 1 {
                arrow("chevron.right", label: "下一部", offset: 1)
                    .padding(16)
            }
        }
        .onHover { hovered = $0 }
        .onChange(of: entries.map(\.id), initial: true) { _, _ in
            index = min(max(0, index), max(0, entries.count - 1))
        }
        .task(id: [String(autoplay && isVisible)] + entries.map(\.id)) {
            guard autoplay && isVisible else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard entries.count > 1, Date().timeIntervalSince(lastInteraction) >= 5 else { continue }
                select(index + 1, userInitiated: false)
            }
        }
    }
    private func arrow(_ symbol: String, label: LocalizedStringKey, offset: Int) -> some View {
        Button { select(index + offset) } label: {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .lucentNativeGlassButton(circle: true, expands: true)
        .frame(width: 48, height: 48)
        .accessibilityLabel(label)
    }

    private func select(_ page: Int, userInitiated: Bool = true) {
        guard !entries.isEmpty else { return }
        if userInitiated { lastInteraction = Date() }
        let next = (page % entries.count + entries.count) % entries.count
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
            index = next
        }
    }
}

private struct MacHomeHeroCard: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.contentLocalizationID) private var localizationID
    let entry: NativeMediaEntry
    @ObservedObject var model: NativeHomeModel
    let open: () -> Void
    let theme: (NSImage, ColorScheme?) -> Void
    @State private var artwork: TMDBService.DetailArtwork?
    @State private var serverLogoRequest: URLRequest?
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

    private static func toolbarScheme(for image: NSImage, viewport: CGSize) -> ColorScheme? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              viewport.width > 0, viewport.height > 0 else { return nil }
        let scale = max(viewport.width / CGFloat(cgImage.width), viewport.height / CGFloat(cgImage.height))
        let crop = CGRect(x: (CGFloat(cgImage.width) - viewport.width / scale) / 2,
                          y: (CGFloat(cgImage.height) - viewport.height / scale) / 2,
                          width: min(180, viewport.width) / scale,
                          height: min(48, viewport.height) / scale).integral
        guard let sample = cgImage.cropping(to: crop) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        return pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1,
                                          bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let brightness = 0.2126 * Double(buffer[0]) + 0.7152 * Double(buffer[1]) + 0.0722 * Double(buffer[2])
            return brightness < 120 ? .dark : .light
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Button(action: open) {
                GeometryReader { geometry in
                    NativeHeroBackground(entry: entry, onImage: { image in
                        theme(image,
                              Self.toolbarScheme(for: image, viewport: geometry.size))
                    })
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .pinnedHeroArtworkWithShortFade()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.title)
            VStack(spacing: 9) {
                Button(action: open) {
                    DetailTitleArtwork(url: artwork?.logoURL, title: artwork?.localizedTitle ?? entry.title,
                                       fallbackRequest: serverLogoRequest, sourceID: entry.catalog.sourceID, maximumWidth: 300, maximumHeight: 84)
                }
                .buttonStyle(.plain)
                .help("查看详情")
                HStack(spacing: 8) {
                    if let year = entry.yearText ?? date { Text(year) }
                    if !genres.isEmpty { Text(genres.prefix(3).joined(separator: " · ")).lineLimit(1) }
                    ContentRatingBadge(rating: detail?.officialRating ?? entry.officialRating ?? artwork?.officialRating)
                }
                .font(.callout.weight(.semibold))
                if !summary.isEmpty {
                    Button { synopsis = true } label: {
                        Text(summary).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(2).multilineTextAlignment(.center)
                    }.buttonStyle(.plain).help("查看完整简介")
                }
                if let rating = detail?.communityRating ?? entry.rating, rating > 0 {
                    Label {
                        Text(rating.formatted(.number.precision(.fractionLength(1))))
                    } icon: {
                        Image(systemName: "star.fill").foregroundStyle(.orange)
                    }
                    .font(.callout.weight(.semibold))
                }
            }
            .frame(maxWidth: 740)
            .padding(.horizontal, 64)
            .padding(.bottom, 38)
        }
        .sheet(isPresented: $synopsis) { LucentSynopsisSheet(title: "简介", text: summary) { synopsis = false } }
        .task(id: cacheKey + "|" + (library.activeServerAddress(entry.catalog.sourceID) ?? "")) {
            artwork = model.cachedHeroArtwork(cacheKey)
            resolved = artwork != nil && (entry.officialRating != nil || artwork?.officialRating != nil || artwork?.hasRecentRatingLookup == true)
            if let id = entry.catalog.sourceID, let remote = entry.remote {
                let connection: (address: String, userID: String, token: String)?
                if let source = library.embySources.first(where: { $0.id == id }),
                   let token = try? KeychainPasswordStore.embyToken(for: id) {
                    connection = (source.baseAddress, source.userID, token)
                } else if let source = library.jellyfinSources.first(where: { $0.id == id }),
                          let token = try? KeychainPasswordStore.jellyfinToken(for: id) {
                    connection = (source.baseAddress, source.userID, token)
                } else {
                    connection = nil
                }
                serverLogoRequest = connection.flatMap {
                    ServerDetailClient.logoRequest(baseAddress: $0.address, token: $0.token, itemID: remote.id)
                }
                if !resolved, let connection {
                    detail = try? await ServerDetailClient.item(baseAddress: connection.address, userID: connection.userID,
                        itemID: remote.id, token: connection.token, fields: "ProviderIds,Overview,Genres,PremiereDate")
                }
            }
            guard !resolved else { return }
            guard !Task.isCancelled else { return }
            let token = KeychainPasswordStore.metadataToken
            let result = try? await TMDBService.homeArtwork(remote: detail ?? entry.remote, metadata: entry.local?.metadata, cached: artwork,
                title: entry.title, television: entry.remote?.type == "Series" || entry.plex?.type == "show" || entry.local?.identity?.seriesName != nil,
                language: TMDBService.deviceLanguage, token: token, displayWidthPixels: LucentDisplay.maximumArtworkPixels,
                knownRating: entry.officialRating)
            guard !Task.isCancelled else { return }
            artwork = result; resolved = true
            if let result { model.storeHeroArtwork(result, for: cacheKey) }
        }
    }
}
#endif
