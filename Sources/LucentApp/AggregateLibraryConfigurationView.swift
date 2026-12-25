import SwiftUI

/// Shared configuration flow: mobile and desktop operate on the same storage and file-source models.
struct AggregateLibraryConfigurationView: View {
    @EnvironmentObject private var library: LibraryStore
    @Binding var showLibraryStorageManager: Bool
    let addStorage: () -> Void
    @Binding var libraryDisplayName: String
    let editStorage: (UUID) -> Void
    var embedded = false
    // Presentation is driven by plain Bool flags; the associated values are
    // kept until the next presentation so the destination view stays intact
    // during the pop animation (clearing them mid-pop flashes a blank page).
    @State private var renamingConfigLibrary = false
    @State private var configNameDraft = ""
    @State private var browsingConfigSource: LibraryFileSource?
    @State private var showConfigSourceBrowser = false
    #if os(iOS)
    private enum ImportAction {
        case add
        case browse(LibraryStorage)
    }
    @State private var pendingImport: ImportAction?
    #endif
    @State private var browsingConfigStorage: (id: UUID, selecting: Bool)?
    @State private var showConfigStorageBrowser = false
    @State private var renamingConfigStorage: LibraryStorage?
    @State private var removingConfigStorage: LibraryStorage?
    @State private var configStorageName = ""
    @State private var renamingConfigSource: LibraryFileSource?
    @State private var removingConfigSource: LibraryFileSource?
    @State private var configSourceName = ""

