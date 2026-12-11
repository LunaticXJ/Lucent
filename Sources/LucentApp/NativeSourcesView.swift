#if !os(iOS)
import SwiftUI
#if os(macOS)
import AppKit
#endif

#if os(tvOS)
struct TVSourceSectionTitle: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}
private struct TVSourceChoiceSheet<Choices: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: LocalizedStringKey
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        VStack(spacing: 24) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .vertical) {
                choiceRows.fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    choiceRows
                }
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
            }
            .frame(maxHeight: 540)
        }
        .padding(28)
        .frame(width: 500)
        .onExitCommand { dismiss() }
    }

    private var choiceRows: some View {
        VStack(spacing: 12) { choices() }
            .frame(maxWidth: .infinity)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .padding(8)
    }
}

struct TVSourceEmptySection: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 140)
            .background(LucentUI.panel, in: RoundedRectangle(cornerRadius: LucentUI.sectionRadius))
            .overlay {
                RoundedRectangle(cornerRadius: LucentUI.sectionRadius)
                    .strokeBorder(.primary.opacity(0.24), lineWidth: 1)
            }
    }
}

extension View {
    func tvFileSourceRowSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        return padding(TVSourceCardLabel.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LucentUI.panel, in: shape)
            .contentShape(shape)
            .contentShape(.hoverEffect, shape)
            .hoverEffect(.lift)
    }
}

struct TVSourceCardLabel: View {
    static let inset: CGFloat = 22
    let symbol: String
    let title: Text
    var detail: Text? = nil
    var status: Text? = nil
    var showsChevron = true

