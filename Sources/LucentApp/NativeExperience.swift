#if !os(iOS)
import SwiftUI
import Combine
#if os(tvOS)
import UIKit
import CryptoKit
import TVServices
#if DEBUG
import OSLog
#endif
#endif

#if os(tvOS)
struct TVHomeArtworkSeed {
    let localizationID: String
    let artwork: TMDBService.DetailArtwork?
    let backdrop: LucentPlatformImage?
}

extension EnvironmentValues {
    @Entry var tvHomeArtworkSeed: TVHomeArtworkSeed?
}

// Only the moving mask and the home actions observe scroll position.
@MainActor @Observable
final class TVArtworkScrollPosition {
    var offset: CGFloat = 0
}

private extension EnvironmentValues {
    @Entry var focusTelevisionHomeTab: () -> Void = {}
    @Entry var televisionHomeScrollPosition: TVArtworkScrollPosition?
}

private struct TelevisionHomeActionsOffset: ViewModifier {
    let position: TVArtworkScrollPosition

    func body(content: Content) -> some View {
        content.offset(y: -position.offset)
    }
}
#endif

enum NativeLayout {
    #if os(tvOS)
    static let pageInset = LucentUI.pageInset
    /// Child pages hide the tab bar and draw their own title row. This band
    /// puts that row's visible bottom edge on the system tab bar's bottom edge.
    static let sourceHeaderBottom: CGFloat = 116
    /// Fixed distance from the shared header line to the action row below it.
    static let sourceActionSpacing: CGFloat = 48
    static var sourceActionTop: CGFloat { sourceHeaderBottom + sourceActionSpacing }
    static let posterWidth: CGFloat = 230
    static let landscapeWidth: CGFloat = 370
    static let gridMinimum: CGFloat = 220
    static let gridMaximum: CGFloat = 300
    static let gridSpacing: CGFloat = 32
    #else
    static let pageInset: CGFloat = 32
    static let posterWidth: CGFloat = 190
    static let landscapeWidth: CGFloat = 280
    static let gridMinimum: CGFloat = 180
    static let gridMaximum: CGFloat = 280
    static let gridSpacing: CGFloat = 24
    #endif
}

// The page graph is shared; only the navigation chrome differs by input device.
enum NativeAppPage: String, CaseIterable, Identifiable {
    case home, sources, search, settings

    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "首页"
        case .sources: "片源"
        case .search: "搜索"
        case .settings: "设置"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .sources: "externaldrive"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        }
    }
}

struct NativeAppShell<Home: View, Sources: View, Search: View, Settings: View>: View {
    @Binding var page: NativeAppPage
    let searchModel: NativeSearchModel
    let refreshCatalog: (NativeCatalog) -> Void
    #if os(macOS)
    @State private var windowArtwork: NSImage?
    @Environment(\.openSettings) private var openSettings
    #endif
    #if os(tvOS)
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("lucent.home.selectedCatalog") private var selectedCatalog = "auto"
    @State private var showFavorites = false
    @AppStorage("lucent.library.displayName") private var libraryDisplayName = ""
    @State private var televisionHomeScrollPosition = TVArtworkScrollPosition()
    @State private var tabFocus = TelevisionTabFocus()
    @FocusState private var favoritesFocused: Bool

    #endif
    @ViewBuilder let home: () -> Home
    @ViewBuilder let sources: () -> Sources
    @ViewBuilder let search: () -> Search
    @ViewBuilder let settings: () -> Settings
    var body: some View {
        #if os(macOS)
        NavigationSplitView {
            List(selection: Binding<NativeAppPage?>(
                get: { page == .settings ? nil : page },
                set: { if let destination = $0 { page = destination } }
            )) {
                ForEach([NativeAppPage.home, .sources, .search], id: \.self) { value in
                    Label(LocalizedStringKey(value.title), systemImage: value.symbol).tag(value)
                }
                Button { openSettings() } label: {
                    Label("设置", systemImage: "gearshape")
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
            }
            .listStyle(.sidebar)
            .scrollContentBackground(windowArtwork == nil ? .automatic : .hidden)
            .lucentPageTitle("Lucent").navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            switch page {
            case .home: NavigationStack { home() }
            case .sources: sources()
            case .search: NavigationStack { search() }
            case .settings: NavigationStack { home() }
            }
        }.frame(minWidth: 900, minHeight: 640)
        .environment(\.usesMacWindowArtwork, true)
        .onPreferenceChange(MacWindowArtworkKey.self) { windowArtwork = $0 }
        .background {
            if let windowArtwork {
                MacArtworkCanvas(image: windowArtwork)
                    .ignoresSafeArea()
            }
        }
        .onChange(of: page) { previous, current in
            if current == .settings {
                page = previous == .settings ? .home : previous
                openSettings()
            }
        }
        #else
        TabView(selection: $page) {
            NavigationStack {
                home()
                    .environment(\.focusTelevisionHomeTab, returnFocusFromHero)
                    .environment(\.televisionHomeScrollPosition, televisionHomeScrollPosition)
                    .overlay(alignment: .topLeading) {
                        GeometryReader { geometry in
                            televisionActions
                                    .frame(width: geometry.size.width * 0.30,
                                           height: max(geometry.safeAreaInsets.top, 100),
                                           alignment: .leading)
                                    .modifier(TelevisionHomeActionsOffset(position: televisionHomeScrollPosition))
                                    .focusSection()
                                    .onAppear {
                                        tabFocus.homeVisible = true
                                        Task { @MainActor in refreshHomeTabFocus() }
                                    }
                                    .onDisappear {
                                        tabFocus.homeVisible = false
                                        updateHomeTabFocus(nil)
                                    }
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                        tabFocus.actionsFrame = $0
                                        refreshHomeTabFocus()
                                    }
                                    .frame(maxHeight: .infinity, alignment: .topLeading)
                                    .ignoresSafeArea(edges: .top)
                        }
                        .ignoresSafeArea(.container, edges: .horizontal)
                    }
            }.tabItem { Label("首页", systemImage: "house") }.tag(NativeAppPage.home)
            sources().tabItem { Label("片源", systemImage: "externaldrive") }.tag(NativeAppPage.sources)
            NavigationStack { search() }.tabItem { Label("搜索", systemImage: "magnifyingglass") }.tag(NativeAppPage.search)
            NavigationStack {
                TVSettingsLayout(title: "设置", symbol: "play.rectangle.on.rectangle") { settings() }
            }
            .tabItem { Label("设置", systemImage: "gearshape") }.tag(NativeAppPage.settings)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) {
            updateHomeNavigationFocus($0)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.movementDidFailNotification)) {
            bridgeTopNavigationFocus($0)
        }
        .onChange(of: page) { _, _ in refreshHomeTabFocus() }
        .background(TVAmbientBackground())
        .fullScreenCover(isPresented: $showFavorites) {
            NavigationStack {
                LucentFavoritesView()
                    .onExitCommand { showFavorites = false }
            }
            .background { TVAmbientBackground() }
        }
        #endif
    }

    #if os(tvOS)
    private final class TelevisionTabFocus {
        var homeVisible = false
        var actionsFrame = CGRect.zero
        weak var homeItem: (any UIFocusItem)?
        weak var catalogButton: UIButton?
        weak var favoritesButton: TVHomeFavoritesButton.FocusButton?
    }

    private func isNativeHomeTabCandidate(_ item: any UIFocusItem) -> Bool {
        guard tabFocus.homeVisible, let window = homeWindow else { return false }
        // After a navigation pop the tab can be represented by a non-view focus item.
        var ancestor: (any UIFocusEnvironment)? = item
        while let current = ancestor {
            if let bar = current as? UITabBar { return bar.window === window }
            ancestor = current.parentFocusEnvironment
        }
        guard let view = item as? UIView, view.window === window,
              !tabFocus.actionsFrame.isEmpty else { return false }
        let frame = view.convert(view.bounds, to: window)
        return frame.midX >= tabFocus.actionsFrame.maxX
            && frame.midY >= tabFocus.actionsFrame.minY
            && frame.midY <= tabFocus.actionsFrame.maxY
    }

    private func updateHomeNavigationFocus(_ notification: Notification) {
        guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext else { return }
        updateHomeTabFocus(context.nextFocusedItem)
        if page == .home, !showFavorites, context.focusHeading.contains(.up),
           isHomeHero(context.previouslyFocusedItem) {
            returnFocusFromHero()
        }
    }

    private func refreshHomeTabFocus() {
        let focusedItem = homeWindow.flatMap { UIFocusSystem(for: $0)?.focusedItem }
        updateHomeTabFocus(focusedItem)
    }

    private func updateHomeTabFocus(_ item: (any UIFocusItem)?) {
        let homeTab = page == .home && !showFavorites && item.map(isNativeHomeTabCandidate) == true
        if let favorites = tabFocus.favoritesButton {
            let catalog = tabFocus.catalogButton
            let actionsAvailable = page == .home && !showFavorites
            if actionsAvailable, let catalog, item === favorites {
                favorites.catalogEntryGuide.preferredFocusEnvironments = [catalog]
                favorites.catalogEntryGuide.isEnabled = true
            } else if actionsAvailable, let catalog, item === catalog {
                favorites.catalogEntryGuide.preferredFocusEnvironments = [favorites]
                favorites.catalogEntryGuide.isEnabled = true
            } else {
                favorites.catalogEntryGuide.isEnabled = false
                favorites.catalogEntryGuide.preferredFocusEnvironments = []
            }
        }
        if homeTab { tabFocus.homeItem = item }
    }

    private func isHomeHero(_ item: (any UIFocusItem)?) -> Bool {
        guard let item, let window = homeWindow, !tabFocus.actionsFrame.isEmpty else { return false }
        let frame: CGRect
        if let view = item as? UIView {
            frame = view.convert(view.bounds, to: window)
        } else if let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace {
            frame = space.convert(item.frame, to: window)
        } else {
            return false
        }
        return frame.height > window.bounds.height * 0.45
            && frame.midX > window.bounds.width * 0.30
            && frame.midX < window.bounds.width * 0.45
            && frame.midY > tabFocus.actionsFrame.maxY
    }

    private var homeWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)
    }

    private func returnFocusFromHero() {
        Task { @MainActor in
            guard page == .home, !showFavorites, let window = homeWindow else { return }
            if let current = UIFocusSystem(for: window)?.focusedItem, isNativeHomeTabCandidate(current) {
                return
            }
            focusHomeTab()
        }
    }

    private func focusHomeTab() {
        if let item = tabFocus.homeItem, let system = UIFocusSystem(for: item) {
            system.requestFocusUpdate(to: item)
            system.updateFocusIfNeeded()
            return
        }

        guard let window = homeWindow,
              let tabBar = visibleTabBar(in: window),
              let system = UIFocusSystem(for: tabBar) else { return }
        system.requestFocusUpdate(to: tabBar)
        system.updateFocusIfNeeded()
    }

    private func visibleTabBar(in view: UIView) -> UITabBar? {
        guard !view.isHidden, view.alpha > 0 else { return nil }
        if let tabBar = view as? UITabBar { return tabBar }
        return view.subviews.lazy.compactMap { visibleTabBar(in: $0) }.first
    }

    private func bridgeTopNavigationFocus(_ notification: Notification) {
        guard tabFocus.homeVisible, page == .home, !showFavorites,
              let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext else { return }
        if context.focusHeading.contains(.up), isHomeHero(context.previouslyFocusedItem) {
            returnFocusFromHero()
            return
        }
        guard let window = homeWindow,
              let item = context.previouslyFocusedItem ?? UIFocusSystem(for: window)?.focusedItem else { return }
        if context.focusHeading.contains(.left), isNativeHomeTabCandidate(item) {
            tabFocus.homeItem = item
            Task { @MainActor in
                guard page == .home, !showFavorites,
                      let current = UIFocusSystem(for: window)?.focusedItem, current === item else { return }
                favoritesFocused = true
            }
            return
        }

        if context.focusHeading.contains(.right), item === tabFocus.catalogButton {
            favoritesFocused = true
            return
        }
        guard item === tabFocus.favoritesButton else { return }
        if context.focusHeading.contains(.left) {
            focusHomeAction(tabFocus.catalogButton)
        } else if context.focusHeading.contains(.right) {
            focusHomeTab()
        }
    }

    private func focusHomeAction(_ button: UIButton?) {
        guard let button, let system = UIFocusSystem(for: button) else { return }
        system.requestFocusUpdate(to: button)
        system.updateFocusIfNeeded()
    }

    private var televisionCatalogs: [NativeCatalog] {
        let aggregateName = libraryDisplayName.isEmpty ? "我的媒体库" : libraryDisplayName
        return NativeCatalog.all(in: library).map { catalog in
            catalog.id == "library" ? NativeCatalog(id: catalog.id, name: aggregateName, asset: nil) : catalog
        }
    }

    private var televisionCurrentCatalog: NativeCatalog {
        let catalogs = televisionCatalogs
        let catalogID = library.resolvedHomeCatalogID(selectedCatalog)
        return catalogs.first { $0.id == catalogID } ?? catalogs[0]
    }

    private var televisionActions: some View {
        let current = televisionCurrentCatalog
        return HStack(spacing: 16) {
            TVHomeCatalogMenuButton(catalogs: televisionCatalogs, current: current,
                                    lines: library.lineSelection(for: current.id),
                                    onSwitch: { line in
                                        if let id = current.sourceID { library.switchLine(line, for: id) }
                                    },
                                    onSelect: { selectedCatalog = $0 }, onRefresh: { refreshCatalog(current) },
                                    onCreate: { tabFocus.catalogButton = $0 })
                .frame(width: LucentUI.controlSize, height: LucentUI.controlSize)

            TVHomeFavoritesButton(open: { showFavorites = true },
                                  onAttach: { button in
                tabFocus.favoritesButton = button
                refreshHomeTabFocus()
            })
                .focused($favoritesFocused)
                .frame(width: LucentUI.controlSize, height: LucentUI.controlSize)
        }
        .padding(.leading, NativeLayout.pageInset)
    }

    #endif
}

