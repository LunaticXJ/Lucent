#if !os(iOS)
import SwiftUI

/// Search state belongs to the shell, rather than to a transient sidebar destination.
@MainActor final class NativeSearchModel: ObservableObject {
    @Published var query = ""
    @Published var submitted = ""
    @Published var scope = 1
    @Published var results: [NativeShelf] = []
    @Published var busy = false
    @Published var errors: [String] = []
    @Published var recommendationBatch = 0
    @Published var focusRequest = UUID()
    @Published var history: [String] = [] {
        didSet { if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(String(decoding: data, as: UTF8.self), forKey: "lucent.search.history") } }
    }
    let recommendationModel = NativeHomeModel()
    private var searchTask: Task<Void, Never>?
    private var generation = UUID()
    private var context: String?
    init() {
        history = (UserDefaults.standard.string(forKey: "lucent.search.history").map { Data($0.utf8) }
            ?? UserDefaults.standard.data(forKey: "lucent.search.history"))
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }
    static func contextKey(in library: LibraryStore) -> String {
        let servers = library.embySources.map { "emby|\($0.id)|\($0.primaryAddress)|\($0.userID)" }
            + library.jellyfinSources.map { "jellyfin|\($0.id)|\($0.primaryAddress)|\($0.userID)" }
            + library.plexSources.map { "plex|\($0.id)|\($0.primaryAddress)" }
        return ([library.activeProfile?.id.uuidString ?? "default", LocalizationPreferences.current.contentID] + servers).joined(separator: ";")
    }
    func prepare(in library: LibraryStore) {
        let key = Self.contextKey(in: library)
        guard context != key else { return }
        cancel(); context = key
        submitted = ""; query = ""; results = []; errors = []
        scope = NativeCatalog.all(in: library).contains(where: { $0.id != "library" }) ? 1 : 0
        recommendationModel.clear()
    }
    func cancel() {
        searchTask?.cancel(); searchTask = nil; generation = UUID(); busy = false
    }
    func search(in library: LibraryStore) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        prepare(in: library)
        query = term
        guard !term.isEmpty else { return }
        searchTask?.cancel(); let request = UUID(); generation = request
        submitted = term; busy = true; results = []; errors = []
        var terms = history.filter { $0 != term }; terms.insert(term, at: 0)
        history = Array(terms.prefix(20))
        searchTask = Task { @MainActor in
            defer { if generation == request { busy = false } }
            let catalogs = NativeCatalog.all(in: library)
            var groups: [NativeShelf] = []
            var jobs: [NativeSearchRequest] = []
            for catalog in catalogs {
                guard generation == request, !Task.isCancelled else { return }
                do {
                    if catalog.id == "library" {
                        let visible = Set(library.visibleItems.map(\.id))
                        let entries: [NativeMediaEntry] = library.localCatalogCards.filter {
                            visible.contains($0.id) && $0.catalogDisplayTitle.localizedStandardContains(term)
                        }.map { .init(catalog: catalog, remote: nil, plex: nil, local: $0) }
                        if !entries.isEmpty { groups.append(.init(id: catalog.id, title: catalog.name, entries: entries)) }
                    } else if let id = catalog.sourceID {
                        if let source = library.embySources.first(where: { $0.id == id }),
                           let token = try KeychainPasswordStore.embyToken(for: id) { jobs.append(.emby(catalog, source, token)) }
                        else if let source = library.jellyfinSources.first(where: { $0.id == id }),
                                let token = try KeychainPasswordStore.jellyfinToken(for: id) { jobs.append(.jellyfin(catalog, source, token)) }
                        else if let source = library.plexSources.first(where: { $0.id == id }),
                                let token = try KeychainPasswordStore.plexToken(for: id) { jobs.append(.plex(catalog, source, token)) }
                        else { throw URLError(.userAuthenticationRequired) }
                    }
                } catch { errors.append("\(catalog.name)：\(error.localizedDescription)") }
            }
            results = groups
            let order = Dictionary(uniqueKeysWithValues: catalogs.enumerated().map { ($0.element.id, $0.offset) })
            await withTaskGroup(of: NativeSearchRequest.Outcome.self) { group in
                for job in jobs { group.addTask { await job.run(term) } }
                for await outcome in group {
                    guard generation == request, !Task.isCancelled else { group.cancelAll(); return }
                    if let message = outcome.error { errors.append(message) }
                    if let shelf = outcome.shelf { groups.append(shelf) }
                    results = groups.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
                }
            }
        }
    }
}