    private var displayLibraryName: String {
        libraryDisplayName.isEmpty ? "我的媒体库".lucentLocalized : libraryDisplayName
    }
    private var libraryMovieCount: Int {
        library.localCatalogCards.filter { $0.identity?.seriesName == nil }.count
    }
    private var librarySeriesCount: Int {
        library.localCatalogCards.filter { $0.identity?.seriesName != nil }.count
    }
    private var libraryBadgeIcon: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.56, blue: 1.00),
                                          Color(red: 0.62, green: 0.40, blue: 0.98)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 52, height: 52)
            .overlay {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
    private var libraryConfigVideoCount: Int {
        library.localLibraryItems.filter { $0.missingSince == nil }.count
    }
    private var libraryConfigUnmatchedCount: Int {
        library.localLibraryItems.filter { $0.metadata == nil && $0.missingSince == nil }.count
    }
    private var libraryConfigScanning: Bool {
        library.fileSourceIDs.contains(where: library.isScanningFileSource)
    }
    private func refreshConfigLibrary() {
        for id in library.fileSourceIDs where library.isFileSourceIncluded(id) { library.refreshFileSource(id) }
    }

    #if os(macOS)
    @State private var dashboardHovered = false

    private var desktopConfiguration: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                dashboard
                desktopSection("存储") {
                    if library.libraryStorages.isEmpty {
                        MacSourceEmptyRow("尚未添加", icon: "externaldrive.badge.plus")
                    } else {
                        storageGrid
                    }
                }
                desktopSection("文件源") {
                    if library.fileSources.isEmpty {
                        MacSourceEmptyRow("尚未导入", icon: "folder.badge.plus")
                    } else {
                        VStack(spacing: 0) {
                            ForEach(library.fileSources) { source in
                                configFileSourceRow(source)
                                if source.id != library.fileSources.last?.id { Divider() }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity)
                        .background(LucentUI.panel, in: RoundedRectangle(cornerRadius: LucentUI.sectionRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: LucentUI.sectionRadius)
                                .strokeBorder(Color.primary.opacity(0.24), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(MacSourceLayout.pageInset)
        }
        .background(LucentUI.page)
    }

    private func desktopSection<Rows: View>(_ title: LocalizedStringKey,
                                           @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: MacSourceLayout.sectionSpacing) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            rows()
        }
    }
    #endif

    var body: some View {
        Group {
        #if os(macOS)
        desktopConfiguration
        #else
        Form {
            Section {
                dashboard
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
            }
            Section {
                if library.libraryStorages.isEmpty {
                    configEmptyHint("尚未添加", icon: "externaldrive.badge.plus")
                } else {
                    storageGrid
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            } header: {
                Text("存储")
            }
            Section {
                if library.fileSources.isEmpty {
                    configEmptyHint("尚未导入", icon: "folder.badge.plus")
                } else {
                    ForEach(library.fileSources) { source in configFileSourceRow(source) }
                }
            } header: {
                Text("文件源")
            }
        }
        .modifier(LucentSettingsPageStyle())
        #endif
        }
        .modifier(ConfigurationPageChrome(embedded: embedded, title: displayLibraryName))
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        configurationActions()
                    } label: {
                        Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly)
                    }
                    .menuIndicator(.hidden)
                }
            }
        }
        .alert("修改媒体库名称", isPresented: $renamingConfigLibrary) {
            TextField("名称", text: $configNameDraft, prompt: lucentFieldPrompt("名称", required: true))
            Button("保存") { libraryDisplayName = configNameDraft.trimmingCharacters(in: .whitespaces) }
            Button("取消", role: .cancel) { }
        }
        #if os(iOS)
        .sheet(isPresented: $showLibraryStorageManager, onDismiss: {
            guard let action = pendingImport else { return }
            pendingImport = nil
            switch action {
            case .add:
                addStorage()
            case .browse(let storage):
                browsingConfigStorage = (storage.id, selecting: true)
                showConfigStorageBrowser = true
            }
        }) {
            MobileSourceChooser(title: "选择存储", showsDone: false) {
                Section {
                    ForEach(library.libraryStorages) { storage in
                        MobileSourceChoice(title: Text(verbatim: storage.name), icon: storage.icon) {
                            pendingImport = .browse(storage)
                            showLibraryStorageManager = false
                        }
                    }
                    if library.libraryStorages.isEmpty {
                        MobileSourceChoice(title: Text("添加存储"), icon: "externaldrive.badge.plus") {
                            pendingImport = .add
                            showLibraryStorageManager = false
                        }
                    }
                }
            }
        }
        #else
        .navigationDestination(isPresented: $showLibraryStorageManager) {
            StorageManagementView(add: {
                addStorage()
            }, edit: {
                editStorage($0)
            }, onBack: { withAnimation { showLibraryStorageManager = false } })
                .environmentObject(library)
                .lucentSecondaryPage()
        }
        #endif
        .navigationDestination(isPresented: $showConfigSourceBrowser) {
            if let source = browsingConfigSource {
                StorageDirectoryBrowser(storageID: source.storageID,
                    root: .init(identifier: source.directoryID, name: source.name, path: source.path, isDirectory: true))
                    .environmentObject(library).lucentSecondaryPage()
            }
        }
        #if os(macOS)
        .navigationDestination(isPresented: $showConfigStorageBrowser) {
            if let storage = browsingConfigStorage {
                StorageDirectoryBrowser(storageID: storage.id, root: .root)
                    .environmentObject(library)
            }
        }
        #else
        .navigationDestination(isPresented: $showConfigStorageBrowser) {
            if let storage = browsingConfigStorage {
                StorageDirectoryBrowser(storageID: storage.id, root: .root, startsInSelectionMode: storage.selecting)
                    .environmentObject(library).lucentSecondaryPage()
            }
        }
        #endif
        .alert("重命名存储", isPresented: Binding(get: { renamingConfigStorage != nil },
                                                set: { if !$0 { renamingConfigStorage = nil } })) {
            TextField("名称", text: $configStorageName, prompt: lucentFieldPrompt("名称", required: true))
            Button("保存") {
                if let storage = renamingConfigStorage { library.renameLibraryStorage(storage.id, name: configStorageName) }
                renamingConfigStorage = nil
            }
            Button("取消", role: .cancel) { renamingConfigStorage = nil }
        }
        .confirmationDialog("移除存储？", isPresented: Binding(get: { removingConfigStorage != nil },
                                                              set: { if !$0 { removingConfigStorage = nil } }),
                            titleVisibility: .visible) {
            Button("移除连接及其文件源", role: .destructive) {
                if let storage = removingConfigStorage { library.removeLibraryStorage(storage.id) }
                removingConfigStorage = nil
            }
        } message: {
            Text("同时移除 \(library.fileSources.filter { $0.storageID == removingConfigStorage?.id }.count) 个文件源。原始文件、观看记录与下载保留。")
        }
        .alert("重命名文件源", isPresented: Binding(get: { renamingConfigSource != nil },
                                                set: { if !$0 { renamingConfigSource = nil } })) {
            TextField("名称", text: $configSourceName, prompt: lucentFieldPrompt("名称", required: true))
            Button("保存") {
                if let source = renamingConfigSource { library.renameFileSource(id: source.id, name: configSourceName) }
                renamingConfigSource = nil
            }
            Button("取消", role: .cancel) { renamingConfigSource = nil }
        }
        .confirmationDialog("移除文件源？", isPresented: Binding(get: { removingConfigSource != nil },
                                                              set: { if !$0 { removingConfigSource = nil } }),
                            titleVisibility: .visible) {
            Button("从聚合媒体库移除", role: .destructive) {
                if let source = removingConfigSource { library.removeFileScope(source.id) }
                removingConfigSource = nil
            }
        } message: { Text("保留存储连接、原始文件、观看记录和已下载内容。") }
    }

    @ViewBuilder private func configurationActions() -> some View {
        #if !os(iOS)
        Button("重命名", systemImage: "pencil") {
            configNameDraft = libraryDisplayName
            renamingConfigLibrary = true
        }
        #endif
        Button("添加存储", systemImage: "externaldrive.badge.plus") {
            addStorage()
        }
        Button("导入文件源", systemImage: "folder.badge.plus") {
            showLibraryStorageManager = true
        }
    }

    #if os(iOS)
    private func metric(_ label: LocalizedStringKey, _ symbol: String, _ count: Int) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.body).foregroundStyle(.secondary)
            Text(count, format: .number).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
    #endif

    private var dashboard: some View {
        VStack(alignment: .leading, spacing: 8) {
            libraryConfigInfoCard
            LibraryDashboardStatus()
                .padding(.horizontal, 16)
        }
    }

    private var libraryConfigInfoCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(iOS)
            HStack(spacing: 4) {
                metric("电影", "film", libraryMovieCount)
                Divider()
                metric("剧集", "tv", librarySeriesCount)
                Divider()
                metric("视频", "play.rectangle.on.rectangle", libraryConfigVideoCount)
                Divider()
                metric("待匹配", LucentUI.unmatchedMediaSymbol, libraryConfigUnmatchedCount)
            }
            .fixedSize(horizontal: false, vertical: true)
            #else
            HStack(spacing: 14) {
                libraryBadgeIcon
                VStack(alignment: .leading, spacing: 5) {
                    Text(displayLibraryName).font(.headline).lineLimit(1)
                    Text("电影 \(libraryMovieCount) · 剧集 \(librarySeriesCount) · 视频 \(libraryConfigVideoCount) · 待匹配 \(libraryConfigUnmatchedCount)")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                #if os(macOS)
                MacSourceActionPopover(showsButton: dashboardHovered) { dismiss in
                    Button("重命名", systemImage: "pencil") {
                        dismiss()
                        configNameDraft = libraryDisplayName
                        renamingConfigLibrary = true
                    }
                    Button("刷新媒体库", systemImage: "arrow.clockwise") {
                        dismiss()
                        refreshConfigLibrary()
                    }
                    .disabled(libraryConfigScanning)
                    Button("重试待匹配", systemImage: "arrow.triangle.2.circlepath") {
                        dismiss()
                        library.retryLocalLibraryProcessing()
                    }
                }
                #endif
            }
            #endif
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: LucentUI.sectionRadius)
            #if os(macOS)
            shape.fill(Color(nsColor: .textBackgroundColor))
                .shadow(color: .black.opacity(0.10), radius: 7, y: 2)
            #else
            shape.fill(LucentUI.panel)
            #endif
        }
        #if os(macOS)
        .onHover { dashboardHovered = $0 }
        #else
        .contextMenu {
            Button("刷新媒体库", systemImage: "arrow.clockwise") { refreshConfigLibrary() }
                .disabled(libraryConfigScanning)
            Button("重试待匹配", systemImage: "arrow.triangle.2.circlepath") { library.retryLocalLibraryProcessing() }
        }
        #endif
    }

    private func configEmptyHint(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 10)
    }

    private var storageGrid: some View {
        LazyVGrid(columns: StorageSourceCard.columns, alignment: .leading, spacing: StorageSourceCard.spacing) {
            ForEach(library.libraryStorages) { storage in
                StorageSourceCard(storage: storage, sourceCount: library.fileSources.filter { $0.storageID == storage.id }.count,
                    browse: { browsingConfigStorage = (storage.id, selecting: false); showConfigStorageBrowser = true },
                    edit: { editStorage(storage.id) },
                    rename: { configStorageName = storage.name; renamingConfigStorage = storage },
                    remove: { removingConfigStorage = storage })
            }
        }
    }

    private func configFileSourceRow(_ source: LibraryFileSource) -> some View {
        let storage = library.libraryStorages.first { $0.id == source.storageID }
        return HStack(spacing: 12) {
            Button { browsingConfigSource = source; showConfigSourceBrowser = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "folder").font(.title2).frame(width: 28).foregroundStyle(.secondary)
                    FileSourceSummary(source: source, storage: storage, spacing: 3)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            Toggle("启用\(source.name)", isOn: Binding(get: { library.isFileSourceIncluded(source.id) },
                set: { library.setFileSourceIncluded($0, id: source.id) }))
                .labelsHidden()
                .fixedSize()
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .contextMenu {
            Button("浏览目录", systemImage: "folder") { browsingConfigSource = source; showConfigSourceBrowser = true }
            Button("重新扫描", systemImage: "arrow.clockwise") { library.scanFileScope(source.id, retryUnmatched: true) }
                .disabled(!source.enabled || source.needsConfirmation)
            if library.isScanningFileSource(source.id) {
                Button("停止扫描", systemImage: "stop") { library.stopFileScopeScan(source.id) }
            }
            Button("重命名", systemImage: "pencil") { configSourceName = source.name; renamingConfigSource = source }
            Button("移除文件源", systemImage: "trash", role: .destructive) { removingConfigSource = source }
        }
    }
}