#if os(tvOS)
private func tvHomeActionConfiguration(symbol: String) -> UIButton.Configuration {
    var configuration: UIButton.Configuration
    if #available(tvOS 26, *) {
        configuration = .glass()
    } else {
        configuration = .filled()
    }
    configuration.cornerStyle = .capsule
    configuration.contentInsets = .zero
    configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 30))
    return configuration
}

struct TVSortHint: View {
    var body: some View {
        HStack(spacing: 7) {
            Text("点击")
            Image(systemName: "playpause.fill")
            Text("排序")
        }
        .font(.system(size: 21, weight: .medium))
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("点击播放暂停键排序")
        .allowsHitTesting(false)
    }
}

private struct TVHomeFavoritesButton: UIViewRepresentable {
    let open: () -> Void
    let onAttach: (FocusButton) -> Void

    final class FocusButton: UIButton {
        let catalogEntryGuide = UIFocusGuide()
        var onAttach: ((FocusButton) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            catalogEntryGuide.owningView?.removeLayoutGuide(catalogEntryGuide)
            catalogEntryGuide.isEnabled = false
            catalogEntryGuide.preferredFocusEnvironments = []
            guard let window else { return }
            window.addLayoutGuide(catalogEntryGuide)
            NSLayoutConstraint.activate([
                catalogEntryGuide.trailingAnchor.constraint(equalTo: leadingAnchor),
                catalogEntryGuide.widthAnchor.constraint(equalToConstant: 16),
                catalogEntryGuide.topAnchor.constraint(equalTo: topAnchor),
                catalogEntryGuide.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            onAttach?(self)
        }
    }

    final class Coordinator {
        var open: (() -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> FocusButton {
        let button = FocusButton(configuration: tvHomeActionConfiguration(symbol: "heart"),
                              primaryAction: UIAction { [weak coordinator = context.coordinator] _ in
            coordinator?.open?()
        })
        button.accessibilityLabel = "收藏".lucentLocalized
        button.onAttach = onAttach
        return button
    }

    func updateUIView(_ button: FocusButton, context: Context) {
        context.coordinator.open = open
        button.onAttach = onAttach
    }
}

private struct TVHomeCatalogMenuButton: UIViewRepresentable {
    let catalogs: [NativeCatalog]
    let current: NativeCatalog
    let lines: LibraryStore.LineSelection?
    let onSwitch: (UUID?) -> Void
    let onSelect: (String) -> Void
    let onRefresh: () -> Void
    let onCreate: (UIButton) -> Void

    final class Coordinator {
        var catalogs: [NativeCatalog] = []
        var current: NativeCatalog?
        var lines: LibraryStore.LineSelection?
        var switchLine: ((UUID?) -> Void)?
        var select: ((String) -> Void)?
        var refresh: (() -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.showsMenuAsPrimaryAction = true
        onCreate(button)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.switchLine = onSwitch
        coordinator.select = onSelect
        coordinator.refresh = onRefresh
        // Scrolling updates this view. Keep the same native menu installed
        // throughout presentation and dismissal unless its contents change.
        guard coordinator.catalogs != catalogs || coordinator.current != current || coordinator.lines != lines else { return }
        coordinator.catalogs = catalogs
        coordinator.current = current
        coordinator.lines = lines

        var configuration = tvHomeActionConfiguration(symbol: "rectangle.stack")
        if let image = current.asset.flatMap({ UIImage(named: $0) })?
            .preparingThumbnail(of: CGSize(width: 42, height: 42)) {
            configuration.image = image.withRenderingMode(.alwaysOriginal)
        }
        button.configuration = configuration
        button.accessibilityLabel = "\("首页片源".lucentLocalized)：\(current.name)"

        var rows: [UIMenuElement] = catalogs.map { catalog in
            UIAction(title: catalog.name,
                     image: catalog.asset.flatMap { UIImage(named: $0) } ?? UIImage(systemName: "rectangle.stack"),
                     identifier: UIAction.Identifier(catalog.id),
                     state: catalog.id == current.id ? .on : .off) { [weak coordinator] _ in
                coordinator?.select?(catalog.id)
            }
        }
        if current.id != "library" {
            let refresh = UIAction(title: "刷新首页".lucentLocalized,
                                   image: UIImage(systemName: "arrow.clockwise")) { [weak coordinator] _ in
                coordinator?.refresh?()
            }
            var actions: [UIMenuElement] = []
            if let lines {
                func action(_ title: String, id: UUID?) -> UIAction {
                    UIAction(title: title, state: lines.selected == id ? .on : .off) { [weak coordinator] _ in
                        guard coordinator?.lines == lines, id != lines.selected else { return }
                        coordinator?.switchLine?(id)
                    }
                }
                let choices = [action("主线路".lucentLocalized, id: nil)]
                    + lines.backups.map { action($0.name, id: $0.id) }
                actions.append(UIMenu(title: "切换线路".lucentLocalized,
                                      image: UIImage(systemName: "arrow.triangle.swap"),
                                      children: choices))
            }
            actions.append(refresh)
            rows.append(UIMenu(options: .displayInline, children: actions))
        }
        button.menu = UIMenu(children: rows)
    }
}

struct TVAmbientBackground: View {
    var body: some View {
        LinearGradient(colors: [
            Color(red: 0.19, green: 0.25, blue: 0.28),
            Color(red: 0.29, green: 0.21, blue: 0.24),
            Color(red: 0.12, green: 0.17, blue: 0.24)
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
        .ignoresSafeArea()
    }
}

struct TVPinnedDetailArtwork<Artwork: View>: View {
    let image: LucentPlatformImage?
    let foregroundFadeHeight: CGFloat
    var artworkPosition: TVArtworkScrollPosition? = nil
    @ViewBuilder let artwork: () -> Artwork
    @State private var softenedArtwork: (source: LucentPlatformImage, image: LucentPlatformImage)?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                LucentUI.page
                if let image {
                    if let softenedArtwork, softenedArtwork.source === image {
                        framedArtwork(softenedArtwork.image, size: geometry.size)
                    } else {
                        framedArtwork(image, size: geometry.size)
                            .blur(radius: 42, opaque: true)
                    }
                }

                let hasLandscapeArtwork = image.map { $0.size.width > $0.size.height } ?? false
                artwork().opacity(hasLandscapeArtwork ? 0 : 1)
                if hasLandscapeArtwork, let image {
                    framedArtwork(image, size: geometry.size)
                        .mask {
                            TVDetailArtworkFade(artworkHeight: foregroundFadeHeight,
                                                maskHeight: geometry.size.height, artworkPosition: artworkPosition)
                        }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .clipped()
            .overlay {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.26), location: 0),
                    .init(color: .black.opacity(0.12), location: 0.30),
                    .init(color: .black.opacity(0.35), location: 0.70),
                    .init(color: .black.opacity(0.76), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: image.map(ObjectIdentifier.init)) {
            guard let image,
                  let softened = await ArtworkImageDecoder.softenedImage(image), !Task.isCancelled else { return }
            softenedArtwork = (image, softened)
        }
    }

    private func framedArtwork(_ image: LucentPlatformImage, size: CGSize) -> some View {
        Image(lucentImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size.width, height: size.height)
            .clipped()
    }
}

struct TVDetailArtworkFade: View {
    let artworkHeight: CGFloat
    var maskHeight: CGFloat? = nil
    var artworkPosition: TVArtworkScrollPosition? = nil

    // A smoothstep ramp has zero slope where the layers meet.
    private static let stops: [Gradient.Stop] = (0...16).map { step in
        let t = Double(step) / 16
        return .init(color: .black.opacity(1 - t * t * (3 - 2 * t)), location: t)
    }

    var body: some View {
        let height = max(1, maskHeight ?? artworkHeight)
        let offset = artworkPosition?.offset ?? 0
        let shift = min(artworkHeight * 1.15, offset / 0.8)
        return LinearGradient(stops: Self.stops,
                              startPoint: UnitPoint(x: 0.5, y: (artworkHeight * 0.64 - shift) / height),
                              endPoint: UnitPoint(x: 0.5, y: (artworkHeight * 1.06 - shift) / height))
    }
}

struct TVDetailHero<Title: View, Actions: View>: View {
    let summary: String
    let information: String
    var metadata: String = ""
    var officialRating: String?
    var rating: Double? = nil
    let isLoading: Bool
    let isTitleLoading: Bool
    @ViewBuilder let title: () -> Title
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            VStack(alignment: .detailPlayCenter, spacing: 30) {
                Group {
                    if isTitleLoading {
                        DetailSkeletonBlock().frame(width: 330, height: 94)
                            .frame(height: 160, alignment: .bottomLeading)
                            .accessibilityHidden(true)
                    } else {
                        title()
                    }
                }
                .frame(width: 480)
                actions()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 10) {
                if isLoading {
                    DetailSkeletonBlock().frame(width: 390, height: 26)
                    DetailSkeletonBlock().frame(width: 290, height: 22)
                    VStack(alignment: .leading, spacing: 12) {
                        DetailSkeletonBlock().frame(maxWidth: 820).frame(height: 21)
                        DetailSkeletonBlock().frame(maxWidth: 640).frame(height: 21)
                    }
                    .padding(.top, 14)
                } else {
                    informationContent
                }
            }
            .accessibilityHidden(isLoading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 540)
            .allowsHitTesting(false)
        }
        .padding(.horizontal, LucentUI.detailPageInset)
        .padding(.bottom, 48)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var informationContent: some View {
        if rating.map({ $0 > 0 }) == true || !metadata.isEmpty || officialRating != nil {
            HStack(spacing: 12) {
                if let rating, rating > 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "star.fill").foregroundStyle(LucentUI.ratingTint)
                        Text(rating, format: .number.precision(.fractionLength(1)))
                    }
                }
                if !metadata.isEmpty { Text(metadata).lineLimit(1) }
                ContentRatingBadge(rating: officialRating)
            }
            .font(.system(size: 29, weight: .semibold))
            .foregroundStyle(.white)
        }
        if !information.isEmpty {
            Text(information)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
                .lineLimit(1)
        }
        if !summary.isEmpty {
            Text(summary)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
                .lineSpacing(4)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 14)
        }
    }
}

struct TVDetailActionIcon: View {
    let symbol: String

    var body: some View {
        ZStack {
            // Match the episode header's text buttons without enlarging the icon.
            Text(" ").font(LucentUI.detailSectionTitleFont).hidden().accessibilityHidden(true)
            Image(systemName: symbol).font(.caption)
        }
        .frame(maxWidth: .infinity)
    }
}

struct TVDetailActionSkeleton: View {
    var body: some View {
        HStack(spacing: 28) {
            DetailSkeletonBlock(cornerRadius: 24).frame(height: LucentUI.controlSize)
            DetailSkeletonBlock(cornerRadius: 24).frame(height: LucentUI.controlSize)
        }
        .frame(width: 480)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}

struct TVSettingsHelp {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
}

extension FocusedValues {
    @Entry var tvSettingsHelp: TVSettingsHelp?
}

extension EnvironmentValues {
    @Entry var tvSettingsFocusScope: Namespace.ID?
}

struct TVSettingsLayout<Content: View>: View {
    let title: String
    let symbol: String
    var illustrationAsset: String? = nil
    var horizontalInset: CGFloat = NativeLayout.pageInset
    var initialHelp: LocalizedStringKey? = nil
    private var showsFocusedHelp: Bool { initialHelp != nil }
    @Namespace private var settingsFocus
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - 2 * horizontalInset)
            let formWidth = min(900, width * 0.56)
            let illustrationWidth = max(0, width - columnSpacing - formWidth)
            if title.isEmpty {
                columns(settingsWidth: formWidth, illustrationWidth: illustrationWidth)
                    .labeledContentStyle(TVLeadingFormFields())
            } else {
                columns(settingsWidth: formWidth, illustrationWidth: illustrationWidth)
            }
        }
        .ignoresSafeArea(.container, edges: .horizontal)
        .environment(\.tvSettingsFocusScope, showsFocusedHelp ? settingsFocus : nil)
        .focusScope(settingsFocus)
    }

    private let columnSpacing: CGFloat = 90

    private func columns(settingsWidth: CGFloat, illustrationWidth: CGFloat) -> some View {
        HStack(spacing: columnSpacing) {
            VStack(spacing: 28) {
                if showsFocusedHelp {
                    Text(LocalizedStringKey(title))
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                }
                if let illustrationAsset {
                    Image(illustrationAsset)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 200, height: 200)
                } else if title == "设置" {
                    Image(TVAppIconSelection.shared.current.previewName)
                        .resizable().scaledToFit().frame(width: 420, height: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 80))
                        .onAppear { TVAppIconSelection.shared.refresh() }
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 170, weight: .ultraLight))
                        .frame(height: showsFocusedHelp ? 200 : nil)
                }
                if showsFocusedHelp { TVSettingsFocusedHelp() }
            }
            .frame(maxWidth: .infinity)
            .frame(width: illustrationWidth)
            .accessibilityLabel(Text(LocalizedStringKey(title)))
            content()
                .multilineTextAlignment(.leading)
                .scrollClipDisabled()
                .padding(.leading, 32)
                .frame(width: settingsWidth)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .focusSection()
                #if DEBUG
                .modifier(TVSettingsPositionDiagnostics())
                #endif
        }
        .padding(.horizontal, horizontalInset)
        .background(TVAmbientBackground())
    }
}