struct NativeSearchView: View {
    @Environment(\.contentLocalizationID) private var contentLocalizationID
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject var model: NativeSearchModel
    @ObservedObject private var recommendationModel: NativeHomeModel
    init(model: NativeSearchModel) {
        self.model = model
        recommendationModel = model.recommendationModel
    }
    private var visible: [NativeShelf] { model.results }

    private var hasResults: Bool { model.results.contains { !$0.entries.isEmpty } }
    var body: some View {
        #if os(macOS)
        desktopSearch
        #else
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                #if os(tvOS)
                searchField
                    .frame(maxWidth: 780)
                    .frame(maxWidth: .infinity)
                    .focusSection()
                #endif
                searchHistory
                if model.busy { LucentLoadingView(title: "正在搜索") }
                if !model.submitted.isEmpty && hasResults {
                    ForEach(visible) { shelf in
                        VStack(alignment: .leading, spacing: 16) {
                            NavigationLink { NativeShelfGrid(shelf: shelf) } label: {
                                NativeHomeView.TelevisionHomeSectionLabel(
                                    title: shelf.title, count: shelf.entries.count)
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()
                            NativeSearchShelf(entries: shelf.entries)
                        }
                    }
                }
                ForEach(model.errors, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                if !model.busy && visible.isEmpty {
                    if !model.submitted.isEmpty { Text("未找到匹配的电影或剧集").foregroundStyle(.secondary) }
                    let entries = recommendations
                    if !entries.isEmpty {
                        #if os(tvOS)
                        TelevisionSearchRecommendations(entries: entries,
                                                        canShuffle: recommendationCount > 10) {
                            model.recommendationBatch += 1
                        }
                        #endif
                    } else if recommendationModel.loading {
                        LucentLoadingView(title: "正在读取内容")
                    } else if model.submitted.isEmpty {
                        Label("搜索聚合媒体库和影音服务器内容", systemImage: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    }
                }
            }.padding(NativeLayout.pageInset)
        }.background(LucentUI.page)
            #if os(tvOS)
            .ignoresSafeArea(.container, edges: .horizontal)
            .toolbar(.hidden, for: .navigationBar)
            #else
            .lucentPageTitle(model.submitted.isEmpty ? "搜索" : "搜索：\(model.submitted)")
            #endif
            .task(id: NativeSearchModel.contextKey(in: library) + "|" + contentLocalizationID) {
                model.prepare(in: library)
                if model.submitted.isEmpty {
                    model.scope = NativeCatalog.all(in: library).contains(where: { $0.id != "library" }) ? 1 : 0
                }
                guard recommendationEntries.isEmpty else { return }
                for server in NativeCatalog.all(in: library) where server.id != "library" {
                    guard !Task.isCancelled else { return }
                    await recommendationModel.load(catalog: server, library: library, rootOnly: false)
                    if !recommendationEntries.isEmpty { break }
                }
            }
            .onDisappear { model.cancel() }
        #endif
    }

    #if os(macOS)
    private var desktopSearch: some View {
        VStack(alignment: .leading, spacing: 16) {
            searchField.textFieldStyle(.roundedBorder)
            if !model.history.isEmpty {
                HStack {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(model.history, id: \.self) { term in
                                Button(term) { model.query = term; search() }
                                    .buttonStyle(.bordered)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    Button("清除搜索历史", systemImage: "trash") { model.history = [] }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            let groups = model.results
            let term = model.submitted
            if model.busy && groups.isEmpty {
                LucentLoadingView(title: "正在搜索").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groups.isEmpty && !model.errors.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.errors, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(.center)
                    .containerRelativeFrame([.horizontal, .vertical])
                }
            } else if groups.isEmpty && model.errors.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "magnifyingglass").font(.system(size: 84, weight: .light))
                        .accessibilityHidden(true)
                    if !term.isEmpty {
                        Text("未找到匹配内容")
                    } else {
                        Text("搜索聚合媒体库和影音服务器内容")
                    }
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(groups) { shelf in
                            VStack(alignment: .leading, spacing: 12) {
                                NavigationLink { NativeShelfGrid(shelf: shelf) } label: {
                                    HStack {
                                        Text(shelf.title).font(.headline)
                                        Spacer()
                                        Text("\(shelf.entries.count)").foregroundStyle(.secondary)
                                    }
                                }
                                NativeSearchShelf(entries: shelf.entries)
                            }
                        }
                        ForEach(model.errors, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .padding(20)
        .background(LucentUI.page)
        .navigationTitle("搜索")
        .task(id: NativeSearchModel.contextKey(in: library) + "|" + contentLocalizationID) {
            model.prepare(in: library)
        }
        .onChange(of: model.query) { _, query in
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.cancel()
                model.submitted = ""
                model.results = []
                model.errors = []
            }
        }
    }

    #endif

    @ViewBuilder private var searchHistory: some View {
        if !model.history.isEmpty {
            HStack {
                #if os(tvOS)
                TVSourceSectionTitle(title: "历史搜索")
                #else
                Text("历史搜索").font(LucentUI.detailSectionTitleFont)
                #endif
                Spacer()
                Button("清空") { model.history = [] }
            }
            #if os(tvOS)
            .frame(maxWidth: .infinity, minHeight: 44)
            .focusSection()
            #endif
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))]) {
                ForEach(model.history, id: \.self) { value in
                    Button(value) {
                        model.query = value
                        search()
                    }.buttonStyle(.bordered)
                }
            }
            #if os(tvOS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
            #endif
        }
    }

    private var searchField: some View {
        TextField("搜索电影或剧集", text: $model.query)
            #if os(tvOS)
            .font(.system(size: 29))
            #endif
            .submitLabel(.search)
            .onSubmit(search)
    }

    private var recommendationEntries: [NativeMediaEntry] {
        let visible = Set(library.visibleItems.map(\.id))
        let values = library.localCatalogCards.filter { visible.contains($0.id) && $0.missingSince == nil }
            .sorted { $0.addedAt > $1.addedAt }
        if !values.isEmpty {
            let catalog = NativeCatalog(id: "library", name: "聚合媒体库", asset: nil)
            return values.map { .init(catalog: catalog, remote: nil, plex: nil, local: $0) }
        }
        var seen = Set<String>()
        return recommendationModel.shelves.filter { !$0.landscape }.flatMap(\.entries).filter { entry in
            let playableTitle = ["Movie", "Series"].contains(entry.remote?.type ?? "")
                || ["movie", "show"].contains(entry.plex?.type ?? "")
            return playableTitle && seen.insert(entry.id).inserted
        }
    }

    private var recommendationCount: Int { recommendationEntries.count }

    private var recommendations: [NativeMediaEntry] {
        let entries = recommendationEntries
        guard !entries.isEmpty else { return [] }
        let start = (model.recommendationBatch * 10) % entries.count
        return (0..<min(10, entries.count)).map { entries[(start + $0) % entries.count] }
    }
    private func search() { model.search(in: library) }
}
private enum NativeSearchRequest: Sendable {
    case emby(NativeCatalog, EmbySource, String)
    case jellyfin(NativeCatalog, JellyfinSource, String)
    case plex(NativeCatalog, PlexSource, String)
    struct Outcome: Sendable { let shelf: NativeShelf?; let error: String? }
    var catalog: NativeCatalog {
        switch self { case .emby(let value, _, _), .jellyfin(let value, _, _), .plex(let value, _, _): value }
    }
    func run(_ term: String) async -> Outcome {
        let gate = ArtworkWorkGate.shelves
        do { try await gate.acquire() } catch { return .init(shelf: nil, error: nil) }
        do {
            try Task.checkCancellation()
            let entries: [NativeMediaEntry]
            switch self {
            case .emby(let catalog, let source, let token):
                entries = try await EmbyClient.search(source: source, token: token, term: term).items
                    .filter { $0.type == "Movie" || $0.type == "Series" }
                    .map { .init(catalog: catalog, remote: $0, plex: nil, local: nil) }
            case .jellyfin(let catalog, let source, let token):
                entries = try await JellyfinClient.search(source: source, token: token, term: term)
                    .filter { $0.type == "Movie" || $0.type == "Series" }
                    .map { .init(catalog: catalog, remote: $0, plex: nil, local: nil) }
            case .plex(let catalog, let source, let token):
                entries = try await PlexClient.search(source: source, token: token, term: term)
                    .map { .init(catalog: catalog, remote: nil, plex: $0, local: nil) }
            }
            await gate.release()
            guard !Task.isCancelled else { return .init(shelf: nil, error: nil) }
            return .init(shelf: entries.isEmpty ? nil : .init(id: catalog.id, title: catalog.name, entries: entries), error: nil)
        } catch {
            await gate.release()
            return .init(shelf: nil, error: Task.isCancelled ? nil : "\(catalog.name)：\(error.localizedDescription)")
        }
    }
}