    static func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3).frame(width: 44, height: 44)
    }

    var body: some View {
        HStack(spacing: 20) {
            Self.icon(symbol)
            VStack(alignment: .leading, spacing: 6) {
                title.font(.headline).lineLimit(1)
                if let detail {
                    detail.font(.caption).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if let status { status.font(.callout.weight(.medium)) }
            if showsChevron { Image(systemName: "chevron.right").font(.caption) }
        }
        .padding(Self.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif

enum NativeServerKind: String, CaseIterable, Identifiable {
    case emby, jellyfin, plex, fnos, zspace, ugreen
    var id: String { rawValue }
    var embyKind: EmbyServerKind? { EmbyServerKind(rawValue: rawValue) }
    var title: String { embyKind?.title ?? (self == .plex ? "Plex" : "Jellyfin") }
    var asset: String { embyKind?.assetName ?? (self == .plex ? "PlexBrand" : "JellyfinBrand") }
    var port: String { switch self { case .emby, .jellyfin: "8096"; case .plex: "32400"; case .fnos: "8005"; case .zspace: "8021"; case .ugreen: "9443" } }
    #if os(macOS)
    var macMenuIcon: NSImage? {
        Self.macMenuIcon(asset: asset)
    }
    static func macMenuIcon(asset: String) -> NSImage? {
        guard let icon = NSImage(named: asset)?.copy() as? NSImage,
              icon.size.width > 0, icon.size.height > 0 else { return nil }
        let scale = 16 / max(icon.size.width, icon.size.height)
        // macOS menus read the native image size when laying out their rows.
        icon.size = NSSize(width: icon.size.width * scale, height: icon.size.height * scale)
        return icon
    }
    #endif

}

private struct NativeServerEdit: Identifiable, Hashable {
    let id: UUID
    let kind: NativeServerKind
    var existing: UUID?
}

struct NativeSourcesView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var storageManager = false
    @State private var addingStorage = false
    @Binding var configuringLibrary: Bool
    @Binding var chooseServer: Bool
    @State private var pendingServerKind: NativeServerKind?
    @AppStorage("lucent.library.displayName") private var libraryDisplayName = ""
    #if os(macOS)
    @State private var libraryStorageManager = false
    @State private var importStorageChooser = false
    @State private var importStorage: LibraryStorage?
    @State private var importStorageBrowser = false
    @State private var desktopTab: DesktopTab = .library

    private enum DesktopTab {
        case library, servers
    }

    private var desktopSources: some View {
        Group {
            if library.activeProfile?.isChild == true {
                LucentStateView(title: "当前资料不能管理片源", symbol: "lock", message: "请切换至成人资料。")
            } else if desktopTab == .library {
                AggregateLibraryConfigurationView(showLibraryStorageManager: $libraryStorageManager,
                    addStorage: { addingStorage = true }, libraryDisplayName: $libraryDisplayName,
                    editStorage: { id in
                        guard let storage = library.libraryStorages.first(where: { $0.id == id }) else { return }
                        if storage.kind == .cloud { editCloud(id) } else { selectedStorage = storage }
                    }, embedded: true)
                    .environmentObject(library)
            } else {
                let servers = NativeCatalog.all(in: library).filter { $0.id != "library" }
                if servers.isEmpty {
                    LucentStateView(title: "尚未连接影视服务器", symbol: "server.rack")
                        .padding(MacSourceLayout.pageInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: SourceCardLayout.columns, alignment: .leading, spacing: SourceCardLayout.spacing) {
                            ForEach(servers) { server in serverEntry(server) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(MacSourceLayout.pageInset)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .background(LucentUI.page)
        .toolbar {
            if library.activeProfile?.isChild != true {
                ToolbarItem(placement: .principal) {
                    Picker("片源", selection: $desktopTab) {
                        Text("聚合媒体库").tag(DesktopTab.library)
                        Text("影视服务器").tag(DesktopTab.servers)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if desktopTab == .servers {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            ForEach(NativeServerKind.allCases) { kind in
                                Button {
                                    editor = .init(id: UUID(), kind: kind)
                                } label: {
                                    Label {
                                        Text(LocalizedStringKey(kind.title))
                                    } icon: {
                                        if let icon = kind.macMenuIcon {
                                            Image(nsImage: icon)
                                        } else {
                                            Image(systemName: "server.rack")
                                        }
                                    }
                                    .labelStyle(.titleAndIcon)
                                }
                            }
                        } label: {
                            Label("连接影视服务器", systemImage: "plus").labelStyle(.iconOnly)
                        }
                    }
                } else {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Section("添加存储") {
                                storageChoices(select: dispatchStorage)
                                    .labelStyle(.titleAndIcon)
                            }
                            Section {
                                Button("导入文件源", systemImage: "folder.badge.plus") {
                                    importStorage = nil
                                    importStorageChooser = true
                                }
                                .labelStyle(.titleAndIcon)
                            }
                        } label: {
                            Label("添加", systemImage: "plus").labelStyle(.iconOnly)
                        }
                    }
                }
            }
        }
        .onChange(of: configuringLibrary, initial: true) { _, requested in
            guard requested else { return }
            desktopTab = .library
            configuringLibrary = false
        }
        .onChange(of: chooseServer, initial: true) { _, requested in
            if requested { desktopTab = .servers }
        }
    }
    #endif
    #if os(tvOS)
    private struct TelevisionStorageEditorRoute: Hashable {
        let id: UUID
        let kind: LibraryStorage.Kind
    }
    @State private var choosingImportStorage = false
    @State private var televisionImportStorage: LibraryStorage?
    @State private var televisionPendingImportStorage: LibraryStorage?
    @State private var televisionPendingStorageAction: StorageAction?
    @State private var televisionPendingServerKind: NativeServerKind?
    @State private var choosingServerKind = false
    @State private var renamingLibrary = false
    @State private var libraryNameDraft = ""
    #endif
    @State private var managingServerLines: ServerLineRoute?
    @State private var editor: NativeServerEdit?
    @State private var selectedStorage: LibraryStorage?
    @State private var pendingStorage: LibraryStorage?
    @State private var pendingAdd = false
    @State private var removal: NativeCatalog?
    @State private var counts: [UUID: (movies: Int, series: Int)] = [:]
    @State private var countsRevision = UUID()
    @State private var connectionErrors: [UUID: String] = [:]
    @State private var checking: Set<UUID> = []
    let addCloud: () -> Void
    let addDLNA: () -> Void
    let addFolder: () -> Void
    let editCloud: (UUID) -> Void
    let openServerHome: (String) -> Void
    #if os(tvOS)
    private var sourceOverview: some View {
        VStack(alignment: .leading, spacing: 24) {
            if library.activeProfile?.isChild == true {
                LucentStateView(title: "当前资料不能管理片源", symbol: "lock", message: "请切换至成人资料。")
            } else {
                televisionAddSource
                VStack(alignment: .leading, spacing: 16) {
                    TVSourceSectionTitle(title: "聚合媒体库")
                    televisionLibraryCard
                }
                TVSourceSectionTitle(title: "影视服务器")
                serverGrid
            }
        }
    }

    #endif

    var body: some View {
        Group {
            #if os(macOS)
            desktopSources
            #else
            sourceOverview
            #endif
        }
        #if os(tvOS)
        .navigationDestination(item: $managingServerLines) { route in
            ServerLineManagementView(serverID: route.id).environmentObject(library)
        }
        .navigationDestination(isPresented: $configuringLibrary) {
            televisionLibraryConfiguration
        }
        #endif
        #if os(macOS)
        .sheet(item: $managingServerLines) { route in
            NavigationStack {
                ServerLineManagementView(serverID: route.id).environmentObject(library)
            }
            .frame(width: 620, height: 540)
        }
        .sheet(isPresented: $importStorageChooser, onDismiss: {
            if importStorage != nil { importStorageBrowser = true }
        }) {
            NavigationStack {
                Group {
                    if library.libraryStorages.isEmpty {
                        ContentUnavailableView("尚未添加存储", systemImage: "externaldrive")
                    } else {
                        List(library.libraryStorages) { storage in
                            Button {
                                importStorage = storage
                                importStorageChooser = false
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(storage.name)
                                        if !storage.subtitle.isEmpty {
                                            Text(storage.subtitle).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                } icon: { Image(systemName: storage.icon) }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .navigationTitle("选择存储")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { importStorageChooser = false } } }
            }
            .frame(idealWidth: 600, idealHeight: 500)
        }
        .navigationDestination(isPresented: $importStorageBrowser) {
            if let storage = importStorage {
                StorageDirectoryBrowser(storageID: storage.id, root: .root, startsInSelectionMode: true,
                                        onExit: { importStorageBrowser = false })
                    .environmentObject(library)
            }
        }
        .sheet(isPresented: $chooseServer, onDismiss: {
            if let kind = pendingServerKind {
                pendingServerKind = nil
                editor = .init(id: UUID(), kind: kind)
            }
        }) {
            VStack(alignment: .leading, spacing: 12) {
                Text("连接影视服务器").font(.headline)
                ForEach(NativeServerKind.allCases) { kind in
                    Button {
                        pendingServerKind = kind
                        chooseServer = false
                    } label: {
                        Label {
                            Text(LocalizedStringKey(kind.title))
                        } icon: {
                            if let icon = kind.macMenuIcon { Image(nsImage: icon) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(library.activeProfile?.isChild == true)
                }
                Button("取消") { chooseServer = false }.keyboardShortcut(.cancelAction)
            }.padding(24).frame(width: 320)
        }
        #endif
        #if os(tvOS)
        .sheet(isPresented: $choosingServerKind, onDismiss: {
            let kind = televisionPendingServerKind
            televisionPendingServerKind = nil
            if let kind { editor = .init(id: UUID(), kind: kind) }
        }) {
            TVSourceChoiceSheet(title: "连接影视服务器") {
                ForEach(NativeServerKind.allCases) { kind in
                    Button {
                        televisionPendingServerKind = kind
                        choosingServerKind = false
                    } label: {
                        Text(LocalizedStringKey(kind.title)).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .navigationDestination(item: $editor) { route in
            NativeServerEditor(kind: route.kind, existingID: route.existing, onSaved: { countsRevision = UUID() })
                .environmentObject(library)
        }
        #else
        .sheet(item: $editor, onDismiss: { countsRevision = UUID() }) { route in NativeServerEditor(kind: route.kind, existingID: route.existing).environmentObject(library) }
        #endif
        .lucentHierarchicalPresentation(isPresented: $storageManager, onDismiss: {
            if let pendingStorage {
                self.pendingStorage = nil
                if pendingStorage.kind == .cloud { editCloud(pendingStorage.id) }
                else { selectedStorage = pendingStorage }
            }
            else if pendingAdd { pendingAdd = false; addingStorage = true }
        }) {
            Group {
                #if os(tvOS)
                TVSecondaryFormLayout(title: "存储") { storageManagerContent }
                #else
                NavigationStack { storageManagerContent }
                #endif
            }.environmentObject(library).frame(idealWidth: 760, idealHeight: 650)
        }
        #if os(macOS)
        .sheet(isPresented: $addingStorage, onDismiss: {
            if let action = pendingAddStorageAction { pendingAddStorageAction = nil; dispatchStorage(action) }
        }) {
            NavigationStack {
                List {
                    storageChoices { action in
                        pendingAddStorageAction = action
                        addingStorage = false
                    }
                }
                .lucentPageTitle("添加存储")
                .toolbar { Button("完成") { addingStorage = false } }
            }.frame(idealWidth: 600, idealHeight: 500)
        }
        #endif
        #if !os(tvOS)
        .sheet(item: $selectedStorage) { storage in
            storageEditor(storage)
                .frame(idealWidth: 650, idealHeight: 760)
        }
        #endif
        .confirmationDialog("移除此服务器？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), titleVisibility: .visible) {
            Button("移除", role: .destructive) { if let value = removal { remove(value) }; removal = nil }
        }

    }

    #if os(macOS)
    #endif
    @ViewBuilder private func storageEditor(_ storage: LibraryStorage, embedded: Bool = false) -> some View {
        if storage.kind == .smb || storage.kind == .webDAV {
            StorageConnectionEditor(kind: storage.kind == .smb ? .smb : .webDAV,
                existingID: library.libraryStorages.contains(where: { $0.id == storage.id }) ? storage.id : nil,
                close: { selectedStorage = nil }, embedded: embedded)
                .environmentObject(library)
        }
    }

    @ViewBuilder private func storageChoices(select: @escaping (StorageAction) -> Void) -> some View {
        #if os(macOS)
        Button("本地文件夹", systemImage: "folder") { select(.local) }
        #endif
        Button { select(.smb) } label: {
            Label("SMB", systemImage: "externaldrive")
                #if os(tvOS)
                .frame(maxWidth: .infinity)
                #endif
        }
        Button { select(.webDAV) } label: {
            Label("WebDAV", systemImage: "network")
                #if os(tvOS)
                .frame(maxWidth: .infinity)
                #endif
        }
        Button { select(.cloud) } label: {
            Label("网盘", systemImage: "cloud")
                #if os(tvOS)
                .frame(maxWidth: .infinity)
                #endif
        }
        Button { select(.dlna) } label: {
            Label("DLNA", systemImage: "dot.radiowaves.left.and.right")
                #if os(tvOS)
                .frame(maxWidth: .infinity)
                #endif
        }
    }

    #if os(tvOS)
    private var serverGrid: some View {
        let servers = NativeCatalog.all(in: library).filter { $0.id != "library" }
        return Group {
            if servers.isEmpty {
                TVSourceEmptySection(title: "尚未连接影视服务器")
            } else {
                LazyVGrid(columns: SourceCardLayout.columns, alignment: .leading, spacing: SourceCardLayout.spacing) {
                    ForEach(servers) { server in serverEntry(server) }
                }
            }
        }
    }
    #endif

    private func serverEntry(_ server: NativeCatalog) -> some View {
        let id = server.sourceID
        let count = id.flatMap { counts[$0] }
        let connection: ServerSourceCard.Connection
        if id.map({ checking.contains($0) }) == true { connection = .checking }
        else if id.flatMap({ connectionErrors[$0] }) != nil { connection = .unavailable }
        else { connection = count == nil ? .unknown : .connected }

        return ServerSourceCard(
            name: server.name, asset: server.asset,
            accent: server.id.hasPrefix("emby:") ? .green : server.id.hasPrefix("jellyfin:") ? .purple : .orange,
            connection: connection, counts: count, username: username(server)
        ) {
            openServerHome(server.id)
        }
        .task(id: "\(server.id)|\(countsRevision)") {
            await loadCounts(server)
            if let id, !Task.isCancelled { await library.resolveServerUsername(id: id) }
        }
        .contextMenu {
            Button("刷新连接与统计", systemImage: "arrow.clockwise") { Task { await loadCounts(server) } }
                .disabled(connection == .checking)
            Button("编辑", systemImage: "pencil") {
                if let id = server.sourceID { editor = .init(id: UUID(), kind: serverKind(server), existing: id) }
            }
            if let id {
                Button("线路管理", systemImage: "point.3.connected.trianglepath.dotted") {
                    managingServerLines = .init(id: id)
                }
            }
            Button("移除", systemImage: "trash", role: .destructive) { removal = server }
        }
    }

    #if os(tvOS)
    private var televisionAddSource: some View {
        televisionSourceActions {
            Button("配置聚合媒体库", systemImage: "rectangle.stack.badge.plus") {
                configuringLibrary = true
            }
            Button("连接影视服务器", systemImage: "plus") {
                choosingServerKind = true
            }

        }
    }

    private func televisionSourceActions<Actions: View>(@ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 24, content: actions)
            .controlSize(.regular)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .frame(maxWidth: .infinity)
            .focusSection()
    }

    private var televisionLibraryCard: some View {
        let movies = library.localCatalogCards.filter { $0.identity?.seriesName == nil }.count
        let series = library.localCatalogCards.count - movies
        let isConfigured = library.aggregateLibraryConfigured
        let isScanning = library.fileSourceIDs.contains(where: library.isScanningFileSource)
        let cornerRadius = SourceCardLayout.radius
        let shape = RoundedRectangle(cornerRadius: cornerRadius)

        return Button { openServerHome("library") } label: {
            HStack(spacing: 26) {
                VStack(alignment: .leading, spacing: 6 * SourceCardLayout.scale) {
                    HStack(alignment: .top, spacing: 6 * SourceCardLayout.scale) {
                        Text(libraryDisplayName.isEmpty ? "我的媒体库" : libraryDisplayName)
                            .font(.system(size: 36, weight: .semibold))
                        Circle()
                            .fill(isConfigured ? Color.green : Color.gray)
                            .frame(width: 6 * SourceCardLayout.scale, height: 6 * SourceCardLayout.scale)
                            .padding(.top, 4 * SourceCardLayout.scale)
                            .accessibilityLabel(Text(isConfigured ? "已配置" : "未配置"))
                    }
                    // 与服务器卡一致：标题行与统计行之间用 Spacer 撑开，
                    // 统计行贴近卡片底部，仅保留 6×scale 的最小间距。
                    Spacer(minLength: 6 * SourceCardLayout.scale)
                    HStack(spacing: 10 * SourceCardLayout.scale) {
                        Label("\(movies)", systemImage: "film")
                            .accessibilityLabel(Text("电影"))
                            .accessibilityValue(Text("\(movies)"))
                        Label("\(series)", systemImage: "play.rectangle")
                            .accessibilityLabel(Text("剧集"))
                            .accessibilityValue(Text("\(series)"))
                    }
                    .font(.system(size: 11 * SourceCardLayout.scale))
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 20, weight: .semibold))
                        Text("浏览媒体库")
                            .font(.system(size: 23, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                }
                Spacer(minLength: 24)
                televisionPosterFan
            }
            .padding(SourceCardLayout.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LucentUI.panel.clipShape(shape) }
            .contentShape(shape)
            .contentShape(.hoverEffect, shape)
            .hoverEffect(.highlight)
        }
        .buttonStyle(.borderless)
        .buttonBorderShape(.roundedRectangle(radius: cornerRadius))
        // 长按操作与 mac 版聚合媒体库一致；添加存储、导入文件源在配置页内进行。
        .contextMenu {
            Button("配置聚合媒体库", systemImage: "slider.horizontal.3") { configuringLibrary = true }
            Button("重命名", systemImage: "pencil") {
                libraryNameDraft = libraryDisplayName.isEmpty ? "我的媒体库" : libraryDisplayName
                renamingLibrary = true
            }
            Button("刷新媒体库", systemImage: "arrow.clockwise") {
                for id in library.fileSourceIDs where library.isFileSourceIncluded(id) { library.refreshFileSource(id) }
            }
            .disabled(isScanning)
            Button("重试待匹配", systemImage: "arrow.triangle.2.circlepath") { library.retryLocalLibraryProcessing() }
        }
        .alert("重命名聚合媒体库", isPresented: $renamingLibrary) {
            TextField("名称", text: $libraryNameDraft, prompt: lucentFieldPrompt("名称", required: true))
            Button("保存") { libraryDisplayName = libraryNameDraft }
            Button("取消", role: .cancel) { }
        }
    }

    /// 参考样式里的三张倾斜海报占位卡：纯装饰，不参与焦点与无障碍。
    private var televisionPosterFan: some View {
        ZStack {
            televisionPosterPlaceholder(
                tint: Color(red: 0.13, green: 0.19, blue: 0.30),
                rotation: -10, offsetX: -80
            )
            televisionPosterPlaceholder(
                tint: Color(red: 0.36, green: 0.51, blue: 0.68),
                rotation: -2, offsetX: 0
            )
            televisionPosterPlaceholder(
                tint: Color(red: 0.72, green: 0.42, blue: 0.22),
                rotation: 9, offsetX: 80
            )
        }
        .frame(width: 284, height: 196)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func televisionPosterPlaceholder(tint: Color, rotation: Double, offsetX: CGFloat) -> some View {
        VStack(spacing: 0) {
            Circle()
                .fill(.white.opacity(0.30))
                .frame(width: 52, height: 52)
                .padding(.top, 20)
            Spacer(minLength: 0)
            televisionPosterMountains
                .fill(Color.black.opacity(0.32))
                .frame(width: 130, height: 66)
            VStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.60)).frame(width: 80, height: 6)
                RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.32)).frame(width: 56, height: 6)
            }
            .padding(.bottom, 17)
        }
        .frame(width: 130, height: 182)
        .background(
            LinearGradient(colors: [tint, tint.opacity(0.82)],
                           startPoint: .top, endPoint: .bottom)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .rotationEffect(.degrees(rotation))
        .offset(x: offsetX)
    }

    private var televisionPosterMountains: Path {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: 66))
        path.addLine(to: CGPoint(x: 40, y: 14))
        path.addLine(to: CGPoint(x: 76, y: 66))
        path.move(to: CGPoint(x: 54, y: 66))
        path.addLine(to: CGPoint(x: 94, y: 0))
        path.addLine(to: CGPoint(x: 130, y: 66))
        path.closeSubpath()
        return path
    }

    private var televisionLibraryConfiguration: some View {
        ScrollView {
            VStack(spacing: 0) {
                TVSecondaryPageHeader(title: "聚合媒体库", horizontalInset: 0) { EmptyView() }
                VStack(spacing: 24) {
                    televisionSourceActions {
                        Button("添加存储", systemImage: "externaldrive.badge.plus") {
                            guard !addingStorage, selectedStorage == nil else { return }
                            televisionPendingStorageAction = nil
                            addingStorage = true
                        }
                        Button("导入文件源", systemImage: "folder.badge.plus") { choosingImportStorage = true }
                    }
                    AggregateLibraryOverview(manageStorage: { storageManager = true }, importSource: { choosingImportStorage = true },
                                             editStorage: { storage in
                        if storage.kind == .cloud { editCloud(storage.id) }
                        else { selectedStorage = storage }
                    })
                    // 不加水平内缩：与来源页影视服务器网格同一可用宽度，
                    // 自适应列宽计算一致，存储卡片与服务器卡片同尺寸。
                    .padding(.bottom, 24)
                }
            }
        }
        .scrollClipDisabled()
        .ignoresSafeArea(edges: .top)
        .background(TVAmbientBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .frame(maxWidth: LucentUI.sourceContentWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, NativeLayout.pageInset)
        .sheet(isPresented: $addingStorage, onDismiss: {
            let action = televisionPendingStorageAction
            televisionPendingStorageAction = nil
            if let action { dispatchStorage(action) }
        }) {
            TVSourceChoiceSheet(title: "添加存储") {
                storageChoices { action in
                    guard addingStorage, televisionPendingStorageAction == nil else { return }
                    televisionPendingStorageAction = action
                    addingStorage = false
                }
                .labelStyle(.titleOnly)
            }
        }
        .navigationDestination(item: Binding<TelevisionStorageEditorRoute?>(
            get: { selectedStorage.map { TelevisionStorageEditorRoute(id: $0.id, kind: $0.kind) } },
            set: { if $0 == nil { closeTelevisionStorageEditor() } }
        )) { route in
            StorageConnectionEditor(kind: route.kind == .smb ? .smb : .webDAV,
                existingID: library.libraryStorages.contains(where: { $0.id == route.id }) ? route.id : nil,
                close: closeTelevisionStorageEditor, embedded: true)
                .environmentObject(library)
        }
        .sheet(isPresented: $choosingImportStorage, onDismiss: {
            let storage = televisionPendingImportStorage
            televisionPendingImportStorage = nil
            if let storage { televisionImportStorage = storage }
        }) {
            TVSourceChoiceSheet(title: "选择存储") {
                if library.libraryStorages.isEmpty {
                    Text("尚未添加存储").foregroundStyle(.secondary)
                }
                ForEach(library.libraryStorages) { storage in
                    Button {
                        televisionPendingImportStorage = storage
                        choosingImportStorage = false
                    } label: {
                        Text(storage.name).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { televisionImportStorage != nil },
            set: { if !$0 { televisionImportStorage = nil } }
        )) {
            if let storage = televisionImportStorage {
                StorageDirectoryBrowser(storageID: storage.id, root: .root, startsInSelectionMode: true,
                                        onExit: { televisionImportStorage = nil })
                    .environmentObject(library)
            }
        }
    }
    private func closeTelevisionStorageEditor() {
        televisionPendingStorageAction = nil
        pendingAdd = false
        addingStorage = false
        selectedStorage = nil
    }
    #endif

    private var storageManagerContent: some View {
        StorageManagementView(add: { pendingAdd = true; storageManager = false }, edit: { id in
            pendingStorage = library.libraryStorages.first { $0.id == id }; storageManager = false
        })
    }
    private enum StorageAction { case local, smb, webDAV, cloud, dlna }
    #if os(macOS)
    @State private var pendingAddStorageAction: StorageAction?
    #endif
    private func dispatchStorage(_ action: StorageAction) {
        switch action {
        case .local: addFolder()
        case .cloud: addCloud()
        case .dlna: addDLNA()
        case .smb, .webDAV:
            // New storage uses a transient identity and the same editor as existing connections.
            selectedStorage = .init(id: UUID(), name: "", subtitle: "", kind: action == .smb ? .smb : .webDAV)
        }
    }
    private func loadCounts(_ value: NativeCatalog) async {
        guard let id = value.sourceID, !checking.contains(id) else { return }
        checking.insert(id); connectionErrors[id] = nil
        defer { checking.remove(id) }
        do {
            if let source = library.embySources.first(where: { $0.id == id }), let token = try KeychainPasswordStore.embyToken(for: id) {
                counts[id] = try await EmbyClient.mediaCounts(source: source, token: token)
            } else if let source = library.jellyfinSources.first(where: { $0.id == id }), let token = try KeychainPasswordStore.jellyfinToken(for: id) {
                counts[id] = try await JellyfinClient.mediaCounts(source: source, token: token)
            } else if let source = library.plexSources.first(where: { $0.id == id }), let token = try KeychainPasswordStore.plexToken(for: id) {
                counts[id] = try await PlexClient.mediaCounts(source: source, token: token)
            } else {
                throw URLError(.userAuthenticationRequired)
            }
        } catch {
            if !Task.isCancelled { connectionErrors[id] = error.localizedDescription }
        }
    }
    private func serverKind(_ value: NativeCatalog) -> NativeServerKind {
        if value.id.hasPrefix("plex:") { return .plex }
        if value.id.hasPrefix("jellyfin:") { return .jellyfin }
        return library.embySources.first { $0.id == value.sourceID }.flatMap { NativeServerKind(rawValue: $0.kind.rawValue) } ?? .emby
    }
    private func username(_ value: NativeCatalog) -> String? {
        if let source = library.embySources.first(where: { $0.id == value.sourceID }) { return source.username }
        if let source = library.jellyfinSources.first(where: { $0.id == value.sourceID }) { return source.username }
        return library.plexSources.first(where: { $0.id == value.sourceID })?.username
    }
    private func remove(_ value: NativeCatalog) {
        guard let id = value.sourceID else { return }
        if value.id.hasPrefix("emby:") { library.removeEmby(id: id) }
        else if value.id.hasPrefix("jellyfin:") { library.removeJellyfin(id: id) }
        else { library.removePlex(id: id) }
    }
}

struct NativeServerEditor: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let kind: NativeServerKind
    var existingID: UUID?
    var onSaved: () -> Void = {}
    @State private var draft = ServerAddressDraft()
    @State private var username = ""
    @State private var password = ""
    @State private var token = ""
    @State private var userID = ""
    @State private var usesToken = false
    @State private var busy = false
    @State private var error: String?
    #if os(macOS)
    @State private var authorizationTask: Task<Void, Never>?
    @State private var authorizing = false
    @State private var authorizationPIN: PlexPIN?
    #endif

    private var defaultPort: String { draft.usesHTTPS ? "443" : kind.port }

    private var protocolSelection: Binding<Bool> {
        Binding(get: { draft.usesHTTPS }, set: { usesHTTPS in
            guard draft.usesHTTPS != usesHTTPS else { return }
            let port = draft.port.trimmingCharacters(in: .whitespacesAndNewlines)
            let usesDefaultPort = port.isEmpty || port == defaultPort
            draft.usesHTTPS = usesHTTPS
            if usesDefaultPort { draft.port = defaultPort }
        })
    }

    @ViewBuilder var body: some View {
        #if os(tvOS)
        TVSecondaryFormLayout(title: existingID == nil ? "连接影视服务器" : "编辑影音服务器",
                              illustrationAsset: kind.asset, cancel: { dismiss() }, cancelDisabled: busy) { televisionForm }
        #else
        form
        #endif
    }

    #if os(tvOS)
    private var televisionForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LucentFormField("服务器") {
                    Text(kind.title)
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background(.regularMaterial, in: Capsule())
                }
                LucentFormField("名称") {
                    TextField("名称", text: $draft.name, prompt: lucentFieldPrompt("名称", required: false))
                }
                LucentFormField("协议") {
                    ServerProtocolControl(selection: protocolSelection)
                }
                LucentFormField("服务器地址") {
                    TextField("服务器地址", text: $draft.host, prompt: lucentFieldPrompt("服务器地址", required: true))
                }
                LucentFormField("路径") { TextField("路径", text: $draft.path, prompt: lucentFieldPrompt("路径", required: false)) }
                LucentFormField("端口号") {
                    TextField("端口号", text: $draft.port, prompt: lucentFieldPrompt("端口号", required: false))
                }
                if kind != .plex {
                    LucentFormField("使用访问令牌") {
                        Picker("使用访问令牌", selection: $usesToken) {
                            Text("关闭").tag(false)
                            Text("开启").tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(maxWidth: .infinity)
                    }
                }
                if usesToken || kind == .plex {
                    LucentFormField("访问令牌") {
                        SecureField("访问令牌", text: $token, prompt: lucentFieldPrompt("访问令牌", required: existingID == nil))
                    }
                    if kind.embyKind != nil && existingID == nil {
                        LucentFormField("用户 ID") { TextField("用户 ID", text: $userID, prompt: lucentFieldPrompt("用户 ID", required: true)) }
                    }
                } else {
                    LucentFormField("用户名") { TextField("用户名", text: $username, prompt: lucentFieldPrompt("用户名", required: existingID == nil)) }
                    LucentFormField("密码") {
                        SecureField("密码", text: $password, prompt: lucentFieldPrompt("密码", required: false))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .privacySensitive()
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
                if busy { ProgressView("正在连接") }
                LabeledContent {
                    TVConnectionSubmitButton(title: existingID == nil ? "添加" : "保存", action: save)
                        .disabled(busy || draft.address == nil)
                } label: {
                    EmptyView()
                }
            }
            .font(.callout)
            .padding(.top, 12)
            .padding(.bottom, 30)
        }
        // Give the native focus effect space outside the scroll view's content bounds.
        .scrollClipDisabled()
        .padding(.horizontal, 24)
        .lucentTextInput()
        .autocorrectionDisabled()
        .onChange(of: draft.host) { _, _ in draft.absorbPastedAddress() }
        .task { load() }
    }
    #else
    private var form: some View {
            MacConnectionSheet(title: LocalizedStringKey("\(existingID == nil ? "添加" : "编辑") \(kind.title)"),
                               cancelDisabled: busy, cancel: { dismiss() }) {
                Section {
                    TextField("名称", text: $draft.name, prompt: lucentFieldPrompt("名称", required: false))
                }
                Section("服务器地址") {
                    TextField("主机", text: $draft.host, prompt: lucentFieldPrompt("主机", required: true))
                    TextField("路径", text: $draft.path, prompt: lucentFieldPrompt("路径", required: false))
                    TextField("端口号", text: $draft.port, prompt: lucentFieldPrompt("端口号", required: false))
                    ServerProtocolControl(selection: protocolSelection)
                }
                Section("登录") {
                    if kind != .plex { Toggle("使用访问令牌", isOn: $usesToken) }
                    #if os(macOS)
                    if kind == .plex {
                        Button(authorizing ? "正在等待 Plex 授权" : "使用 Plex 账户授权") { authorizePlex() }
                            .disabled(authorizing)
                        if let pin = authorizationPIN {
                            Text("授权码：\(pin.code)").font(.headline.monospaced()).textSelection(.enabled)
                            Link("打开 Plex 授权页面", destination: URL(string: "https://plex.tv/link")!)
                            Button("取消授权") { authorizationTask?.cancel(); authorizing = false; authorizationPIN = nil }
                        }
                    }
                    #endif
                    if usesToken || kind == .plex {
                        SecureField("访问令牌", text: $token, prompt: lucentFieldPrompt("访问令牌", required: existingID == nil))
                        if kind.embyKind != nil && existingID == nil { TextField("用户 ID", text: $userID, prompt: lucentFieldPrompt("用户 ID", required: true)) }
                    } else {
                        TextField("用户名", text: $username, prompt: lucentFieldPrompt("用户名", required: existingID == nil))
                        LabeledContent("密码") {
                            LucentPasswordInput(text: $password, visible: $draft.showsPassword)
                        }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                if busy { ProgressView("正在连接") }
            } action: {
                Button(busy ? "正在连接" : existingID == nil ? "添加" : "保存", action: save)
                    .disabled(busy || draft.address == nil)
            }
                .autocorrectionDisabled()
                .onChange(of: draft.host) { _, _ in draft.absorbPastedAddress() }
                .task { load() }
                .onDisappear { authorizationTask?.cancel() }
    }
    private func authorizePlex() {
        authorizationTask?.cancel(); authorizing = true; error = nil
        authorizationTask = Task { @MainActor in
            defer { authorizing = false }
            do {
                let pin = try await PlexAuthClient.createPIN()
                try Task.checkCancellation()
                authorizationPIN = pin
                let received = try await PlexAuthClient.waitForToken(pin: pin)
                try Task.checkCancellation()
                token = received; authorizationPIN = nil
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    #endif
    private func load() {
        if let source = library.embySources.first(where: { $0.id == existingID }) {
            draft = .init(address: source.baseAddress, name: source.name)
            if draft.path == "/emby/" { draft.path = "" }
            username = source.username ?? ""
            usesToken = username.isEmpty; userID = source.userID
        } else if let source = library.jellyfinSources.first(where: { $0.id == existingID }) {
            draft = .init(address: source.baseAddress, name: source.name); username = source.username ?? ""
            usesToken = username.isEmpty
        } else if let source = library.plexSources.first(where: { $0.id == existingID }) {
            draft = .init(address: source.baseAddress, name: source.name); usesToken = true
        } else {
            draft.usesHTTPS = kind == .ugreen
            draft.port = defaultPort
        }
    }
    private func save() {
        guard let address = draft.address else { return }
        busy = true; error = nil
        Task {
            defer { busy = false }
            var savedID: UUID?
            if let existingID {
                savedID = await library.updateServerAddress(id: existingID, address: address, replacementToken: (usesToken || kind == .plex) ? token : nil,
                    username: usesToken ? nil : username, password: password)
            } else if let embyKind = kind.embyKind {
                let saved = usesToken ? await library.addEmby(address: address, token: token, userID: userID, kind: embyKind) : await library.addEmby(address: address, username: username, password: password, kind: embyKind)
                if saved { savedID = library.embySources.last?.id }
            } else if kind == .jellyfin {
                let saved = usesToken ? await library.addJellyfin(address: address, token: token) : await library.addJellyfin(address: address, username: username, password: password)
                if saved { savedID = library.jellyfinSources.last?.id }
            } else if await library.addPlex(address: address, token: token) { savedID = library.plexSources.last?.id }
            if let savedID {
                library.renameServer(id: savedID, name: draft.name)
                onSaved()
                dismiss()
            }
            else { error = library.errorMessage ?? "连接失败"; library.errorMessage = nil }
        }
    }
}
#endif