#if DEBUG
private struct TVSettingsPositionDiagnostics: ViewModifier {
    private static let log = Logger(subsystem: "com.lucent.app", category: "TVSettingsLayout")

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { geometry in
                let frame = geometry.frame(in: .global)
                return CGSize(width: frame.minX, height: frame.width)
            } action: { previous, current in
                Self.log.notice("Form x/width: \(previous.width, privacy: .public)/\(previous.height, privacy: .public) → \(current.width, privacy: .public)/\(current.height, privacy: .public)")
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.x + geometry.contentInsets.leading
            } action: { previous, current in
                Self.log.notice("Form horizontal scroll: \(previous, privacy: .public) → \(current, privacy: .public)")
            }
    }
}
#endif

private struct TVSettingsFocusedHelp: View {
    @FocusedValue(\.tvSettingsHelp) private var focusedHelp

    var body: some View {
        Color.clear
            .frame(height: 72)
            .frame(maxWidth: 450)
            .overlay(alignment: .top) {
                if let focusedHelp {
                    Text(focusedHelp.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 24)
                }
            }
            .allowsHitTesting(false)
    }
}

struct TVConnectionSubmitButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }
}

private struct TVLeadingFormFields: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 24) {
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 220, alignment: .leading)
            configuration.content
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

struct TVSecondaryFormLayout<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: LocalizedStringKey
    var storageSymbol: String? = nil
    var illustrationAsset: String? = nil
    var cancel: (() -> Void)? = nil
    var cancelDisabled = false
    @ViewBuilder let content: () -> Content

    @ViewBuilder private var pageContent: some View {
        if storageSymbol != nil || illustrationAsset != nil {
            TVSettingsLayout(title: "", symbol: storageSymbol ?? "server.rack",
                             illustrationAsset: illustrationAsset, horizontalInset: LucentUI.pageInset, content: content)
        } else {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, LucentUI.pageInset)
        }
    }

    var body: some View {
        pageContent
            .modifier(TVSecondaryPageChrome(title: title, actionSize: .regular,
                                            horizontalInset: LucentUI.pageInset, matchesSourceTab: true))
            .onExitCommand {
                guard !cancelDisabled else { return }
                if let cancel { cancel() } else { dismiss() }
            }
    }
}

enum TVMorePageLayout {
    static let gridSpacing: CGFloat = 48
    static let captionSpacing: CGFloat = 30
    static var overviewColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: gridSpacing, alignment: .top),
              count: LucentUI.libraryOverviewColumnCount)
    }
    static let gridTopInset: CGFloat = 18
}

struct TVSecondaryPageHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var showsTitle = true
    var horizontalInset: CGFloat = NativeLayout.pageInset
    var matchesSourceTab = true
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        ZStack(alignment: .trailing) {
            if showsTitle {
                Text(title)
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityAddTraits(.isHeader)
            } else {
                Color.clear.frame(height: 0).accessibilityHidden(true).allowsHitTesting(false)
            }
            trailing()
        }
        .frame(height: LucentUI.controlSize)
        .padding(.horizontal, horizontalInset)
        .padding(.top, matchesSourceTab ? 0 : NativeLayout.pageInset)
        .frame(height: matchesSourceTab ? NativeLayout.sourceHeaderBottom : nil, alignment: .bottom)
        .padding(.bottom, matchesSourceTab ? NativeLayout.sourceActionSpacing : 0)
        .focusSection()
    }
}

extension View {
    func tvPageMargins() -> some View {
        frame(maxWidth: .infinity)
            .padding(.horizontal, LucentUI.pageInset)
            .ignoresSafeArea(.container, edges: .horizontal)
    }

    func tvPinnedPageAction<Action: View>(horizontalInset: CGFloat = NativeLayout.pageInset,
                                         @ViewBuilder action: @escaping () -> Action) -> some View {
        overlay(alignment: .topTrailing) {
            TVSecondaryPageHeader(title: "", showsTitle: false, horizontalInset: horizontalInset, trailing: action)
        }
    }
}

struct TVSecondaryPageChrome: ViewModifier {
    let title: LocalizedStringKey
    var actionTitle: LocalizedStringKey? = nil
    var actionDisabled = false
    var actionSize: ControlSize = .small
    var horizontalInset: CGFloat = NativeLayout.pageInset
    var matchesSourceTab = false
    var showsTitle = true
    var action: () -> Void = {}

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                TVSecondaryPageHeader(title: title, showsTitle: showsTitle,
                                      horizontalInset: horizontalInset, matchesSourceTab: matchesSourceTab) {
                    if let actionTitle {
                        Button(action: action) {
                            Text(actionTitle).font(actionSize == .regular ? .callout : .caption)
                        }
                        .controlSize(actionSize)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .disabled(actionDisabled)
                    }
                }
            }
            .ignoresSafeArea(.container, edges: [.top, .horizontal])
            .background(TVAmbientBackground())
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
    }
}

#endif

struct NativeCatalog: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let asset: String?
    var sourceID: UUID? { id.split(separator: ":").last.flatMap { UUID(uuidString: String($0)) } }
    @MainActor static func all(in library: LibraryStore) -> [Self] {
        [.init(id: "library", name: UserDefaults.standard.string(forKey: "lucent.library.displayName").flatMap { $0.isEmpty ? nil : $0 } ?? "聚合媒体库", asset: nil)] +
        library.embySources.map { .init(id: "emby:\($0.id)", name: $0.name, asset: $0.kind.assetName) } +
        library.jellyfinSources.map { .init(id: "jellyfin:\($0.id)", name: $0.name, asset: "JellyfinBrand") } +
        library.plexSources.map { .init(id: "plex:\($0.id)", name: $0.name, asset: "PlexBrand") }
    }
}

struct NativeMediaEntry: Identifiable, Sendable {
    let catalog: NativeCatalog
    let remote: JellyfinItem?
    let plex: PlexItem?
    let local: MediaItem?
    var id: String { catalog.id + ":" + (remote?.id ?? plex?.ratingKey ?? local?.id.uuidString ?? "") }
    var title: String { remote?.name ?? plex?.title ?? local?.catalogDisplayTitle ?? "" }
    var overview: String { remote?.overview ?? local?.metadata?.summary ?? "" }
    var rating: Double? { remote?.communityRating ?? plex?.rating ?? local?.metadata?.rating }
    var officialRating: String? {
        remote?.officialRating ?? plex?.contentRating ?? local?.serverOfficialRating ?? local?.metadata?.officialRating
    }
    var year: Int? { remote?.displayYear ?? plex?.year ?? local?.catalogDisplayYear }
    var yearText: String? { remote?.displayYearText ?? local?.catalogDisplayYearText ?? plex?.year.map(String.init) }
    var isMovie: Bool {
        if let remote { return remote.type == "Movie" }
        if let plex { return plex.type == "movie" }
        return local?.identity?.seriesName == nil && local != nil
    }
    var position: Double {
        if let local { return local.position }
        if let plex { return (plex.viewOffset ?? 0) / 1000 }
        return Double(remote?.userData?.playbackPositionTicks ?? 0) / 10_000_000
    }
    var duration: Double? {
        if let local { return local.duration ?? local.technicalInfo?.duration }
        if let plex { return plex.duration.map { $0 / 1000 } }
        return remote?.runTimeTicks.map { Double($0) / 10_000_000 }
    }
    var progress: Double {
        guard let duration, duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }
    @MainActor func open(in library: LibraryStore) -> MediaItem? {
        if let local { return local }
        guard let id = catalog.sourceID else { return nil }
        if let remote {
            return catalog.id.hasPrefix("emby:") ? library.openEmbyItem(sourceID: id, remote: remote) : library.openJellyfinItem(sourceID: id, remote: remote)
        }
        if let plex { return library.openPlexItem(sourceID: id, remote: plex) }
        return nil
    }
    @MainActor func artwork(in library: LibraryStore, landscape: Bool = false, width: Int = 500) -> URLRequest? {
        if let local {
            let backdrop = landscape ? local.metadata?.backdropPath : nil
            let url = (backdrop ?? local.metadata?.posterPath).flatMap {
                URL(string: "https://image.tmdb.org/t/p/\(ArtworkSize.tmdb(width, backdrop: backdrop != nil))\($0)")
            }
            if let file = library.posterURL(for: local), backdrop == nil || width < 780 { return URLRequest(url: file) }
            return url.map { URLRequest(url: $0) }
        }
        guard let id = catalog.sourceID else { return nil }
        if let source = library.embySources.first(where: { $0.id == id }), let remote,
           let token = try? KeychainPasswordStore.embyToken(for: id) {
            return EmbyClient.posterRequest(source: source, token: token, itemID: remote.id, maxWidth: width)
        }
        if let source = library.jellyfinSources.first(where: { $0.id == id }), let remote,
           let token = try? KeychainPasswordStore.jellyfinToken(for: id) {
            return JellyfinClient.posterRequest(source: source, token: token, itemID: remote.id, maxWidth: width)
        }
        if let source = library.plexSources.first(where: { $0.id == id }), let thumb = plex?.thumb,
           let token = try? KeychainPasswordStore.plexToken(for: id) {
            return PlexClient.posterRequest(source: source, token: token, thumb: thumb)
        }
        return nil
    }

    var continuingItem: MediaCard? {
        if let remote { return MediaCard(server: remote) }
        if let local { return MediaCard(local: local, asSeries: false) }
        return nil
    }

    @MainActor func cachedYear(in library: LibraryStore) -> String? {
        guard let sourceID = catalog.sourceID, let itemID = remote?.id else { return nil }
        return library.cardMetadata[LibraryStore.cardKey(sourceID: sourceID, itemID: itemID)]?.year
    }

    #if os(tvOS)
    @MainActor func continuingFallbacks(in library: LibraryStore, width: Int, primary: URLRequest?) -> [URLRequest] {
        if let local, let path = local.metadata?.backdropPath,
           let url = URL(string: "https://image.tmdb.org/t/p/\(ArtworkSize.tmdb(width, backdrop: true))\(path)") {
            return [URLRequest(url: url)]
        }
        guard let id = catalog.sourceID else { return [] }
        if let plex, let art = plex.art ?? plex.grandparentArt,
           let source = library.plexSources.first(where: { $0.id == id }),
           let token = try? KeychainPasswordStore.plexToken(for: id),
           let request = PlexClient.posterRequest(source: source, token: token, thumb: art) {
            return [request]
        }
        guard let remote else { return [] }
        let target = remote.seriesId ?? remote.id
        let poster: URLRequest?
        if let source = library.embySources.first(where: { $0.id == id }),
           let token = try? KeychainPasswordStore.embyToken(for: id) {
            poster = EmbyClient.posterRequest(source: source, token: token, itemID: target, maxWidth: width)
        } else if let source = library.jellyfinSources.first(where: { $0.id == id }),
                  let token = try? KeychainPasswordStore.jellyfinToken(for: id) {
            poster = JellyfinClient.posterRequest(source: source, token: token, itemID: target, maxWidth: width)
        } else { return [] }
        guard let poster, let base = poster.url?.deletingLastPathComponent() else { return [] }
        return ["Backdrop/0", "Thumb", "Primary"].compactMap { path -> URLRequest? in
            var request = poster
            request.url = base.appendingPathComponent(path)
            return request.url?.path == primary?.url?.path ? nil : request
        }
    }
    #endif

    @MainActor func continuingArtwork(in library: LibraryStore, width: Int = 960) -> (request: URLRequest?, cacheKey: String, fitsImage: Bool) {
        let embyMovie = isMovie && catalog.id.hasPrefix("emby:")
        if embyMovie, let remote, let id = catalog.sourceID,
           let source = library.embySources.first(where: { $0.id == id }),
           let token = try? KeychainPasswordStore.embyToken(for: id),
           let request = EmbyClient.landscapeMovieRequest(source: source, token: token, item: remote, maxWidth: width) {
            let path = EmbyClient.artworkCachePath(request, source: source)
            return (request, "native|\(self.id)|\(path)", false)
        }
        return (artwork(in: library, landscape: true, width: width), "native|\(id)|true", embyMovie)
    }
}