struct LibraryDashboardStatus: View {
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let scanning = library.fileSourceIDs.contains(where: library.isScanningFileSource)
        let status = library.catalogProcessingStatus?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if scanning || !status.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if scanning { Text("正在扫描文件源") }
                if !status.isEmpty { Text(status.lucentLocalized) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ConfigurationPageChrome: ViewModifier {
    let embedded: Bool
    let title: String

    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content.navigationTitle(title)
                .lucentNavigationTitleStyle()
                .lucentSecondaryPage()
        }
    }
}

#if os(macOS)
enum MacSourceLayout {
    static let pageInset: CGFloat = 24
    static let sectionSpacing: CGFloat = 10
}

struct MacSourceActionPopover<Actions: View>: View {
    let showsButton: Bool
    @ViewBuilder let actions: (@escaping () -> Void) -> Actions
    @State private var isPresented = false

    init(showsButton: Bool, @ViewBuilder actions: @escaping (@escaping () -> Void) -> Actions) {
        self.showsButton = showsButton
        self.actions = actions
    }

    var body: some View {
        LucentToolbarButton(symbol: "ellipsis", label: "媒体库操作") { isPresented.toggle() }
            .opacity(showsButton || isPresented ? 1 : 0)
            .allowsHitTesting(showsButton || isPresented)
            .accessibilityHidden(!showsButton && !isPresented)
            .popover(isPresented: $isPresented, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    actions { isPresented = false }
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .padding(14)
            }
    }
}

struct MacSourceEmptyRow: View {
    let title: LocalizedStringKey
    let icon: String?

    init(_ title: LocalizedStringKey, icon: String? = nil) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        Group {
            if let icon {
                SourceEmptyHint(title, icon: icon)
            } else {
                Text(title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
            .frame(maxWidth: .infinity, minHeight: 116)
            .background(LucentUI.panel, in: RoundedRectangle(cornerRadius: LucentUI.sectionRadius))
            .overlay {
                RoundedRectangle(cornerRadius: LucentUI.sectionRadius)
                    .strokeBorder(.separator, lineWidth: 1)
            }
    }
}
#endif

#if os(iOS) || os(tvOS)
struct LibraryCardArtwork: View {
    var body: some View {
        Image("LibraryBrand")
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: 320, height: 208)
            .frame(width: 284, height: 196)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
#endif