#if os(tvOS)
private struct TelevisionSearchRecommendations: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var selected: NativeEntryRoute?
    let entries: [NativeMediaEntry]
    let canShuffle: Bool
    let shuffle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                TVSourceSectionTitle(title: "推荐观看")
                Spacer(minLength: 0)
                Button("换一批", action: shuffle)
                    .disabled(!canShuffle)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .focusSection()
            TelevisionHomeCardRow(entries: entries) { entry in
                NativeMediaCard(entry: entry, showsProgress: false, captionSpacing: 30)
                    .frame(width: NativeLayout.posterWidth)
            } onSelect: { entry in
                selected = entry.destination(in: library)
            }
        }
        .navigationDestination(item: $selected) { NativeEntryPage(route: $0).environmentObject(library) }
    }
}
#endif

private struct NativeSearchShelf: View {
    @EnvironmentObject private var library: LibraryStore
    let entries: [NativeMediaEntry]
    @State private var selected: NativeEntryRoute?
    var body: some View {
        #if os(tvOS)
        TelevisionHomeCardRow(entries: entries) { entry in
            NativeMediaCard(entry: entry, showsProgress: false, captionSpacing: 30)
                .frame(width: NativeLayout.posterWidth)
        } onSelect: { entry in
            selected = entry.destination(in: library)
        }
        .navigationDestination(item: $selected) { NativeEntryPage(route: $0).environmentObject(library) }
        #else
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 22) {
                ForEach(entries) { entry in
                    Button { selected = entry.destination(in: library) } label: {
                        NativeMediaCard(entry: entry).frame(width: NativeLayout.posterWidth)
                    }
                    #if os(tvOS)
                    .buttonStyle(.borderless)
                    .buttonBorderShape(.roundedRectangle)
                    #else
                    .lucentContentButtonStyle()
                    #endif
                }
            }
            #if os(tvOS)
            .padding(20)
            #endif
        }.scrollIndicators(.hidden).focusSection().navigationDestination(item: $selected) { NativeEntryPage(route: $0).environmentObject(library) }
        #endif
    }
}
#endif