struct NativeMediaCard: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.displayScale) private var displayScale
    let entry: NativeMediaEntry
    var landscape = false
    var showsProgress = true
    var isContinuing = false
    var captionSpacing: CGFloat = 9
    var homeCard = false

    static var homeSpacing: CGFloat {
        #if os(tvOS)
        44
        #else
        14
        #endif
    }

    static func homeWidth(_ landscape: Bool) -> CGFloat {
        #if os(tvOS)
        landscape ? NativeLayout.landscapeWidth : NativeLayout.posterWidth
        #else
        landscape ? 260 : 136
        #endif
    }

    static let tvCaptionSpacing: CGFloat = 30

    static func home(_ entry: NativeMediaEntry, landscape: Bool = false, continuing: Bool = false) -> some View {
        #if os(tvOS)
        let spacing = tvCaptionSpacing
        let compact = false
        #else
        let spacing: CGFloat = 6
        let compact = true
        #endif
        return NativeMediaCard(entry: entry, landscape: landscape, showsProgress: continuing,
                               isContinuing: continuing, captionSpacing: spacing, homeCard: compact)
            .frame(width: homeWidth(landscape))
    }

    var body: some View {
        let points = landscape ? NativeLayout.landscapeWidth : (homeCard ? NativeLayout.posterWidth : NativeLayout.gridMaximum)
        let width = ArtworkSize.card(points, scale: displayScale)
        let artwork = landscape && isContinuing
            ? entry.continuingArtwork(in: library, width: width)
            : (request: entry.artwork(in: library, landscape: landscape, width: width), cacheKey: "native|\(entry.id)|\(landscape)", fitsImage: false)
        #if os(tvOS)
        let fallbacks = landscape && isContinuing ? entry.continuingFallbacks(in: library, width: width, primary: artwork.request) : []
        #else
        let fallbacks: [URLRequest] = []
        #endif
        VStack(alignment: .leading, spacing: captionSpacing) {
            LucentRemoteArtwork(request: artwork.request, cacheKey: "\(artwork.cacheKey)|w\(width)",
                                maximumPixels: landscape ? width : width * 3 / 2, fitsImage: artwork.fitsImage, fallbackArtwork: fallbacks,
                                resumeArtworkKey: landscape && isContinuing && entry.isMovie && entry.catalog.id.hasPrefix("emby:") && !artwork.fitsImage ? artwork.cacheKey : nil)
                .aspectRatio(landscape ? 16.0 / 9 : 2.0 / 3, contentMode: .fit)
                .frame(width: isContinuing && !homeCard ? NativeLayout.landscapeWidth : nil,
                       height: isContinuing && !homeCard ? NativeLayout.landscapeWidth * 9 / 16 : nil)
                .overlay(alignment: .bottomTrailing) {
                    if !isContinuing, let rating = entry.rating, rating.isFinite, rating > 0 {
                        LucentRatingBadge(rating: rating).padding(.trailing, 4).padding(.bottom, landscape ? 44 : 4)
                    }
                }
                .overlay(alignment: .bottom) {
                    if landscape && showsProgress { LucentPlaybackProgressOverlay(position: entry.position, duration: entry.duration, progress: entry.progress, compact: homeCard) }
                }
                .clipShape(RoundedRectangle(cornerRadius: homeCard ? 14 : LucentUI.cardRadius))
                #if os(tvOS)
                .hoverEffect(.highlight)
                #endif
            if isContinuing, let item = entry.continuingItem {
                HomeContinuingCaption(item: item, cachedYear: entry.cachedYear(in: library))
            } else {
                LucentPosterCaption(title: entry.title, subtitle: showsProgress && landscape && !entry.isMovie ? nil : (entry.yearText ?? entry.cachedYear(in: library)), lines: 1)
            }
        }.contentShape(Rectangle())
        .contextMenu {
            if entry.local != nil || ["Movie", "Series", "Episode", "Video"].contains(entry.remote?.type ?? "") || entry.plex?.type == "movie" {
                Button("切换观看状态", systemImage: "checkmark.circle") {
                    guard let item = entry.open(in: library) else { return }
                    if item.watched { library.markUnwatched(id: item.id) } else { library.markWatched(id: item.id) }
                }
                Button("切换收藏状态", systemImage: "heart") {
                    if let item = entry.open(in: library) { library.toggleFavorite(id: item.id) }
                }
                if entry.isMovie || entry.local != nil {
                    Button("下载", systemImage: "arrow.down.circle") {
                        guard let item = entry.open(in: library) else { return }
                        Task { await library.download(id: item.id) }
                    }
                }
            }
        }
    }
}

struct NativeShelf: Identifiable, Hashable, Sendable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    let id: String
    let title: String
    let entries: [NativeMediaEntry]
    var landscape = false
    var parentID: String? = nil
}

/// One loader for macOS/tvOS, with cancellation and an account-specific, one-day snapshot.
@MainActor final class NativeHomeModel: ObservableObject {
    @Published var shelves: [NativeShelf] = []
    @Published var localShelves: [NativeShelf] = []
    @Published var localProfileID: UUID?
    @Published var loading = false
    @Published var error: String?
    @Published var shelfErrors: [String: String] = [:]
    private struct Snapshot { let date: Date; let shelves: [NativeShelf]; let errors: [String: String]; let rootError: String? }
    private var snapshots: [String: Snapshot] = [:]
    private let startupCache: HomeStartupCache
    init(startupCache: HomeStartupCache = .shared) { self.startupCache = startupCache }
    private var heroArtworks: [String: TMDBService.DetailArtwork] = [:]
    func cachedHeroArtwork(_ key: String) -> TMDBService.DetailArtwork? { heroArtworks[key] }
    func storeHeroArtwork(_ value: TMDBService.DetailArtwork, for key: String) {
        if heroArtworks.count >= 64, let old = heroArtworks.keys.first { heroArtworks[old] = nil }
        heroArtworks[key] = value
    }
    @Published private(set) var localHeroes: [NativeMediaEntry] = []
    private var localHeroContext = ""
    private var localHeroDate = Date.distantPast
    func clear() {
        generation = UUID(); displayedContext = nil; snapshots = [:]
        shelves = []; localShelves = []; localProfileID = nil; localHeroes = []
        loading = false; error = nil; shelfErrors = [:]
    }
    func updateLocalHeroes(_ candidates: [NativeMediaEntry], context: String) {
        let available = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let preserve = localHeroContext == context && Date().timeIntervalSince(localHeroDate) < 86_400
        let kept = preserve ? localHeroes.compactMap { available[$0.id] } : []
        localHeroes = kept + candidates.filter { candidate in !kept.contains { $0.id == candidate.id } }.shuffled().prefix(max(0, 8 - kept.count))
        if !preserve { localHeroDate = Date() }
        localHeroContext = context
    }
    static let homeShelfLimit = 24
    private enum RootResult: Sendable {
        case latest([JellyfinItem]), resume([JellyfinItem], Int), libraries([JellyfinItem]), failure(String?)
    }
    private var generation = UUID()
    private var displayedContext: String?

    private func startupContext(source: EmbySource, library: LibraryStore) -> String {
        HomeStartupCache.context(source: source, language: LocalizationPreferences.current.contentID + "|" + (library.activeProfile?.id.uuidString ?? "default"))
    }

