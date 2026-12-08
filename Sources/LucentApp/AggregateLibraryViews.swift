import SwiftUI

struct AggregateLibraryOverview: View {
    @EnvironmentObject private var library: LibraryStore
    let manageStorage: () -> Void
    let importSource: () -> Void
    var editStorage: (LibraryStorage) -> Void = { _ in }
    var onNavigationChange: (Bool) -> Void = { _ in }
    @State private var browsing: LibraryFileSource?
    @State private var renaming: LibraryFileSource?
    @State private var name = ""
    @State private var removing: LibraryFileSource?
    #if os(tvOS)
    @State private var browsingStorage: LibraryStorage?
    @State private var storageBrowserShown = false
    @State private var fileSourceBrowserShown = false
    @State private var renamingStorage: LibraryStorage?
    @State private var removingStorage: LibraryStorage?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: overviewSectionSpacing) {
            #if os(tvOS)
            VStack(alignment: .leading, spacing: 12) {
                Text(" ").font(.callout).accessibilityHidden(true)
                dashboard
                catalogStatus
            }
            #else
            dashboard
            #endif
            #if os(tvOS)
            storageSection
            #endif
            fileSourceSection
        }
        #if os(tvOS)
        .navigationDestination(isPresented: $storageBrowserShown) {
            if let storage = browsingStorage {
                StorageDirectoryBrowser(storageID: storage.id, root: .root)
                    .environmentObject(library)
                    .toolbar(.hidden, for: .tabBar)
            }
        }
        .navigationDestination(isPresented: $fileSourceBrowserShown) {
            if let source = browsing {
                StorageDirectoryBrowser(storageID: source.storageID,
                    root: .init(identifier: source.directoryID, name: source.name, path: source.path, isDirectory: true),
                    allowsSelection: false)
                    .environmentObject(library)
            }
        }
        #elseif os(iOS)
        .onChange(of: browsing != nil) { _, value in onNavigationChange(value) }
        .navigationDestination(isPresented: Binding(get: { browsing != nil }, set: { if !$0 { browsing = nil } })) {
            if let source = browsing {
                StorageDirectoryBrowser(storageID: source.storageID,
                    root: .init(identifier: source.directoryID, name: source.name, path: source.path, isDirectory: true))
                    .environmentObject(library).lucentSecondaryPage()
            }
        }
        #else
        .sheet(item: $browsing) { source in
            NavigationStack {
                StorageDirectoryBrowser(storageID: source.storageID,
                    root: .init(identifier: source.directoryID, name: source.name, path: source.path, isDirectory: true))
            }.environmentObject(library)
        }
        #endif
        .alert("重命名文件源", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名称", text: $name)
            Button("保存") { if let source = renaming { library.renameFileSource(id: source.id, name: name) }; renaming = nil }
            Button("取消", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("移除文件源？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("从聚合媒体库移除", role: .destructive) { if let source = removing { library.removeFileScope(source.id) }; removing = nil }
        } message: { Text("保留存储连接、原始文件、观看记录和已下载内容。") }
    }

    private var overviewSectionSpacing: CGFloat {
        #if os(tvOS)
        36
        #else
        22
        #endif
    }

    private var fileSourceSection: some View {
        #if os(tvOS)
        let spacing: CGFloat = 12
        #else
        let spacing: CGFloat = 22
        #endif

        return VStack(alignment: .leading, spacing: spacing) {
            #if os(tvOS)
            TVSourceSectionTitle(title: "文件源")
            #else
            HStack {
                Text("文件源").font(.title3.bold())
                Spacer()
                Button(action: importSource) { Label("导入目录", systemImage: "folder.badge.plus").font(.subheadline) }
            }
            #endif
            if library.fileSources.isEmpty {
                #if os(tvOS)
                TVSourceEmptySection(title: "尚未导入")
                #else
                ContentUnavailableView("尚未导入文件源", systemImage: "folder")
                #endif
            } else {
                #if os(tvOS)
                VStack(spacing: 16) {
                    ForEach(library.fileSources) { sourceRow($0) }
                }
                .focusSection()
                #else
                VStack(spacing: 0) {
                    ForEach(library.fileSources) { source in
                        sourceRow(source)
                        if source.id != library.fileSources.last?.id {
                            Divider().padding(.leading, 68)
                        }
                    }
                }
                .background(LucentUI.panel,
                            in: RoundedRectangle(cornerRadius: 22))
                .overlay {
                    RoundedRectangle(cornerRadius: 22)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 22))
                #endif
            }
        }
    }

    #if os(tvOS)
    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            TVSourceSectionTitle(title: "存储")
            if library.libraryStorages.isEmpty {
                TVSourceEmptySection(title: "尚未添加")
            } else {
                LazyVGrid(columns: StorageSourceCard.columns, alignment: .leading, spacing: StorageSourceCard.spacing) {
                    ForEach(library.libraryStorages) { storage in
                        StorageSourceCard(storage: storage,
                            sourceCount: library.fileSources.filter { $0.storageID == storage.id }.count,
                            browse: {
                                browsingStorage = storage
                                storageBrowserShown = true
                            },
                            edit: { editStorage(storage) },
                            rename: { name = storage.name; renamingStorage = storage },
                            remove: { removingStorage = storage })
                    }
                }
                .focusSection()
            }
        }
        .alert("重命名存储", isPresented: Binding(get: { renamingStorage != nil }, set: { if !$0 { renamingStorage = nil } }), presenting: renamingStorage) { storage in
            TextField("名称", text: $name)
            Button("保存") { library.renameLibraryStorage(storage.id, name: name) }
            Button("取消", role: .cancel) {}
        }
        .alert("移除存储？", isPresented: Binding(get: { removingStorage != nil }, set: { if !$0 { removingStorage = nil } }), presenting: removingStorage) { storage in
            Button("移除连接及其文件源", role: .destructive) { library.removeLibraryStorage(storage.id) }
            Button("取消", role: .cancel) {}
        } message: { storage in
            Text("同时移除 \(library.fileSources.filter { $0.storageID == storage.id }.count) 个文件源。原始文件、观看记录与下载保留。")
        }
    }

    #endif

    #if os(tvOS)
    private var catalogStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let status = library.catalogProcessingStatus {
                Label {
                    Text(status.lucentLocalized)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    if library.enrichingMetadata {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "info.circle")
                    }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, TVSourceCardLabel.inset)
    }
    #endif

    private var dashboard: some View {
        let items = library.localLibraryItems.filter { $0.missingSince == nil }
        let matched = library.localCatalogCards
        let series = matched.filter { $0.identity?.seriesName != nil }.count
        let movies = matched.filter { $0.identity?.seriesName == nil }.count
        #if os(tvOS)
        return HStack(spacing: 28) {
            televisionMetric("电影", value: movies, symbol: "film")
            Divider().frame(height: 56)
            televisionMetric("剧集", value: series, symbol: "tv")
            Divider().frame(height: 56)
            televisionMetric("文件", value: items.count, symbol: "play.rectangle.on.rectangle")
            Divider().frame(height: 56)
            televisionMetric("待匹配", value: items.filter { $0.metadata == nil }.count, symbol: "magnifyingglass",
                             scanning: library.fileSources.contains { library.isScanningFileSource($0.id) })
        }
        .padding(.horizontal, StorageSourceCard.inset)
        .padding(.vertical, 20)
        .modifier(LucentGlass(shape: RoundedRectangle(cornerRadius: LucentUI.sectionRadius)))
        #else
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                metric("电影", movies); metric("剧集", series); metric("视频文件", items.count)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            Rectangle()
                .fill(LinearGradient(colors: [Color(red: 0.30, green: 0.64, blue: 0.98).opacity(0.30), .clear],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(height: 1)
                .padding(.horizontal, 16)
                .accessibilityHidden(true)
            Button(action: manageStorage) {
                HStack(spacing: 11) {
                    Image(systemName: "externaldrive.connected.to.line.below")
                        .font(.system(size: 19)).frame(width: 26)
                    Text("存储").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(library.libraryStorages.count.formatted(.number.locale(LocalizationPreferences.current.displayLocale)))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18).frame(minHeight: 50)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .foregroundStyle(.primary)
        .background(LucentUI.panel, in: RoundedRectangle(cornerRadius: LucentUI.sectionRadius))
        #endif
    }

    #if os(tvOS)
    private func televisionMetric(_ title: LocalizedStringKey, value: Int, symbol: String, scanning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(value.formatted(.number.locale(LocalizationPreferences.current.displayLocale)))
                .font(.title2.weight(.semibold))
                .monospacedDigit()
            HStack(spacing: 8) {
                Label(title, systemImage: symbol)
                if scanning {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(Text("正在扫描文件源"))
                }
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
    #endif

    private func metric(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value.formatted(.number.locale(LocalizationPreferences.current.displayLocale))).font(.title2.bold()).monospacedDigit()
            Text(LocalizedStringKey(title)).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var fileSourceLabelSpacing: CGFloat {
        #if os(tvOS)
        16
        #else
        12
        #endif
    }

    private func sourceRow(_ source: LibraryFileSource) -> some View {
        let storage = library.libraryStorages.first { $0.id == source.storageID }
        #if os(tvOS)
        let included = library.isFileSourceIncluded(source.id)
        let state: LocalizedStringKey = included ? "已启用" : "已禁用"
        return Button {
            library.setFileSourceIncluded(!included, id: source.id)
        } label: {
            HStack(spacing: 16) {
                sourceRowLabel(source, storage: storage)
                Text(state)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(TVSourceCardLabel.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle)
        .accessibilityLabel(Text(source.name))
        .accessibilityValue(Text(state))
        .contextMenu { sourceActions(source) }
        #else
        return HStack(spacing: 12) {
            Button { browsing = source } label: {
                sourceRowLabel(source, storage: storage)
            }.buttonStyle(.plain)
            Toggle("启用\(source.name)", isOn: Binding(get: { library.isFileSourceIncluded(source.id) },
                set: { library.setFileSourceIncluded($0, id: source.id) })).labelsHidden()
        }
        .padding(16)
        .contentShape(Rectangle())
        .contextMenu { sourceActions(source) }
        #endif
    }

    private func sourceRowLabel(_ source: LibraryFileSource, storage: LibraryStorage?) -> some View {
        HStack(spacing: fileSourceLabelSpacing) {
            #if os(tvOS)
            TVSourceCardLabel.icon("folder")
                .accessibilityHidden(true)
            #else
            Image(systemName: "folder").font(.title2).frame(width: 40)
            #endif
            VStack(alignment: .leading, spacing: 5) {
                Text(source.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(storage?.name ?? "存储已移除") / \(source.path.isEmpty ? "根目录" : source.path)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Text(status(source)).font(.caption2).foregroundStyle(source.needsConfirmation ? Color.orange : Color.secondary).lineLimit(1)
                    #if os(tvOS)
                    .opacity(source.enabled || source.needsConfirmation ? 1 : 0)
                    .accessibilityHidden(!source.enabled && !source.needsConfirmation)
                    #endif
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func sourceActions(_ source: LibraryFileSource) -> some View {
        Button("浏览目录", systemImage: "folder") {
            browsing = source
            #if os(tvOS)
            fileSourceBrowserShown = true
            #endif
        }
        Button("重新扫描", systemImage: "arrow.clockwise") { library.scanFileScope(source.id, retryUnmatched: true) }
            .disabled(!source.enabled || source.needsConfirmation)
        if library.isScanningFileSource(source.id) {
            Button("停止扫描", systemImage: "stop") { library.stopFileScopeScan(source.id) }
        }
        Button("重命名", systemImage: "pencil") { name = source.name; renaming = source }
        Button("移除文件源", systemImage: "trash", role: .destructive) { removing = source }
    }

    private func status(_ source: LibraryFileSource) -> String {
        if source.needsConfirmation { return "旧配置待确认" }
        if !source.enabled { return "已停用" }
        if library.isScanningFileSource(source.id), let state = library.scopeScanStates[source.id] { return state }
        if let state = library.scopeScanStates[source.id], state.hasPrefix("失败") || state == "已停止" { return state }
        let contents = library.localLibraryItems.filter { source.itemIDs.contains($0.id) && $0.missingSince == nil }
        if source.lastScannedAt != nil {
            return "\(contents.count) 个视频 · 已匹配 \(contents.filter { $0.metadata != nil }.count)"
        }
        if let state = library.scopeScanStates[source.id] { return state }
        return "\(library.fileSourceItemCount(source.id)) 个视频 · " + (source.lastScannedAt == nil ? "尚未扫描" : "已入库")
    }
}

#if os(macOS) || os(tvOS)
struct StorageSourceCard: View {
    #if os(tvOS)
    static var inset: CGFloat { SourceCardLayout.inset }
    static var spacing: CGFloat { SourceCardLayout.spacing }
    static var columns: [GridItem] { SourceCardLayout.columns }
    #else
    static let inset: CGFloat = 14
    static let spacing: CGFloat = 14
    static let columns = [GridItem(.adaptive(minimum: 168, maximum: 188), spacing: spacing)]
    #endif

    let storage: LibraryStorage
    let sourceCount: Int
    let browse: () -> Void
    let edit: () -> Void
    let rename: () -> Void
    let remove: () -> Void

    #if os(macOS)
    @State private var hovered = false
    #endif

    private var canEditConnection: Bool {
        storage.kind == .smb || storage.kind == .webDAV || storage.kind == .cloud
    }

    var body: some View {
        let scale = SourceCardLayout.scale
        let radius = SourceCardLayout.radius
        let shape = RoundedRectangle(cornerRadius: radius)
        Button(action: browse) {
            VStack(alignment: .leading, spacing: 6 * scale) {
                HStack(spacing: 6 * scale) {
                    Text(storage.name).font(.headline).lineLimit(1)
                    Spacer(minLength: 2 * scale)
                    Image(systemName: storage.icon).font(.title3).foregroundStyle(.secondary)
                        #if os(macOS)
                        .opacity(hovered ? 0 : 1)
                        #endif
                }
                Spacer(minLength: 6 * scale)
                Text(storage.subtitle).font(.caption).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
                Label("\(sourceCount)", systemImage: "folder").font(.caption).foregroundStyle(.secondary)
            }
            .padding(Self.inset)
            #if os(tvOS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: SourceCardLayout.height)
            #else
            .frame(maxWidth: .infinity, minHeight: SourceCardLayout.height, alignment: .leading)
            #endif
            .background {
                LucentUI.panel
                    .overlay {
                        LinearGradient(colors: [.clear, Color.accentColor.opacity(0.12)],
                                       startPoint: .bottomLeading, endPoint: .topTrailing)
                    }
                    .clipShape(shape)
            }
            .contentShape(shape)
            #if os(tvOS)
            .contentShape(.hoverEffect, shape)
            .hoverEffect(.highlight)
            #endif
        }
        #if os(tvOS)
        .buttonStyle(.borderless)
        .buttonBorderShape(.roundedRectangle(radius: radius))
        .contentShape(.contextMenuPreview, shape)
        #else
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Menu {
                editActions
            } label: {
                Image(systemName: "ellipsis").frame(width: 24, height: 24)
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("编辑存储")
            .padding(10)
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
            .accessibilityHidden(!hovered)
        }
        .onHover { hovered = $0 }
        .help(storage.subtitle)
        #endif
        .contextMenu { editActions }
    }
    @ViewBuilder private var editActions: some View {
        if canEditConnection { Button("编辑连接", systemImage: "slider.horizontal.3", action: edit) }
        Button("重命名", systemImage: "pencil", action: rename)
        Button("移除存储", systemImage: "trash", role: .destructive, action: remove)
    }
}
#endif

struct StorageManagementView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let add: () -> Void
    let edit: (UUID) -> Void
    var onBack: (() -> Void)? = nil
    @State private var browsing: LibraryStorage?
    // Plain Bool drives the push; the value is kept across dismissal so the
    // browser view doesn't collapse to blank during the pop animation.
    @State private var browserShown = false
    @State private var renaming: LibraryStorage?
    @State private var removing: LibraryStorage?
    @State private var name = ""
    var body: some View {
        Group {
            if library.libraryStorages.isEmpty {
                LucentStateView(title: "尚未添加存储", symbol: "externaldrive.badge.plus",
                                message: "添加本地文件夹、网络共享或网盘后选择目录。")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                #if os(macOS)
                ScrollView {
                    LazyVGrid(columns: StorageSourceCard.columns, alignment: .leading, spacing: StorageSourceCard.spacing) {
                        ForEach(library.libraryStorages) { storage in
                            StorageSourceCard(storage: storage, sourceCount: library.fileSources.filter { $0.storageID == storage.id }.count,
                                browse: { browsing = storage; browserShown = true },
                                edit: { edit(storage.id) },
                                rename: { renaming = storage; name = storage.name },
                                remove: { removing = storage })
                        }
                    }
                    .padding(MacSourceLayout.pageInset)
                }
                #else
                List {
                    group("本地", kinds: [.local])
                    group("网络共享", kinds: [.smb, .webDAV])
                    group("网盘", kinds: [.cloud])
                    group("局域网媒体", kinds: [.dlna])
                }
                #endif
            }
        }
        #if !os(macOS)
        .lucentCollectionChrome(title: "存储") {
            // Reached only through import flows; adding storage lives in the
            // config page's storage section header, not here.
        }
        .navigationDestination(isPresented: $browserShown) {
            if let storage = browsing {
                StorageDirectoryBrowser(storageID: storage.id, root: .root)
                    .environmentObject(library).lucentSecondaryPage()
            }
        }
        #else
        .lucentPageTitle("存储").lucentNavigationTitleStyle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            ToolbarItem(placement: .primaryAction) { Button(action: add) { Image(systemName: "plus") }.accessibilityLabel("添加存储") }
        }
        .navigationDestination(isPresented: $browserShown) {
            if let storage = browsing {
                StorageDirectoryBrowser(storageID: storage.id, root: .root)
                    .environmentObject(library)
            }
        }
        #endif
        .alert("重命名存储", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名称", text: $name)
            Button("保存") { if let storage = renaming { library.renameLibraryStorage(storage.id, name: name) }; renaming = nil }
            Button("取消", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("移除存储？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("移除连接及其文件源", role: .destructive) { if let storage = removing { library.removeLibraryStorage(storage.id) }; removing = nil }
        } message: {
            Text("同时移除 \(library.fileSources.filter { $0.storageID == removing?.id }.count) 个文件源。原始文件、观看记录与下载保留。")
        }
    }
    @ViewBuilder private func group(_ title: String, kinds: Set<LibraryStorage.Kind>) -> some View {
        let storages = library.libraryStorages.filter { kinds.contains($0.kind) }
        if !storages.isEmpty {
            Section(title) {
                ForEach(storages) { storage in
                    Button { browsing = storage; browserShown = true } label: {
                        HStack(spacing: 14) {
                            Image(systemName: storage.icon).font(.title2).frame(width: 34)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(storage.name).font(.headline).foregroundStyle(.primary)
                                Text(storage.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text("\(library.fileSources.filter { $0.storageID == storage.id }.count) 个文件源 · \(library.storageConnectionStates[storage.id] ?? "未检查")").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 7).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .contextMenu {
                        Button("浏览与导入", systemImage: "folder") { browsing = storage; browserShown = true }
                        Button("重命名", systemImage: "pencil") { renaming = storage; name = storage.name }
                        if storage.kind != .dlna && storage.kind != .local { Button("编辑连接", systemImage: "slider.horizontal.3") { edit(storage.id) } }
                        Button("移除存储", systemImage: "trash", role: .destructive) { removing = storage }
                    }
                }
            }
        }
    }
}

fileprivate final class StorageDirectorySelection: ObservableObject {
    @Published var selected: [StorageDirectory] = []
    @Published var selectionMode = false
}
fileprivate struct StorageBreadcrumb {
    let title: String
    let goBack: () -> Void
}

struct StorageDirectoryBrowser: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let storageID: UUID
    let root: StorageDirectory
    @State private var trail: [StorageDirectory] = []
    @State private var entries: [StorageDirectory] = []
    @StateObject private var selection: StorageDirectorySelection
    private let ancestors: [StorageBreadcrumb]
    /// Browse-only instances (e.g. from the config page storage cards) hide
    /// the directory-selection import UI entirely.
    private let allowsSelection: Bool
    @State private var child: StorageDirectory?
    private var selected: [StorageDirectory] {
        get { selection.selected }
        nonmutating set { selection.selected = newValue }
    }
    private var selectionMode: Bool {
        get { selection.selectionMode }
        nonmutating set { selection.selectionMode = newValue }
    }
    init(storageID: UUID, root: StorageDirectory, allowsSelection: Bool = true,
         startsInSelectionMode: Bool = false) {
        self.storageID = storageID
        self.root = root
        self.ancestors = []
        self.allowsSelection = allowsSelection
        let selection = StorageDirectorySelection()
        selection.selectionMode = startsInSelectionMode
        _selection = StateObject(wrappedValue: selection)
    }
    fileprivate init(storageID: UUID, root: StorageDirectory,
                     selection: StorageDirectorySelection?, ancestors: [StorageBreadcrumb]) {
        self.storageID = storageID
        self.root = root
        self.ancestors = ancestors
        self.allowsSelection = true
        _selection = StateObject(wrappedValue: selection ?? StorageDirectorySelection())
    }
    @State private var loading = false
    @State private var message: String?
    @State private var showingReview = false
    @State private var playing: MediaItem?
    private var current: StorageDirectory { trail.last ?? root }
    private var directoryContent: some View {
        VStack(spacing: 0) {
            breadcrumbs
            if loading { LucentLoadingView(title: "正在读取目录").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if let message {
                LucentStateView(title: "无法读取目录", symbol: "wifi.exclamationmark", message: message, actionTitle: "重试") { Task { await load() } }
            } else {
                List {
                    // In-list selection toggle so choosing directories is always
                    // reachable, independent of the navigation-bar button.
                    #if os(iOS)
                    if allowsSelection {
                        Section {
                            Button(selectionMode ? "取消选择" : "选择目录", systemImage: selectionMode ? "xmark" : "checkmark.circle") {
                                selectionMode.toggle()
                                if !selectionMode { selected = [] }
                            }
                        }
                    }
                    #endif
                    if selectionMode {
                        Section { directoryRow(current, currentRow: true) }
                    }
                    if entries.isEmpty { Text("此目录为空，或没有可播放的视频").foregroundStyle(.secondary) }
                    ForEach(entries) { entry in
                        if entry.isDirectory { directoryRow(entry) }
                        else {
                            Button { play(entry) } label: {
                                Label(entry.name, systemImage: "play.rectangle").foregroundStyle(.primary).lineLimit(2)
                            }.disabled(selectionMode)
                        }
                    }
                }.lucentDirectoryListStyle()
                #if os(tvOS)
                .scrollClipDisabled()
                .padding(.horizontal, 24)
                #endif
            }
        }
    }

    @ViewBuilder private var directoryPage: some View {
        #if os(tvOS)
        directoryContent
            .modifier(TVSecondaryPageChrome(
                title: LocalizedStringKey(directoryTitle),
                actionTitle: allowsSelection ? (selectionMode ? "取消选择" : "选择目录") : nil,
                actionSize: .regular, matchesSourceTab: true
            ) {
                selectionMode.toggle()
                if !selectionMode { selected = [] }
            })
            .padding(.horizontal, NativeLayout.pageInset)
            .onExitCommand {
                if let parent = ancestors.last { parent.goBack() }
                else { dismiss() }
            }
        #else
        directoryContent
        #endif
    }

    private var directoryTitle: String {
        if !trail.isEmpty { return current.name }
        if !root.path.isEmpty { return root.name }
        return library.libraryStorages.first { $0.id == storageID }?.name ?? "存储"
    }

    var body: some View {
        directoryPage
        .background(LucentUI.page)
        #if os(iOS)
        .lucentCollectionChrome(title: directoryTitle) {
            #if !os(tvOS)
            if child == nil && allowsSelection { Button(selectionMode ? "取消选择" : "选择目录") {
                selectionMode.toggle()
                if !selectionMode { selected = [] }
            }.font(.subheadline) }
            #endif
        }
        #elseif os(macOS)
        .lucentPageTitle(directoryTitle)
        .lucentNavigationTitleStyle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button(selectionMode ? "取消选择" : "选择目录") { selectionMode.toggle(); if !selectionMode { selected = [] } } }
        }
        #endif
        .safeAreaInset(edge: .bottom) {
            if selectionMode {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("已选 \(selected.count) 个目录").font(.subheadline.bold())
                        Text("每个目录将建立一个文件源").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("下一步") { showingReview = true }.buttonStyle(.borderedProminent).disabled(selected.isEmpty)
                }
                .padding(16)
                #if os(tvOS)
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: LucentUI.sectionRadius))
                #else
                .background(LucentUI.panel, in: RoundedRectangle(cornerRadius: LucentUI.sectionRadius))
                #endif
                .padding(12)
            }
        }
        #if !os(macOS)
        .navigationDestination(isPresented: Binding(get: { child != nil }, set: { if !$0 { child = nil } })) {
            if let child {
                StorageDirectoryBrowser(storageID: storageID, root: child, selection: selection,
                    ancestors: ancestors + [.init(title: root.path.isEmpty ? "根目录" : root.name, goBack: { self.child = nil })])
                    .environmentObject(library).lucentSecondaryPage()
            }
        }
        #endif
        .task(id: current.identifier) { await load() }
        #if os(tvOS)
        .navigationDestination(isPresented: $showingReview) {
            DirectoryImportReview(storageID: storageID, directories: selected) {
                showingReview = false; selected = []; selectionMode = false
            }.environmentObject(library)
        }
        #else
        .sheet(isPresented: $showingReview) {
            NavigationStack {
                DirectoryImportReview(storageID: storageID, directories: selected) {
                    showingReview = false; selected = []; selectionMode = false
                }
            }.environmentObject(library)
        }
        #endif
        .discPlaybackCover(item: $playing) { item in
            PlaybackView(item: item).environmentObject(library)
        }
    }
    private var breadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                #if os(tvOS)
                Text((ancestors.map(\.title) + [root.path.isEmpty ? "根目录" : root.name]).joined(separator: " › "))
                #elseif !os(macOS)
                ForEach(Array(ancestors.enumerated()), id: \.offset) { _, ancestor in
                    Button(ancestor.title, action: ancestor.goBack)
                    Image(systemName: "chevron.right").font(.caption2)
                }
                Text(root.path.isEmpty ? "根目录" : root.name)
                #else
                Button(root.path.isEmpty ? "根目录" : root.name) { trail = [] }
                ForEach(Array(trail.enumerated()), id: \.element.id) { index, directory in
                    Image(systemName: "chevron.right").font(.caption2)
                    Button(directory.name) { trail = Array(trail.prefix(index + 1)) }
                }
                #endif
            }.font(.subheadline).foregroundStyle(.secondary).padding(16)
        }
    }
    @ViewBuilder private func directoryRow(_ entry: StorageDirectory, currentRow: Bool = false) -> some View {
        let overlaps = library.overlappingScopes(storageID: storageID, directory: entry)
        let existing = overlaps.first
        let importedLabel: LocalizedStringKey? = existing.map { source in
            overlaps.count > 1 ? "已导入：\(source.name) 等" : "已导入：\(source.name)"
        }
        let covered = selected.contains { LibraryScopePath.contains($0.path, entry.path) }
        #if os(tvOS)
        Button {
            if selectionMode { toggle(entry) }
            else if !currentRow { child = entry }
        } label: {
            HStack(spacing: 12) {
                if selectionMode { Image(systemName: covered ? "checkmark.circle.fill" : "circle") }
                Label(LocalizedStringKey(currentRow ? "选择当前目录" : entry.name), systemImage: "folder")
                Spacer()
                if let importedLabel { Text(importedLabel).font(.caption).foregroundStyle(.secondary) }
                if !selectionMode && !currentRow { Image(systemName: "chevron.right") }
            }
        }
        .disabled(selectionMode && existing != nil)
        .contextMenu {
            if !currentRow { Button("浏览目录", systemImage: "folder") { child = entry } }
        }
        #else
        let selectionColumnWidth: CGFloat = LucentUI.controlSize == 72 ? 64 : 30
        let rowHeight: CGFloat = LucentUI.controlSize == 72 ? 72 : 40
        HStack(spacing: 12) {
            if selectionMode {
                Button { toggle(entry) } label: {
                    Image(systemName: covered ? "checkmark.circle.fill" : "circle").font(.title3)
                        .foregroundStyle(existing == nil ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }.buttonStyle(.plain).disabled(existing != nil)
                    .accessibilityLabel("选择\(entry.name)")
                    .frame(width: selectionColumnWidth, height: rowHeight)
            } else {
                Color.clear.frame(width: selectionColumnWidth, height: rowHeight).accessibilityHidden(true)
            }
            Button {
                if currentRow { if selectionMode { toggle(entry) } }
                else {
                    #if !os(macOS)
                    child = entry
                    #else
                    trail.append(entry)
                    #endif
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "folder").font(.title3)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LocalizedStringKey(currentRow ? "选择当前目录" : entry.name)).foregroundStyle(.primary)
                        if let importedLabel { Text(importedLabel).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if !currentRow { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                }.contentShape(Rectangle())
            }.lucentFormActionStyle()
        }
        #endif
    }
    private func toggle(_ entry: StorageDirectory) {
        guard library.scopeOverlap(storageID: storageID, directory: entry) == nil else { return }
        if selected.contains(where: { $0.identifier == entry.identifier }) { selected.removeAll { $0.identifier == entry.identifier }; return }
        if selected.contains(where: { LibraryScopePath.contains($0.path, entry.path) }) { return }
        selected.removeAll { LibraryScopePath.contains(entry.path, $0.path) }
        selected.append(entry)
    }
    @MainActor private func load() async {
        let requested = current
        loading = true; message = nil; entries = []
        do {
            let values = try await library.storageContents(storageID, directory: requested)
            guard !Task.isCancelled, current.identifier == requested.identifier else { return }
            entries = values
        } catch is CancellationError { return }
        catch {
            guard !Task.isCancelled, current.identifier == requested.identifier else { return }
            message = error.localizedDescription
        }
        loading = false
    }
    private func play(_ entry: StorageDirectory) {
        guard let item = library.scannedStorageItem(storageID: storageID, entry: entry) else { return }
        playing = item
    }
}

private struct DirectoryImportReview: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let storageID: UUID
    let directories: [StorageDirectory]
    let finished: () -> Void
    @State private var names: [String: String] = [:]
    @State private var scanImmediately = true
    @State private var importing = false
    @State private var message: String?
    var body: some View {
        #if os(macOS)
        MacConnectionSheet(title: "导入文件源", cancelTitle: "返回", cancelDisabled: importing,
                           height: min(580, 245 + 64 * CGFloat(directories.count)), cancel: { dismiss() }) {
            fields
        } action: {
            importButton
        }
        #elseif os(tvOS)
        Form { fields }
            .modifier(LucentSettingsPageStyle())
            .scrollClipDisabled()
            .padding(.horizontal, NativeLayout.pageInset + 24)
            .safeAreaInset(edge: .top, spacing: 0) {
                TVSecondaryPageHeader(title: "导入文件源") {
                    importButton
                        .font(.callout)
                        .controlSize(.regular)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
            }
            .ignoresSafeArea(edges: .top)
            .background(TVAmbientBackground())
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .onExitCommand { if !importing { dismiss() } }
        #else
        Form { fields }
            .lucentPageTitle("导入文件源").lucentNavigationTitleStyle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { importButton }
            }
        #endif
    }

    @ViewBuilder private var fields: some View {
        #if os(tvOS)
        Section {
            EmptyView()
        } header: {
            Text("每个目录独立命名、扫描和管理。").foregroundStyle(.secondary)
        }
        #elseif !os(macOS)
        Section { Text("每个目录独立命名、扫描和管理。").foregroundStyle(.secondary) }
        #endif
        ForEach(directories) { directory in
            Section {
                TextField("文件源名称", text: Binding(
                    get: { names[directory.identifier] ?? defaultName(directory) },
                    set: { names[directory.identifier] = $0 }
                ))
                .lucentStandaloneFormRow()
            } header: {
                Text(directory.path.isEmpty ? "根目录" : directory.path)
                    #if os(macOS)
                    .lineLimit(1).truncationMode(.middle)
                    .help(directory.path)
                    #endif
            }
        }
        Section {
            Toggle("导入后立即扫描", isOn: $scanImmediately)
        } footer: {
            #if !os(macOS)
            Text("扫描在后台任务中进行，你可以继续浏览。仅扫描选中的目录及其子目录。")
            #endif
        }
        if let message { Section { Text(message).foregroundStyle(.red) } }
    }

    private var importButton: some View {
        Button(importing ? "正在导入" : "导入 \(directories.count) 个") {
            importing = true
            Task { @MainActor in
                defer { importing = false }
                do {
                    let entries = directories.map { ($0, names[$0.identifier] ?? defaultName($0)) }
                    try await library.importDirectories(storageID: storageID, directories: entries, scanImmediately: scanImmediately)
                    finished()
                } catch { message = error.localizedDescription }
            }
        }
        .disabled(importing || directories.contains {
            (names[$0.identifier] ?? defaultName($0)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })
    }

    private func defaultName(_ directory: StorageDirectory) -> String {
        directory.path.isEmpty ? (library.libraryStorages.first { $0.id == storageID }?.name ?? "全部目录") : directory.name
    }
}