    func isDisplaying(catalog: NativeCatalog, library: LibraryStore) -> Bool {
        displayedContext == contextKey(catalog, library)
    }
    private func contextKey(_ catalog: NativeCatalog, _ library: LibraryStore) -> String {
        let id = catalog.sourceID
        let connection: String
        if let source = library.embySources.first(where: { $0.id == id }) { connection = source.primaryAddress + "|" + source.userID }
        else if let source = library.jellyfinSources.first(where: { $0.id == id }) { connection = source.primaryAddress + "|" + source.userID }
        else if let source = library.plexSources.first(where: { $0.id == id }) { connection = source.primaryAddress }
        else { connection = "" }
        return catalog.id + "|" + connection + "|" + (library.activeProfile?.id.uuidString ?? "default") + "|" + LocalizationPreferences.current.contentID
    }
    func load(catalog: NativeCatalog, library: LibraryStore, force: Bool = false, rootOnly: Bool = false) async {
        let request = UUID(); generation = request
        error = nil; shelfErrors = [:]
        guard catalog.id != "library" else { displayedContext = nil; shelves = []; loading = false; return }
        let cacheKey = contextKey(catalog, library)
        loading = true
        defer { if generation == request { loading = false } }
        var restoredFromDisk = false
        if !force, !rootOnly, snapshots[cacheKey] == nil,
           let id = catalog.sourceID, let source = library.embySources.first(where: { $0.id == id }) {
            let context = startupContext(source: source, library: library)
            if let seed = await startupCache.read(id: id, context: context) {
                guard generation == request, !Task.isCancelled else { return }
                func entries(_ values: [MediaCard]) -> [NativeMediaEntry] {
                    values.map { .init(catalog: catalog, remote: $0.legacyPresentation, plex: nil, local: nil) }
                }
                let roots: [NativeShelf] = [
                    .init(id: "continue", title: "继续观看", entries: entries(seed.continuing.filter { homeResumeCandidate($0.legacyPresentation, sourceID: id, localItems: library.items) }), landscape: true),
                    .init(id: "latest", title: "最近入库", entries: entries(seed.latest)),
                    .init(id: "libraries", title: "我的媒体", entries: entries(seed.views), landscape: true)
                ]
                let categories = seed.shelves.map {
                    NativeShelf(id: $0.view.id, title: $0.view.name, entries: entries($0.items), parentID: $0.view.id)
                }
                snapshots[cacheKey] = .init(date: seed.savedAt, shelves: (roots + categories).filter { !$0.entries.isEmpty }, errors: [:], rootError: nil)
                for (key, artwork) in seed.artworks { heroArtworks[catalog.id + ":" + key + "|" + LocalizationPreferences.current.contentID] = artwork }
                restoredFromDisk = true
            }
            guard generation == request, !Task.isCancelled else { return }
        }
        let keepsExistingContent = displayedContext == cacheKey && !shelves.isEmpty
        displayedContext = cacheKey
        if !force, let saved = snapshots[cacheKey], Date().timeIntervalSince(saved.date) < 86_400 {
            shelves = saved.shelves; shelfErrors = saved.errors; error = saved.rootError
            if !restoredFromDisk && saved.rootError == nil && saved.errors.isEmpty && Date().timeIntervalSince(saved.date) < 60 { loading = false; return }
        } else if !keepsExistingContent { shelves = [] }
        let publishIncrementally = shelves.isEmpty
        do {
            var result: [NativeShelf] = []
            var resumeTotal = 0
            if let id = catalog.sourceID, let source = library.embySources.first(where: { $0.id == id }) {
                guard let token = try KeychainPasswordStore.embyToken(for: id), !token.isEmpty else { throw URLError(.userAuthenticationRequired) }
                var new: [JellyfinItem] = []
                var continuing: [JellyfinItem] = []
                var libraries: [JellyfinItem] = []
                var seenItems = Set<String>()
                var seenSeries = Set<String>()
                var resumeOffset = 0
                let pageSize = Self.homeShelfLimit * 2
                let loadResume: @Sendable (Int) async -> RootResult = { offset in
                    do {
                        let page = try await EmbyClient.resumePage(source: source, token: token,
                                                                   startIndex: offset, limit: pageSize)
                        return .resume(page.items, page.totalCount)
                    } catch { return .failure(Task.isCancelled ? nil : error.localizedDescription) }
                }
                await withTaskGroup(of: RootResult.self) { group in
                    group.addTask {
                        do { return .latest(try await EmbyClient.latest(source: source, token: token)) }
                        catch { return .failure(Task.isCancelled ? nil : error.localizedDescription) }
                    }
                    group.addTask { await loadResume(0) }
                    group.addTask {
                        do { return .libraries(try await EmbyClient.browse(source: source, token: token, parentID: nil).items) }
                        catch { return .failure(Task.isCancelled ? nil : error.localizedDescription) }
                    }
                    for await value in group {
                        guard generation == request, !Task.isCancelled else { group.cancelAll(); return }
                        switch value {
                        case .latest(let values): new = values
                        case .resume(let values, let total):
                            resumeTotal = total
                            let previousCount = seenItems.count
                            for value in values {
                                guard seenItems.insert(value.id).inserted,
                                      homeResumeCandidate(value, sourceID: id, localItems: library.items) else { continue }
                                if value.type == "Episode", let series = value.seriesId, !series.isEmpty,
                                   !seenSeries.insert(series).inserted { continue }
                                continuing.append(value)
                                if continuing.count == Self.homeShelfLimit { break }
                            }
                            // Emby counts individual episodes. Page by raw rows, even if every
                            // row in this page was filtered out. Stop if the server ignores StartIndex.
                            resumeOffset += values.count
                            if continuing.count < Self.homeShelfLimit, resumeOffset < total,
                               seenItems.count > previousCount {
                                group.addTask { [resumeOffset] in await loadResume(resumeOffset) }
                            }
                        case .libraries(let values): libraries = values
                        case .failure(let message): if let message { error = message }
                        }
                        result = [
                            .init(id: "continue", title: "继续观看", entries: continuing.map { .init(catalog: catalog, remote: $0, plex: nil, local: nil) }, landscape: true),
                            .init(id: "latest", title: "最近入库", entries: new.filter { $0.type != "Episode" }.map { .init(catalog: catalog, remote: $0, plex: nil, local: nil) }),
                            .init(id: "libraries", title: "我的媒体", entries: libraries.map { .init(catalog: catalog, remote: $0, plex: nil, local: nil) }, landscape: true)
                        ]
                        if publishIncrementally { shelves = result.filter { !$0.entries.isEmpty } }
                    }
                }
                try Task.checkCancellation()
                guard generation == request else { return }
                if rootOnly { shelves = result.filter { !$0.entries.isEmpty }; return }
                // Bound server concurrency and keep the server's library order.
                var pages: [String: [JellyfinItem]] = [:]
                let roots = result.filter { !$0.entries.isEmpty }
                if publishIncrementally {
                    shelves = roots + libraries.map { .init(id: $0.id, title: $0.name, entries: [], parentID: $0.id) }
                }
                for start in stride(from: 0, to: libraries.count, by: 4) {
                    let batch = Array(libraries[start..<min(start + 4, libraries.count)])
                    let values = await withTaskGroup(of: (String, [JellyfinItem], String?).self) { group in
                        for view in batch {
                            group.addTask {
                                do {
                                    let page = try await EmbyClient.featured(source: source, token: token, parentID: view.id, itemTypes: EmbyClient.featuredItemTypes(for: view))
                                    return (view.id, page.items, nil)
                                } catch { return (view.id, [], Task.isCancelled ? nil : error.localizedDescription) }
                            }
                        }
                        var values: [String: [JellyfinItem]] = [:]
                        for await (key, entries, message) in group {
                            values[key] = entries
                            if generation == request, let message { shelfErrors[key] = message }
                        }
                        return values
                    }
                    pages.merge(values) { _, new in new }
                    try Task.checkCancellation()
                    guard generation == request else { return }
                    if publishIncrementally {
                        shelves = roots + libraries.map { view in
                            .init(id: view.id, title: view.name,
                                entries: (pages[view.id] ?? []).map { .init(catalog: catalog, remote: $0, plex: nil, local: nil) }, parentID: view.id)
                        }
                    }
                }
                result += libraries.map { view in .init(id: view.id, title: view.name, entries: (pages[view.id] ?? []).map { .init(catalog: catalog, remote: $0, plex: nil, local: nil) }, parentID: view.id) }
                if force {
                    do { try await library.synchronizeServerHome(sourceID: id, emby: true, displayedItems: result.flatMap { $0.entries.compactMap(\.remote) }) }
                    catch { if !Task.isCancelled { self.error = error.localizedDescription } }
                }
            } else if let id = catalog.sourceID, let source = library.jellyfinSources.first(where: { $0.id == id }) {
                guard let token = try KeychainPasswordStore.jellyfinToken(for: id), !token.isEmpty else { throw URLError(.userAuthenticationRequired) }
                let items = try await JellyfinClient.browsePage(source: source, token: token, start: 0)
                if force { try await library.synchronizeServerHome(sourceID: id, emby: false, displayedItems: items) }
                result = [.init(id: "latest", title: "最近入库", entries: items.filter { $0.type != "Episode" }.map { .init(catalog: catalog, remote: $0, plex: nil, local: nil) })]
            } else if let id = catalog.sourceID, let source = library.plexSources.first(where: { $0.id == id }) {
                guard let token = try KeychainPasswordStore.plexToken(for: id), !token.isEmpty else { throw URLError(.userAuthenticationRequired) }
                let requestedAt = Date()
                let items = try await PlexClient.catalogPage(source: source, token: token, start: 0)
                library.synchronizePlexHome(sourceID: id, displayedItems: items, requestedAt: requestedAt)
                result = [.init(id: "latest", title: "最近入库", entries: items.filter { $0.type != "episode" }.map { .init(catalog: catalog, remote: nil, plex: $0, local: nil) })]
            }
            try Task.checkCancellation()
            guard generation == request else { return }
            shelves = result.filter { !$0.entries.isEmpty || shelfErrors[$0.id] != nil }
            let active = Set(NativeCatalog.all(in: library).map(\.id))
            snapshots = snapshots.filter { key, value in Date().timeIntervalSince(value.date) < 86_400 && active.contains(String(key.split(separator: "|").first ?? "")) }
            if snapshots.count >= 8, let oldest = snapshots.min(by: { $0.value.date < $1.value.date })?.key { snapshots[oldest] = nil }
            snapshots[cacheKey] = .init(date: Date(), shelves: shelves, errors: shelfErrors, rootError: error)
            if !rootOnly, error == nil, let id = catalog.sourceID,
               let source = library.embySources.first(where: { $0.id == id }) {
                func cards(_ entries: [NativeMediaEntry]) -> [MediaCard] { entries.compactMap { $0.remote.map(MediaCard.init(server:)) } }
                let context = startupContext(source: source, library: library)
                let views = shelves.first { $0.id == "libraries" }.map { cards($0.entries) } ?? []
                let latest = shelves.first { $0.id == "latest" }.map { cards($0.entries) } ?? []
                let continuing = shelves.first { $0.id == "continue" }.map { cards($0.entries) } ?? []
                let categories: [HomeStartupSnapshot.Shelf] = views.map { view in
                    .init(view: view, items: shelves.first { $0.id == view.id }.map { cards($0.entries) } ?? [])
                }
                let artwork = await startupCache.read(id: id, context: context)?.artworks ?? [:]
                guard generation == request, !Task.isCancelled else { return }
                await startupCache.write(id: id, value: .init(version: 1, context: context, savedAt: Date(),
                    views: views, latest: latest, continuing: continuing, continuingTotal: max(continuing.count, resumeTotal),
                    shelves: categories, artworks: artwork, selectedHeroID: nil))
            }
        } catch is CancellationError { return }
        catch { if generation == request && !Task.isCancelled { self.error = error.localizedDescription } }
        if generation == request { loading = false }
    }
}

#if os(tvOS)
extension NativeHomeModel {
    func topShelfRoute(for poster: RecentTopShelf.Poster, catalogID: String, library: LibraryStore) async -> NativeEntryRoute? {
        let prefix = catalogID + ":"
        guard poster.id.hasPrefix(prefix) else { return nil }
        let itemID = String(poster.id.dropFirst(prefix.count))
        if catalogID == "library" {
            guard let id = UUID(uuidString: itemID),
                  library.visibleItems.contains(where: { $0.id == id && $0.missingSince == nil }) else { return nil }
            return .detail(id)
        }
        guard let catalog = NativeCatalog.all(in: library).first(where: { $0.id == catalogID }),
              let sourceID = catalog.sourceID,
              let source = library.embySources.first(where: { $0.id == sourceID }),
              let token = try? KeychainPasswordStore.embyToken(for: sourceID) else { return nil }
        if isDisplaying(catalog: catalog, library: library),
           let entry = shelves.first(where: { $0.id == "continue" })?.entries.first(where: { $0.id == poster.id }) {
            return entry.destination(in: library)
        }
        let profileID = library.activeProfile?.id
        guard let remote = try? await ServerDetailClient.item(baseAddress: source.baseAddress, userID: source.userID, itemID: itemID, token: token),
              library.activeProfile?.id == profileID,
              library.embySources.contains(where: { $0.id == sourceID && $0.baseAddress == source.baseAddress && $0.userID == source.userID }) else { return nil }
        return .detail(library.openEmbyItem(sourceID: sourceID, remote: remote).id)
    }

    func publishTopShelf(catalogID: String, entries: [NativeMediaEntry]?, library: LibraryStore) async {
        guard !Task.isCancelled, let directory = RecentTopShelf.directory else { return }
        let profileID = library.activeProfile?.id
        var previous = RecentTopShelf.read(from: directory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let snapshot = previous, snapshot.profileID != profileID || snapshot.catalogID != catalogID {
                let empty = RecentTopShelf(catalogID: catalogID, profileID: profileID, posters: [])
                try empty.write(to: directory)
                TVTopShelfContentProvider.topShelfContentDidChange()
                previous = empty
            }
            guard let entries else { return }
            var posters: [RecentTopShelf.Poster] = []
            for entry in entries {
                guard !Task.isCancelled, library.activeProfile?.id == profileID else { return }
                if let poster = await topShelfPoster(for: entry, directory: directory, profileID: profileID, library: library) {
                    posters.append(poster)
                    // Make the first poster available even if tvOS suspends the app mid-batch.
                    if posters.count == 1, previous?.posters.isEmpty != false {
                        guard !Task.isCancelled, library.activeProfile?.id == profileID else { return }
                        let first = RecentTopShelf(catalogID: catalogID, profileID: profileID, posters: posters)
                        try first.write(to: directory)
                        previous = first
                        TVTopShelfContentProvider.topShelfContentDidChange()
                    }
                } else if let cached = previous?.posters.first(where: {
                    $0.id == entry.id && !$0.filename.hasPrefix("captioned-") && !$0.filename.hasPrefix("wide-compact-")
                }),
                          FileManager.default.fileExists(atPath: directory.appendingPathComponent(cached.filename).path) {
                    posters.append(.init(id: entry.id, title: topShelfTitle(for: entry, library: library), filename: cached.filename))
                }
            }
            guard !Task.isCancelled, library.activeProfile?.id == profileID else { return }
            let snapshot = RecentTopShelf(catalogID: catalogID, profileID: profileID, posters: posters)
            if snapshot != previous {
                try snapshot.write(to: directory)
                TVTopShelfContentProvider.topShelfContentDidChange()
            }
            let retained = Set(posters.map(\.filename))
            for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                where ["jpg", "png"].contains(file.pathExtension) && !retained.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        } catch {
            NSLog("Top Shelf snapshot write failed (%ld)", (error as NSError).code)
        }
    }

    private func topShelfTitle(for entry: NativeMediaEntry, library: LibraryStore) -> String {
        let card = entry.continuingItem
        let title = card?.seriesName ?? entry.plex?.grandparentTitle ?? card?.name ?? entry.title
        if card?.kind == "Episode" || entry.plex?.type == "episode" {
            var parts = [title]
            if let season = card?.season ?? entry.plex?.parentIndex, season >= 0 {
                parts.append(MediaIdentity.seasonTitle(season))
            }
            let name = (card?.name ?? entry.title).split(whereSeparator: { $0.isNewline }).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty && name != title {
                parts.append(name)
            } else if let episode = card?.episode ?? entry.plex?.index, episode > 0 {
                parts.append(String(localized: "第 \(episode) 集"))
            }
            return parts.joined(separator: " ")
        }
        let subtitle = card.flatMap { HomeContinuingCaption.subtitle(for: $0, cachedYear: entry.cachedYear(in: library)) }
            ?? entry.yearText ?? "继续观看".lucentLocalized
        return title + "\n" + subtitle
    }

    private func topShelfPoster(for entry: NativeMediaEntry, directory: URL, profileID: UUID?, library: LibraryStore) async -> RecentTopShelf.Poster? {
        let artwork = entry.continuingArtwork(in: library)
        guard var request = artwork.request, let url = request.url else { return nil }
        request.timeoutInterval = 8
        let imageRequest = request
        let key = "\(profileID?.uuidString ?? "default")|\(artwork.cacheKey)|\(url.absoluteString)|\(artwork.fitsImage)"
        let filename = "wide-" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".jpg"
        let destination = directory.appendingPathComponent(filename)
        do {
            if !FileManager.default.fileExists(atPath: destination.path) {
                let data: Data
                if url.isFileURL {
                    data = try Data(contentsOf: url)
                } else {
                    data = try await LocalMediaCache.shared.imageData(key: artwork.cacheKey) {
                        let (data, response) = try await TMDBRoutes.shared.data(for: imageRequest)
                        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                            throw URLError(.badServerResponse)
                        }
                        return data
                    }
                }
                try Task.checkCancellation()
                guard let image = await ArtworkImageDecoder.image(data: data, key: artwork.cacheKey, maximumPixelSize: 1280) else { return nil }
                try Task.checkCancellation()
                let size = CGSize(width: 1280, height: 720)
                let ratio = artwork.fitsImage
                    ? min(size.width / image.size.width, size.height / image.size.height)
                    : max(size.width / image.size.width, size.height / image.size.height)
                let width = image.size.width * ratio
                let height = image.size.height * ratio
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                format.opaque = true
                let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.87) { context in
                    UIColor.black.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                    image.draw(in: CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2,
                                          width: width, height: height))
                }
                try jpeg.write(to: destination, options: .atomic)
            }
            return .init(id: entry.id, title: topShelfTitle(for: entry, library: library), filename: filename)
        } catch {
            return nil
        }
    }
}
#endif

struct NativeHomeView: View {
    @Environment(\.displayScale) private var artworkScale
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("lucent.home.selectedCatalog") private var selection = "auto"
    @AppStorage("lucent.library.displayName") private var libraryDisplayName = ""
    @ObservedObject var model: NativeHomeModel
    #if os(tvOS)
    @Binding var topShelfSelection: NativeEntryRoute?
    #endif
    @State private var selected: NativeEntryRoute?
    @SceneStorage("lucent.home.nativeHeroIndex") private var heroIndex = 0
    @State private var allShelf: NativeShelf?
    @State private var localOverviewShelves: [NativeShelf] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.contentLocalizationID) private var contentLocalizationID
    @State private var heroArtwork: TMDBService.DetailArtwork?
    #if os(macOS)
    @Environment(\.colorScheme) private var macColorScheme
    @State private var macViewportHeight: CGFloat = 740
    @State private var macTitleScheme: ColorScheme?
    @State private var macHeroImage: NSImage?
    #endif
    #if os(tvOS)
    @Environment(\.focusTelevisionHomeTab) private var focusTelevisionHomeTab
    @Environment(\.televisionHomeScrollPosition) private var televisionHomeScrollPosition
    @FocusState private var heroFocused: Bool
    @State private var topNavigationInset: CGFloat = 0
    @State private var loadedLocalProfile: String?
    private var localProfileKey: String { library.activeProfile?.id.uuidString ?? "default" }
    private var isHomeLoading: Bool {
        if catalog.id == "library" {
            return loadedLocalProfile != localProfileKey && !library.localLibraryItems.isEmpty
        }
        return !model.isDisplaying(catalog: catalog, library: library) || model.loading
    }

    @State private var heroLogo: (id: String, request: URLRequest)?
    @State private var heroArtworkContext: String?
    @State private var detailArtworkSeed: (id: UUID, value: TVHomeArtworkSeed)?
    @State private var pinnedHomeArtwork: (id: String, image: LucentPlatformImage)?
    #endif
    private var currentHeroIndex: Int { min(max(0, heroIndex), max(0, heroes.count - 1)) }
    #if os(macOS)
    private var aggregateHomeEmpty: Bool {
        !library.aggregateLibraryConfigured
    }
    #endif
    let showSources: () -> Void
    private var catalogs: [NativeCatalog] {
        let displayName = libraryDisplayName.isEmpty ? "我的媒体库" : libraryDisplayName
        return NativeCatalog.all(in: library).map { catalog in
            catalog.id == "library" ? NativeCatalog(id: catalog.id, name: displayName, asset: catalog.asset) : catalog
        }
    }
    private var catalog: NativeCatalog {
        let catalogID = library.resolvedHomeCatalogID(selection)
        return catalogs.first { $0.id == catalogID } ?? catalogs[0]
    }
    private var localShelves: [NativeShelf] {
        model.localProfileID == library.activeProfile?.id ? model.localShelves : []
    }
    @State private var localRebuild = UUID()
    private func rebuildLocalShelves() async {
        guard catalog.id == "library" else { return }
        let visible = Set(library.visibleItems.map(\.id))
        let files = library.localLibraryItems.filter { $0.missingSince == nil && visible.contains($0.id) }
        let context = catalog
        let profileID = library.activeProfile?.id
        let values = await Task.detached(priority: .utility) {
            let cards = LocalCatalogIndex(files: files).cards
            let shelves: [NativeShelf] = ([LocalCatalogCollection.continueWatching] + LocalCatalogCollection.homeCategories).compactMap { category -> NativeShelf? in
                let values = category.items(cards: cards, files: files)
                return values.isEmpty ? nil : .init(id: category.rawValue, title: category.title,
                    entries: values.map { .init(catalog: context, remote: nil, plex: nil, local: $0) }, landscape: category == .continueWatching)
            }
            let overview: [NativeShelf] = LocalCatalogCollection.homeCategories.compactMap { collection in
                let values = collection.items(cards: cards, files: files)
                guard let first = values.first(where: { $0.metadata?.backdropPath?.isEmpty == false }) ?? values.first else { return nil }
                return .init(id: collection.rawValue, title: collection.title,
                    entries: [first].map { .init(catalog: context, remote: nil, plex: nil, local: $0) })
            }
            let latest = LocalCatalogCollection.all.items(cards: cards, files: files)
            let heroes: [NativeMediaEntry] = latest.map { .init(catalog: context, remote: nil, plex: nil, local: $0) }
            return (shelves, heroes, overview)
        }.value
        guard !Task.isCancelled, catalog.id == context.id, library.activeProfile?.id == profileID else { return }
        model.localShelves = values.0; model.localProfileID = profileID
        localOverviewShelves = values.2
        model.updateLocalHeroes(values.1,
            context: (profileID?.uuidString ?? "default") + "|" + LocalizationPreferences.current.contentID)
        #if os(tvOS)
        loadedLocalProfile = localProfileKey
        #endif
    }
    private var shelves: [NativeShelf] {
        if catalog.id == "library" { return localShelves }
        guard model.isDisplaying(catalog: catalog, library: library) else { return [] }
        return model.shelves
    }
    #if os(tvOS)
    private var topShelfEntries: [NativeMediaEntry]? {
        if catalog.id == "library" {
            guard loadedLocalProfile == localProfileKey || library.localLibraryItems.isEmpty else { return nil }
        } else {
            guard model.isDisplaying(catalog: catalog, library: library),
                  !model.loading || shelves.contains(where: { $0.id == "continue" }) else { return nil }
            if model.error != nil, !shelves.contains(where: { $0.id == "continue" }) { return nil }
        }
        let shelfID = catalog.id == "library" ? LocalCatalogCollection.continueWatching.rawValue : "continue"
        return Array(shelves.first { $0.id == shelfID }?.entries.prefix(Self.homeShelfLimit) ?? [])
    }
    #endif
    private static let homeShelfLimit = NativeHomeModel.homeShelfLimit
    private var visibleShelves: [NativeShelf] {
        #if os(macOS)
        return shelves.filter { $0.id == "continue" } + shelves.filter { $0.id == "libraries" }
            + shelves.filter { !["continue", "libraries", "latest"].contains($0.id) }
        #else
        return shelves.filter { $0.id != "latest" }
        #endif
    }
    private var heroes: [NativeMediaEntry] {
        if catalog.id == "library" {
            return model.localProfileID == library.activeProfile?.id ? model.localHeroes : []
        }
        return Array((shelves.first(where: { $0.id == "latest" })?.entries ?? []).prefix(8))
    }
    private func homeError(_ error: String) -> some View {
        LucentStateView(title: "读取失败", symbol: "wifi.exclamationmark", message: error, actionTitle: "重试") { refresh() }
    }

    #if os(macOS)
    private var showsFullPageError: Bool {
        heroes.isEmpty && shelves.isEmpty && catalog.id != "library" && model.error != nil
    }
    #endif

    private var homeEmptyState: some View {
        LucentStateView(title: catalog.id == "library" ? "空空如也" : "暂无影片", symbol: "film",
            actionTitle: "添加片源") {
            if catalog.id == "library" { UserDefaults.standard.set(0, forKey: "lucent.sources.selectedKind") }
            showSources()
        }
    }

    @ViewBuilder private var homeScroll: some View {
        #if os(macOS)
        if showsFullPageError, let error = model.error {
            homeError(error).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            homeScroller.overlay {
                if heroes.isEmpty && !showsHomeLoading && model.error == nil && shelves.isEmpty
                    && (catalog.id != "library" || localOverviewShelves.isEmpty) {
                    homeEmptyState
                }
            }
        }
        #else
        homeScroller
        #endif
    }

    private var homeScroller: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                #if os(tvOS)
                if !heroes.isEmpty { hero }
                else if isHomeLoading { homeHeroSkeleton }
                #else
                if !heroes.isEmpty { hero }
                #endif
                homeSections
            }
            .padding(.bottom, contentInset)
        }
        #if os(tvOS)
        .background { televisionHomeBackground }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            let offset = max(0, geometry.contentOffset.y + geometry.contentInsets.top)
            // Past the first viewport both the hero mask and top actions are offscreen.
            return min(offset, geometry.containerSize.height).rounded()
        } action: { _, offset in
            televisionHomeScrollPosition?.offset = offset
        }
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .scrollClipDisabled()
        .lucentHideTopScrollEdge()
        .toolbar(.hidden, for: .navigationBar)
        .toolbarBackground(.hidden, for: .tabBar)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: {
            topNavigationInset = $0
        }
        .ignoresSafeArea(edges: [.leading, .trailing])
        #else
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            macViewportHeight = height
        }
        .scrollIndicators(.hidden)
        .ignoresSafeArea(.container, edges: heroes.isEmpty ? [] : .top)
        .background { MacDetailArtworkBackground(image: heroes.isEmpty ? nil : macHeroImage) }
        .toolbarBackgroundVisibility(heroes.isEmpty ? .automatic : .hidden, for: .windowToolbar)
        .navigationTitle(heroes.isEmpty ? catalog.name : "")
        .toolbar { if selected == nil && allShelf == nil { macHomeToolbar } }
        #endif
    }


    #if os(macOS)
    private var macHomeTitle: some View {
        Text(catalog.name)
            .font(.headline)
            .foregroundStyle(.primary)
            .environment(\.colorScheme, macTitleScheme ?? macColorScheme)
            .padding(.leading, 8)
            .accessibilityAddTraits(.isHeader)
    }

    @ToolbarContentBuilder private var macHomeToolbar: some ToolbarContent {
        if !heroes.isEmpty {
            if #available(macOS 26, *) {
                ToolbarItem(placement: .navigation) {
                    macHomeTitle
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) {
                    macHomeTitle
                }
            }
        }
        if catalogs.count > 1 || !aggregateHomeEmpty {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink { LucentFavoritesView().environmentObject(library) } label: {
                    Image(systemName: "heart").accessibilityLabel("收藏")
                }.labelStyle(.iconOnly)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("首页片源", selection: Binding(
                        get: { catalog.id },
                        set: { selection = $0 }
                    )) {
                        ForEach(catalogs) { value in
                            Label {
                                Text(value.name)
                            } icon: {
                                if let asset = value.asset, let icon = NativeServerKind.macMenuIcon(asset: asset) {
                                    Image(nsImage: icon)
                                } else {
                                    Image(systemName: LucentUI.aggregateLibrarySymbol)
                                }
                            }
                            .labelStyle(.titleAndIcon)
                            .tag(value.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if catalog.id != "library" {
                        Divider()
                        HomeLineMenu(catalogID: catalog.id)
                        Button("刷新首页", systemImage: "arrow.clockwise") { refresh() }
                            .labelStyle(.titleAndIcon)
                    }
                } label: {
                    Group {
                        let icon = catalog.asset.flatMap { NativeServerKind.macMenuIcon(asset: $0) }
                        let image = icon.map { Image(nsImage: $0) }
                            ?? Image(systemName: LucentUI.aggregateLibrarySymbol)
                        image.resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                    }
                }
                .accessibilityLabel("首页片源：\(catalog.name)")
            }
        }
    }
    #endif

    var body: some View {
        Group {
            #if os(macOS)
            if catalog.id == "library" && aggregateHomeEmpty {
                VStack(spacing: 16) {
                    Text("暂无内容").font(.title3.weight(.semibold))
                    Button(action: showSources) {
                        HStack(spacing: 6) {
                            Text("前往添加片源")
                            Image(systemName: "chevron.right").imageScale(.small)
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LucentUI.page)
                    .lucentPageTitle(catalog.name)
                    .toolbar { if selected == nil && allShelf == nil { macHomeToolbar } }
            } else {
                homeScroll
            }
            #else
            homeScroll
            #endif
        }
        .task(id: "\(catalog.id)|\(localRebuild)|\(library.activeProfile?.id.uuidString ?? "default")|\(contentLocalizationID)") { await rebuildLocalShelves() }
        .onReceive(library.$catalogStructureRevision.debounce(for: .milliseconds(250), scheduler: RunLoop.main)) { _ in localRebuild = UUID() }
        .onReceive(library.$items.debounce(for: .milliseconds(250), scheduler: RunLoop.main)) { _ in localRebuild = UUID() }
        .onChange(of: library.activeServerAddress(catalog.sourceID)) { _, _ in
            guard catalog.sourceID != nil, model.isDisplaying(catalog: catalog, library: library),
                  model.loading || model.error != nil || !model.shelfErrors.isEmpty else { return }
            let current = catalog
            Task { await model.load(catalog: current, library: library, force: true) }
        }
        .task(id: catalog.id + "|" + (library.activeProfile?.id.uuidString ?? "default") + "|" + contentLocalizationID) { await model.load(catalog: catalog, library: library) }
        #if os(tvOS)
        .task(id: [catalog.id, localProfileKey, contentLocalizationID, String(topShelfEntries != nil)] + (topShelfEntries ?? []).map(\.id)) {
            await model.publishTopShelf(catalogID: catalog.id, entries: topShelfEntries, library: library)
        }
        #endif
        .lucentMediaDestination(item: $selected) { route in
            NativeEntryPage(route: route, onBack: { selected = nil }).environmentObject(library)
                #if os(tvOS)
                .environment(\.tvHomeArtworkSeed, homeArtworkSeed(for: route))
                #endif
        }
        #if os(tvOS)
        .navigationDestination(item: $topShelfSelection) { NativeEntryPage(route: $0).environmentObject(library) }
        #endif
        .lucentMediaDestination(item: $allShelf) { shelf in
            if let context = shelf.entries.first?.catalog,
               let id = context.sourceID, let source = library.embySources.first(where: { $0.id == id }),
               shelf.parentID != nil || shelf.id == "libraries" {
                EmbyBrowserView(source: source, parentID: shelf.parentID, title: shelf.title, embedded: true)
                    .environmentObject(library)
            } else if let context = shelf.entries.first?.catalog, context.id != "library", !["continue", "favorites"].contains(shelf.id) {
                NativeServerBrowser(catalog: context, parentID: shelf.parentID, title: shelf.title).environmentObject(library)
            } else if let collection = LocalCatalogCollection(rawValue: shelf.id) {
                LocalCatalogCollectionView(collection: collection, detailPresented: .constant(false)).environmentObject(library)
            } else { NativeShelfGrid(shelf: shelf).environmentObject(library) }
        }
    }
    private var showsHomeLoading: Bool {
        #if os(tvOS)
        isHomeLoading
        #else
        model.loading
        #endif
    }

    #if os(tvOS)
    private var homeHeroSkeleton: some View {
        VStack(alignment: .leading, spacing: 20) {
            DetailSkeletonBlock().frame(width: 430, height: 126)
            DetailSkeletonBlock().frame(width: 144, height: 24)
            DetailSkeletonBlock().frame(width: 570, height: 22)
            DetailSkeletonBlock().frame(width: 420, height: 22)
        }
        .padding(.horizontal, contentInset)
        .padding(.bottom, 54)
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerRelativeFrame(.vertical, alignment: .bottomLeading) { height, _ in height * 0.89 }
        .background {
            GeometryReader { geometry in
                DetailSkeletonBlock(cornerRadius: 0)
                    .frame(height: geometry.size.height + topNavigationInset)
                    .mask { HeroArtworkFade(start: UnitPoint(x: 0.5, y: 0.56)) }
                    .offset(y: -topNavigationInset)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func shelfSkeleton(landscape: Bool) -> some View {
        let width = NativeMediaCard.homeWidth(landscape)
        return HStack(spacing: NativeMediaCard.homeSpacing) {
            ForEach(0..<4) { _ in
                VStack(alignment: .leading, spacing: NativeMediaCard.tvCaptionSpacing) {
                    DetailSkeletonBlock(cornerRadius: LucentUI.cardRadius)
                        .frame(width: width, height: landscape ? width * 9 / 16 : width * 1.5)
                    DetailSkeletonBlock().frame(width: width * 0.65, height: 20)
                    DetailSkeletonBlock().frame(width: width * 0.33, height: 15)
                }
            }
        }
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
    #endif

    private var homeSections: some View {
        LazyVStack(alignment: .leading, spacing: 30) {
            #if os(tvOS)
            if isHomeLoading && visibleShelves.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    DetailSkeletonBlock().frame(width: 136, height: 24)
                        .frame(height: 44)
                    shelfSkeleton(landscape: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在读取内容")
            }
            #endif
            if let error = model.error {
                #if os(macOS)
                if !showsFullPageError { homeError(error).frame(maxWidth: .infinity) }
                #else
                homeError(error)
                #endif
            }
            if !showsHomeLoading && model.error == nil && shelves.isEmpty {
                #if os(macOS)
                if !heroes.isEmpty || (catalog.id == "library" && !localOverviewShelves.isEmpty) {
                    homeEmptyState.frame(maxWidth: .infinity, minHeight: 400)
                }
                #else
                homeEmptyState.frame(maxWidth: .infinity, minHeight: 400)
                #endif
            }
            if catalog.id == "library" {
                if let resume = visibleShelves.first(where: { $0.id == LocalCatalogCollection.continueWatching.rawValue }) {
                    homeShelf(resume)
                }
                localMediaShortcut
                ForEach(visibleShelves.filter { $0.id != LocalCatalogCollection.continueWatching.rawValue }) { shelf in
                    homeShelf(shelf)
                }
            } else {
                ForEach(visibleShelves.filter { !$0.entries.isEmpty || model.shelfErrors[$0.id] != nil || showsHomeLoading }) { shelf in
                    homeShelf(shelf)
                }
            }
        }
        .padding(.horizontal, contentInset)
    }

    private func homeShelf(_ shelf: NativeShelf) -> some View {
        #if os(macOS)
        macShelf(shelf)
        #else
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button { allShelf = shelf } label: {
                    TelevisionHomeSectionLabel(title: shelf.title)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let message = model.shelfErrors[shelf.id] {
                LucentStateView(title: "读取失败", message: message, actionTitle: "重试") { refresh() }
            } else if shelf.entries.isEmpty && model.loading {
                shelfSkeleton(landscape: shelf.landscape)
            }
            if !shelf.entries.isEmpty {
                TelevisionHomeCardRow(entries: Array(shelf.entries.prefix(Self.homeShelfLimit))) { entry in
                    homeShelfCard(entry, shelf: shelf)
                } onSelect: { entry in
                    selected = entry.destination(in: library)
                }
            }
        }
        #endif
    }

    #if os(macOS)
    private func macShelf(_ shelf: NativeShelf) -> some View {
        macHomeSection(title: shelf.title, showAll: shelf.entries.isEmpty ? nil : { allShelf = shelf }) {
            if let message = model.shelfErrors[shelf.id] {
                LucentStateView(title: "读取失败", message: message, actionTitle: "重试") { refresh() }
                    .frame(maxWidth: .infinity)
            }
            if !shelf.entries.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: NativeMediaCard.homeSpacing) {
                        ForEach(shelf.entries.prefix(Self.homeShelfLimit)) { entry in
                            Button { selected = entry.destination(in: library) } label: {
                                homeShelfCard(entry, shelf: shelf)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }
    private func macHomeSection<Content: View>(title: String, showAll: (() -> Void)?,
                                               @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedStringKey(title))
                    .lucentDetailSectionHeading(.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let showAll {
                    Button(action: showAll) {
                        HStack(spacing: 4) {
                            Text("查看全部")
                            Image(systemName: "chevron.right").imageScale(.small)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            content()
        }
    }
    #endif

    @ViewBuilder private func homeShelfCard(_ entry: NativeMediaEntry, shelf: NativeShelf) -> some View {
        if shelf.id == "libraries" {
            mediaLibraryCard(entry, title: entry.title)
        } else {
            let continuing = shelf.id == "continue" || shelf.id == LocalCatalogCollection.continueWatching.rawValue
            NativeMediaCard.home(entry, landscape: shelf.landscape, continuing: continuing)
        }
    }

    #if os(tvOS)
    struct TelevisionHomeSectionLabel: View {
        let title: String
        var count: Int? = nil
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(title))
                if let count { Text(count.formatted()).monospacedDigit() }
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            .font(LucentUI.detailSectionTitleFont)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .background {
                if isFocused {
                    Color.clear
                        .modifier(LucentGlass(shape: Capsule()))
                        .padding(.horizontal, -12)
                }
            }
        }
    }
    #endif

    private func mediaLibraryCard(_ entry: NativeMediaEntry, title: String) -> some View {
        let width = mediaLibraryCardWidth
        let height = width * 9 / 16
        return VStack(alignment: .leading, spacing: mediaLibraryCaptionSpacing) {
            Group {
                if let item = entry.local {
                    LocalCatalogArtwork(item: item, landscape: true,
                                        backdropOnly: item.metadata?.backdropPath?.isEmpty == false)
                } else {
                    let pixels = ArtworkSize.card(width, scale: artworkScale)
                    LucentRemoteArtwork(request: entry.artwork(in: library, landscape: true, width: pixels),
                                        cacheKey: "native|\(entry.id)|true|w\(pixels)", maximumPixels: pixels)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            #if os(tvOS)
            .hoverEffect(.highlight)
            #endif
            LucentPosterCaption(title: title.lucentLocalized, lines: 1)
        }
        .frame(width: width, alignment: .leading)
    }

    private var mediaLibraryCaptionSpacing: CGFloat {
        #if os(tvOS)
        NativeMediaCard.tvCaptionSpacing
        #else
        6
        #endif
    }

    @ViewBuilder private var localMediaShortcut: some View {
        if model.localProfileID == library.activeProfile?.id, !localOverviewShelves.isEmpty {
            #if os(macOS)
            macHomeSection(title: "我的媒体", showAll: {
                allShelf = NativeShelf(id: LocalCatalogCollection.mediaLibraries.rawValue,
                                       title: "我的媒体", entries: [])
            }) {
                localMediaRow
            }
            #else
            VStack(alignment: .leading, spacing: 14) {
                NavigationLink {
                    LocalCatalogCollectionView(collection: .mediaLibraries, detailPresented: .constant(false))
                } label: {
                    TelevisionHomeSectionLabel(title: "我的媒体")
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                localMediaRow
            }
            #endif
        }
    }

    private var localMediaRow: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: NativeMediaCard.homeSpacing) {
                ForEach(localOverviewShelves) { collection in
                    Button { allShelf = collection } label: {
                        if let entry = collection.entries.first {
                            mediaLibraryCard(entry, title: collection.title)
                        }
                    }
                    #if os(tvOS)
                    .buttonStyle(.borderless)
                    .buttonBorderShape(.roundedRectangle)
                    #else
                    .buttonStyle(.plain)
                    #endif
                }
            }
            #if os(tvOS)
            .padding(.vertical, 20)
            #endif
        }
        #if os(tvOS)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .scrollClipDisabled()
        #endif
        .scrollIndicators(.hidden)
        .focusSection()
    }

    private var mediaLibraryCardWidth: CGFloat {
        #if os(macOS)
        232
        #else
        NativeMediaCard.homeWidth(true)
        #endif
    }

    private var contentInset: CGFloat {
        #if os(tvOS)
        NativeLayout.pageInset
        #else
        16
        #endif
    }
    private var hero: some View {
        #if os(macOS)
        MacHomeHero(index: $heroIndex, entries: heroes, model: model,
            height: max(360, macViewportHeight * 0.84), isVisible: selected == nil && allShelf == nil,
            open: { selected = $0.destination(in: library) }, theme: { id, image, scheme in
                guard heroes.indices.contains(currentHeroIndex), heroes[currentHeroIndex].id == id else { return }
                macTitleScheme = scheme
                macHeroImage = image
            })
        #else
        let entry = heroes[currentHeroIndex]
        return Group {
            #if os(tvOS)
            televisionHero(entry)
                .accessibilityHidden(true)
            #else
            VStack(alignment: .leading, spacing: 16) {
                DetailTitleArtwork(url: heroArtwork?.logoURL, title: heroArtwork?.localizedTitle ?? entry.title).frame(maxWidth: 420, alignment: .leading)
                if let rating = entry.rating { Label(rating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill").font(.caption).foregroundStyle(.yellow) }
                Text(entry.overview).font(.footnote).foregroundStyle(.white).lineLimit(3).frame(maxWidth: 720, alignment: .leading)
                HStack {
                    Button("查看详情", systemImage: "play.fill") { selected = entry.destination(in: library) }.buttonStyle(.borderedProminent)
                    Spacer()
                    Button("上一部", systemImage: "chevron.left") { heroIndex = (heroIndex + heroes.count - 1) % heroes.count }
                    Text("\(min(heroIndex, heroes.count - 1) + 1) / \(heroes.count)").foregroundStyle(.white).monospacedDigit()
                    Button("下一部", systemImage: "chevron.right") { heroIndex = (heroIndex + 1) % heroes.count }
                }
        }
            #endif
        }
        #if os(macOS)
        .padding(32)
        #endif
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(tvOS)
        .containerRelativeFrame(.vertical, alignment: .bottomLeading) { viewportHeight, _ in
            viewportHeight * 0.89
        }
        #else
        .frame(height: 440, alignment: .bottomLeading)
        #endif
        #if !os(tvOS)
        .background {
            GeometryReader { geometry in
                NativeHeroBackground(entry: entry)
                    .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    .overlay { LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .top, endPoint: .bottom) }
            }
        }
        #endif
        #if os(tvOS)
        .overlay {
            GeometryReader { geometry in
                // The section accepts focus from every column while the button stays under Home.
                heroFocusButton(entry)
                    .frame(width: geometry.size.width * 0.08, height: geometry.size.height)
                    .position(x: geometry.size.width * 0.37, y: geometry.size.height / 2)
            }
            .focusSection()
        }
        .overlay(alignment: .bottom) {
            if heroes.count > 1 {
                HStack(spacing: 8) {
                    ForEach(heroes.indices, id: \.self) { index in
                        Circle()
                            .fill(.white.opacity(index == currentHeroIndex ? 1 : 0.42))
                            .frame(width: 8, height: 8)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("第 \(currentHeroIndex + 1) 张，共 \(heroes.count) 张")
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.38), in: Capsule())
                    .padding(.bottom, 16)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .leading) {
            if heroFocused && heroes.count > 1 { carouselArrow("chevron.left").padding(.leading, contentInset) }
        }
        .overlay(alignment: .trailing) {
            if heroFocused && heroes.count > 1 { carouselArrow("chevron.right").padding(.trailing, contentInset) }
        }
        #else
        .clipShape(RoundedRectangle(cornerRadius: 24)).focusSection()
        #endif
            .transition(.opacity).animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: heroIndex)
            .task(id: "\(entry.id)|\(contentLocalizationID)") {
                heroArtwork = nil
                let token = KeychainPasswordStore.metadataToken
                let artwork = try? await TMDBService.homeArtwork(remote: entry.remote, metadata: entry.local?.metadata, cached: nil,
                    title: entry.title, television: entry.remote?.type == "Series" || entry.plex?.type == "show" || entry.local?.identity?.seriesName != nil,
                    language: TMDBService.deviceLanguage, token: token, displayWidthPixels: LucentDisplay.maximumArtworkPixels,
                    knownRating: entry.officialRating)
                guard !Task.isCancelled else { return }
                heroArtwork = artwork
                #if os(tvOS)
                heroArtworkContext = "\(entry.id)|\(contentLocalizationID)"
                #endif
            }
            #endif
    }
    #if os(tvOS)
    private var televisionHomeBackground: some View {
        GeometryReader { geometry in
            if heroes.indices.contains(currentHeroIndex) {
                let entry = heroes[currentHeroIndex]
                let height = geometry.size.height * 0.89 + topNavigationInset * 0.11
                TVPinnedDetailArtwork(image: pinnedHomeArtwork?.id == entry.id ? pinnedHomeArtwork?.image : nil,
                                      foregroundFadeHeight: height,
                                      artworkPosition: televisionHomeScrollPosition) {
                    let backdrop = entry.local?.metadata?.backdropPath.flatMap {
                        URL(string: "https://image.tmdb.org/t/p/w1280\($0)")
                    }
                    NativeHeroBackground(entry: entry, preferredURL: backdrop) { image in
                        guard heroes.indices.contains(currentHeroIndex), heroes[currentHeroIndex].id == entry.id else { return }
                        pinnedHomeArtwork = (entry.id, image)
                    }
                    .id(entry.id)
                    .frame(width: geometry.size.width, height: height)
                    .clipped()
                    .mask {
                        TVDetailArtworkFade(artworkHeight: height,
                                            artworkPosition: televisionHomeScrollPosition)
                    }
                }
            } else {
                LucentUI.page
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func homeArtworkSeed(for route: NativeEntryRoute) -> TVHomeArtworkSeed? {
        guard case .detail(let id) = route, detailArtworkSeed?.id == id else { return nil }
        return detailArtworkSeed?.value
    }

    private func heroFocusButton(_ entry: NativeMediaEntry) -> some View {
        Button {
            let route = entry.destination(in: library)
            detailArtworkSeed = nil
            if case .detail(let id) = route, entry.remote?.type != "Episode" {
                let artwork = heroArtworkContext == "\(entry.id)|\(contentLocalizationID)" ? heroArtwork : nil
                let image = pinnedHomeArtwork?.id == entry.id ? pinnedHomeArtwork?.image : nil
                let landscape = image.flatMap { $0.size.width > $0.size.height ? $0 : nil }
                detailArtworkSeed = (id, TVHomeArtworkSeed(localizationID: contentLocalizationID,
                                                            artwork: artwork, backdrop: landscape))
            }
            selected = route
        } label: {
            Color.clear.contentShape(Rectangle())
        }
        .buttonStyle(HeroArtworkButtonStyle())
        .focusEffectDisabled()
        .focused($heroFocused)
        .accessibilityLabel(heroArtwork?.localizedTitle ?? entry.title)
        .onMoveCommand { direction in
            guard heroFocused else { return }
            switch direction {
            case .up: focusTelevisionHomeTab()
            case .left where heroes.count > 1:
                heroIndex = (currentHeroIndex + heroes.count - 1) % heroes.count
            case .right where heroes.count > 1:
                heroIndex = (currentHeroIndex + 1) % heroes.count
            default: break
            }
        }
    }

    private func serverHeroLogo(_ entry: NativeMediaEntry) -> URLRequest? {
        guard let remote = entry.remote, let id = entry.catalog.sourceID,
              let address = library.activeServerAddress(id) else { return nil }
        let token: String?
        if library.embySources.contains(where: { $0.id == id }) {
            token = try? KeychainPasswordStore.embyToken(for: id)
        } else if library.jellyfinSources.contains(where: { $0.id == id }) {
            token = try? KeychainPasswordStore.jellyfinToken(for: id)
        } else { return nil }
        guard let token else { return nil }
        return ServerDetailClient.logoRequest(baseAddress: address, token: token,
            itemID: remote.type == "Episode" ? (remote.seriesId ?? remote.id) : remote.id)
    }

    private func televisionHero(_ entry: NativeMediaEntry) -> some View {
        let artwork = heroArtworkContext == "\(entry.id)|\(contentLocalizationID)" ? heroArtwork : nil
        let genres = entry.remote?.genres ?? entry.local?.metadata?.genres ?? []
        let type = genres.isEmpty
            ? (entry.isMovie ? "电影".lucentLocalized : "剧集".lucentLocalized)
            : genres.prefix(2).joined(separator: "、")

        return VStack(alignment: .leading, spacing: 20) {
            DetailTitleArtwork(
                url: artwork?.logoURL,
                title: artwork?.localizedTitle ?? entry.title,
                fallbackRequest: heroLogo?.id == entry.id ? heroLogo?.request : nil,
                sourceID: entry.catalog.sourceID, maximumWidth: 500, maximumHeight: 180
            )
            .id(entry.id)
            .task(id: "\(entry.id)|\(library.activeServerAddress(entry.catalog.sourceID) ?? "")") {
                heroLogo = serverHeroLogo(entry).map { (id: entry.id, request: $0) }
            }
            HStack(spacing: 18) {
                if let rating = entry.rating, rating > 0 {
                    HStack(spacing: 7) {
                        Image(systemName: "star.fill").foregroundStyle(.orange)
                        Text(rating.formatted(.number.precision(.fractionLength(1))))
                    }
                }
                if let year = entry.yearText { Text(year) }
                Text(type).lineLimit(1)
                ContentRatingBadge(rating: entry.officialRating ?? artwork?.officialRating)
            }
            .font(.system(size: 24, weight: .semibold))
            if !entry.overview.isEmpty {
                Text(entry.overview).font(.system(size: 27)).lineLimit(3).lineSpacing(5)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: 650, alignment: .leading)
        .padding(.horizontal, contentInset)
        .padding(.bottom, 54)
    }

    private struct HeroArtworkButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
        }
    }

    private func carouselArrow(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title3.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 64, height: 64)
            .background(.black.opacity(0.45), in: Circle())
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
    #endif

    private func refresh() {
        let currentCatalog = catalog
        if currentCatalog.id == "library" {
            library.refreshFolders()
        } else {
            Task { await model.load(catalog: currentCatalog, library: library, force: true) }
        }
    }
}

#if os(tvOS)
struct TelevisionHomeCardRow<Card: View>: View {
    let entries: [NativeMediaEntry]
    @ViewBuilder let card: (NativeMediaEntry) -> Card
    let onSelect: (NativeMediaEntry) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: NativeMediaCard.homeSpacing) {
                ForEach(entries) { entry in
                    Button { onSelect(entry) } label: { card(entry) }
                        .buttonStyle(.borderless)
                        .buttonBorderShape(.roundedRectangle)
                }
            }
            .padding(.vertical, 20)
        }
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .scrollClipDisabled()
        .scrollIndicators(.hidden)
        .focusSection()
    }
}
#endif

#if os(tvOS)
private struct TVWorksSorting: ViewModifier {
    let sort: Binding<WorksSort>?
    @State private var presented = false

    func body(content: Content) -> some View {
        if let sort {
            content
                .onPlayPauseCommand { presented = true }
                .alert("排序", isPresented: $presented) {
                    ForEach(sort.wrappedValue.options) { option in
                        let current = sort.wrappedValue
                        let direction = current.option == option && option != .random ? (current.ascending ? " ↑" : " ↓") : ""
                        Button(option.title.lucentLocalized + direction) { sort.wrappedValue.choose(option) }
                    }
                    Button("取消", role: .cancel) {}
                }
        } else {
            content
        }
    }
}
#endif

struct NativeShelfGrid: View {
    @EnvironmentObject private var library: LibraryStore
    let shelf: NativeShelf
    var worksSort: Binding<WorksSort>? = nil
    @State private var selected: NativeEntryRoute?
    var body: some View {
        #if os(macOS)
        ScrollView {
            LazyVGrid(columns: MacLibraryGrid.columns(landscape: shelf.landscape),
                      alignment: .leading, spacing: 22) {
                ForEach(shelf.entries) { entry in
                    NavigationLink { MacDeferredEntryPage(entry: entry) } label: {
                        NativeMediaCard(entry: entry, landscape: shelf.landscape,
                                        showsProgress: shelf.id == "continue",
                                        isContinuing: shelf.id == "continue",
                                        captionSpacing: 6, homeCard: true)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(MacLibraryGrid.inset)
        }
        .scrollIndicators(.hidden)
        .overlay {
            if shelf.entries.isEmpty { LucentStateView(title: "暂无影片", symbol: "film") }
        }
        .lucentPageTitle(shelf.title)
        .toolbar { if selected == nil, let worksSort { WorksSortMenu(sort: worksSort) } }
        .background(LucentUI.page)
        #else
        ScrollView {
            TVSecondaryPageHeader(title: LocalizedStringKey(shelf.title)) { EmptyView() }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: shelf.landscape ? NativeLayout.landscapeWidth : NativeLayout.gridMinimum,
                                            maximum: shelf.landscape ? NativeLayout.landscapeWidth + 60 : NativeLayout.gridMaximum), spacing: 48)], spacing: 48) {
                ForEach(shelf.entries) { entry in
                    Button { selected = entry.destination(in: library) } label: {
                        NativeMediaCard(entry: entry, landscape: shelf.landscape,
                                        showsProgress: shelf.id == "continue",
                                        isContinuing: shelf.id == "continue",
                                        captionSpacing: 30, homeCard: true)
                    }
                    .buttonStyle(.borderless)
                    .buttonBorderShape(.roundedRectangle)
                }
            }
            .padding(.horizontal, NativeLayout.pageInset)
            .padding(.top, TVMorePageLayout.gridTopInset)
            .padding(.bottom, 32)
        }
        .scrollClipDisabled()
        .lucentCollectionChrome(title: shelf.title, televisionMorePage: true) {
            if worksSort != nil && selected == nil { TVSortHint() }
        }
        .modifier(TVWorksSorting(sort: worksSort))
        .navigationDestination(item: $selected) { NativeEntryPage(route: $0).environmentObject(library) }
        #endif
    }
}
#endif

#if !os(iOS)
struct NativeHeroBackground: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.displayScale) private var displayScale
    let entry: NativeMediaEntry
    var preferredURL: URL? = nil
    var onImage: ((LucentPlatformImage) -> Void)? = nil
    var body: some View {
        GeometryReader { proxy in
            let width = ArtworkSize.hero(width: proxy.size.width, height: proxy.size.height, scale: displayScale)
            artwork(width: width)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    @ViewBuilder private func artwork(width: Int) -> some View {
        let target = CGSize(width: CGFloat(width), height: CGFloat(width) * 9 / 16)
        if let id = entry.catalog.sourceID,
           let source = library.embySources.first(where: { $0.id == id }), let remote = entry.remote {
            SeriesArtwork(baseAddress: source.baseAddress, sourceID: source.id, token: try? KeychainPasswordStore.embyToken(for: id), itemID: remote.id, backdrop: true, fallback: nil, preferredURL: preferredURL, maximumWidth: width, targetPixelSize: target, onImage: onImage)
        } else if let id = entry.catalog.sourceID,
                  let source = library.jellyfinSources.first(where: { $0.id == id }), let remote = entry.remote {
            SeriesArtwork(baseAddress: source.baseAddress, sourceID: source.id, token: try? KeychainPasswordStore.jellyfinToken(for: id), itemID: remote.id, backdrop: true, fallback: nil, preferredURL: preferredURL, maximumWidth: width, targetPixelSize: target, onImage: onImage)
        } else {
            LucentRemoteArtwork(request: preferredURL.map { URLRequest(url: $0) } ?? entry.artwork(in: library, landscape: true, width: width), cacheKey: "hero|\(width)|\(entry.id)|\(preferredURL?.absoluteString ?? "")", maximumPixels: width, onImage: onImage)
        }
    }
}
#endif
