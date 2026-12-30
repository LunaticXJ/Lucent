import SwiftUI
#if os(tvOS)
import TVServices
#endif
#if os(iOS) || os(tvOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum AppSettingsAction {
    case profiles, trakt
}



struct AppSettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Binding var sortSelection: String
    @Binding var filterSelection: String
    let onAction: (AppSettingsAction) -> Void
    let onSelectProfile: (UUID) -> Void
    @AppStorage("lucent.library.autoScanInterval") private var autoScanInterval = 86_400.0
    #if !os(tvOS)
    @AppStorage("lucent.appearance.theme") private var appearance = "system"
    #endif
    @AppStorage("lucent.home.collapseDock") private var collapseDock = true
    @AppStorage("lucent.playback.atmosLayout") private var atmosLayout = "5.1.2"
    @AppStorage("lucent.skip.introMode") private var introMode = MobileSkipRule.defaultMode("lucent.skip.introMode")
    @AppStorage("lucent.skip.creditsMode") private var creditsMode = MobileSkipRule.defaultMode("lucent.skip.creditsMode")
    @AppStorage("lucent.player.controlsAutoHideDelay") private var controlsAutoHideDelay = 3.0
    @AppStorage("lucent.player.preciseSeek") private var preciseSeek = false
    @AppStorage(PlaybackBufferPolicy.key) private var bufferPolicy = PlaybackBufferPolicy.automatic
    @AppStorage("lucent.player.seekPreview") private var seekPreviewEnabled = true
    @AppStorage("lucent.player.seekInterval") private var seekInterval = 10.0
    @AppStorage("lucent.player.showRemainingTime") private var showRemainingTime = false
    @AppStorage("lucent.player.videoScaleMode") private var videoScaleMode = VideoScaleMode.fit.rawValue
    @State private var metadataTokenInput = ""
    @State private var metadataTokenConfigured = false
    @State private var metadataTokenStatus: String?
    @State private var matchingItem: MediaItem?
    @State private var purgeStatus: String?
    @AppStorage(NetworkUsagePolicy.playbackKey) private var cellularPlayback = true
    @AppStorage(NetworkUsagePolicy.syncKey) private var cellularSync = false
    @AppStorage(NetworkUsagePolicy.downloadKey) private var cellularDownloads = false

    private var unmatchedItems: [MediaItem] {
        library.localLibraryItems.filter { $0.metadata == nil && $0.missingSince == nil }
    }

    private var scanningSources: Bool {
        library.fileSourceIDs.contains(where: library.isScanningFileSource) || !library.scanningFolders.isEmpty || !library.scanningSMBSources.isEmpty ||
        !library.scanningWebDAVSources.isEmpty || !library.scanningCloudSources.isEmpty
    }

    #if os(macOS)
    private enum MacCategory: String, CaseIterable {
        case language = "语言", appearance = "外观"
        case playback = "播放", danmaku = "弹幕"
        case library = "聚合媒体库", downloads = "下载管理", storage = "缓存与存储"
        case profiles = "观看资料", sync = "同步与服务"

        static let general: [Self] = [.language, .appearance]
        static let viewing: [Self] = [.playback, .danmaku]
        static let content: [Self] = [.library, .downloads, .storage]
        static let account: [Self] = [.profiles, .sync]
    }

    @State private var category: MacCategory = .language

    private var macPreferences: some View {
        HStack(spacing: 0) {
            List(selection: Binding<MacCategory?>(get: { category }, set: { if let value = $0 { category = value } })) {
                Section("通用") { ForEach(MacCategory.general, id: \.self, content: macCategoryRow) }
                Section("观看体验") { ForEach(MacCategory.viewing, id: \.self, content: macCategoryRow) }
                Section("内容与存储") { ForEach(MacCategory.content, id: \.self, content: macCategoryRow) }
                Section("账户与同步") {
                    ForEach(MacCategory.account.filter { $0 != .sync || library.activeProfile?.isChild != true }, id: \.self, content: macCategoryRow)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 226)
            .background(.regularMaterial, ignoresSafeAreaEdges: .top)
            Divider()
                .ignoresSafeArea(.container, edges: .top)
            NavigationStack {
                macCategoryContent.id(category)
                    .navigationTitle(LocalizedStringKey(category.rawValue))
                    .lucentNavigationTitleStyle()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(LucentUI.page, ignoresSafeAreaEdges: .top)
        }
        .frame(width: 820, height: 580)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .onChange(of: library.activeProfile?.isChild) { _, isChild in
            if isChild == true, category == .sync { category = .profiles }
        }
    }

    @ViewBuilder private var macCategoryContent: some View {
        switch category {
        case .appearance: appearancePage
        case .language: LocalizationSettingsView()
        case .library: libraryPage
        case .playback: playbackPage
        case .danmaku: PlaybackServicesView()
        case .downloads: DownloadManagementView()
        case .storage: CacheSettingsView(embedded: true)
        case .profiles: profilesPage
        case .sync: if library.activeProfile?.isChild != true { syncPage }
        }
    }

    private func macCategoryRow(_ item: MacCategory) -> some View {
        Text(LocalizedStringKey(item.rawValue)).tag(item)
    }
    #endif

    var body: some View {
        Group {
        #if os(macOS)
        macPreferences
        #else
        Form {
            Section("通用") {
                NavigationLink { settingsDestination("语言", symbol: "globe", help: "选择界面、元数据、字幕和音轨语言。") { LocalizationSettingsView() } } label: {
                    settingsRow("语言", icon: "globe")
                }
                NavigationLink { settingsDestination("外观", symbol: "circle.lefthalf.filled", help: appearanceHelp) { appearancePage } } label: {
                    settingsRow("外观", icon: "circle.lefthalf.filled")
                }
            }
            Section("观看体验") {
                NavigationLink { settingsDestination("播放", symbol: "play.rectangle", help: "调整播放控制、画面和音频输出。") { playbackPage } } label: {
                    settingsRow("播放", icon: "play.rectangle")
                }
                NavigationLink { settingsDestination("弹幕", symbol: "d.circle", help: "管理弹幕服务器与屏蔽词。") { PlaybackServicesView() } } label: {
                    // Matches the player's danmaku tool button.
                    settingsRow("弹幕", icon: "d.circle")
                }
            }
            Section("内容与存储") {
                #if os(iOS)
                NavigationLink { cellularNetworkPage.lucentSecondaryPage() } label: {
                    settingsRow("移动网络", icon: "antenna.radiowaves.left.and.right")
                }
                #endif
                NavigationLink { settingsDestination("聚合媒体库", symbol: "rectangle.stack", help: "设置扫描频率并管理影片资料。") { libraryPage } } label: {
                    settingsRow("聚合媒体库", icon: "rectangle.stack")
                }
                #if os(iOS)
                NavigationLink { DownloadManagementView().lucentSecondaryPage() } label: {
                    settingsRow("下载管理", icon: "arrow.down.circle")
                }
                #endif
                NavigationLink { settingsDestination("缓存与存储", symbol: "internaldrive", help: "查看缓存占用并调整容量上限。") { CacheSettingsView(embedded: true) } } label: {
                    settingsRow("缓存与存储", icon: "internaldrive")
                }
            }
            Section("账户与同步") {
                NavigationLink { settingsDestination("观看资料", symbol: "person.crop.circle", help: "选择或管理观看资料。") { profilesPage } } label: {
                    settingsRow("观看资料", icon: "person.crop.circle")
                }
                if library.activeProfile?.isChild != true {
                    NavigationLink { settingsDestination("同步与服务", symbol: "arrow.triangle.2.circlepath", help: "管理同步与外部服务。") { syncPage } } label: {
                        settingsRow("同步与服务", icon: "arrow.triangle.2.circlepath")
                    }
                }
            }
        }
        .modifier(LucentSettingsPageStyle())
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.visible, for: .tabBar)
        #else
        .lucentPageTitle("设置")
        #endif
        .lucentTabRoot()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #endif
        }
        .onAppear {
            metadataTokenConfigured = !((try? KeychainPasswordStore.userMetadataToken()) ?? "").isEmpty
        }
        .sheet(item: $matchingItem) { item in
            MetadataMatchView(item: item).environmentObject(library)
        }
    }

    @ViewBuilder
    private func settingsDestination<Content: View>(_ title: String, symbol: String,
                                                    help: LocalizedStringKey,
                                                    @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(tvOS)
        TVSettingsLayout(title: title, symbol: symbol, initialHelp: help, content: content)
            .formStyle(.grouped)
            .modifier(TVSecondaryPageChrome(title: LocalizedStringKey(title), actionSize: .regular,
                                            matchesSourceTab: true, showsTitle: false))
        #else
        content().lucentSecondaryPage()
        #endif
    }

    private func settingsRow(_ title: String, icon: String) -> some View {
        LucentSettingsRow(title: LocalizedStringKey(title), icon: icon)
    }

    private func settingsPage<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        Form(content: content)
            .modifier(LucentSettingsPageStyle())
            .lucentPageTitle(title).lucentNavigationTitleStyle()
    }

    private var appearanceHelp: LocalizedStringKey {
        #if os(tvOS)
        "更换图标"
        #else
        "调整主题与首页外观。"
        #endif
    }

    private var appearancePage: some View {
        settingsPage("外观") {
            #if !os(tvOS)
            Section {
                LucentSettingsPicker("主题", selection: $appearance, value: Text(LocalizedStringKey(appearance == "dark" ? "深色" : appearance == "light" ? "浅色" : "跟随系统")), prefersInitialFocus: true) {
                    Text("跟随系统").tag("system")
                    Text("深色").tag("dark")
                    Text("浅色").tag("light")
                }
                .tvSettingHelp("主题", "选择浅色、深色或跟随系统。")
                .pickerStyle(.menu)
            } header: { Text("外观") }
            #endif
            AppIconSettingsSection()
            #if os(iOS)
            Section("首页") {
                Toggle("滚动时收起底栏", isOn: $collapseDock)
            }
            #endif
        }
    }

    private var playbackPage: some View {
        settingsPage("播放") {
            #if os(iOS)
            Section {
                Toggle("播放光盘转场", isOn: Binding(
                    get: { UserDefaults.standard.object(forKey: "lucent.playback.discTransition") as? Bool ?? true },
                    set: { UserDefaults.standard.set($0, forKey: "lucent.playback.discTransition") }))
                    .tvFirstSetting()
            }
            #endif
            Section("播放控制") {
                #if os(iOS)
                NavigationLink("播放手势") { PlaybackGestureSettings().lucentSecondaryPage() }
                #elseif os(macOS)
                MacSettingsSheetLink("进度记忆") { PlaybackProgressSettings() }
                #endif
                #if !os(macOS)
                NavigationLink("进度记忆") { settingsDestination("进度记忆", symbol: "clock.arrow.circlepath", help: "设置保存进度和标记看完的时机。") { PlaybackProgressSettings() } }
                    .tvSettingHelp("进度记忆", "设置何时保存续播点和标记已看完。")
                #endif
                Toggle("拖动进度预览", isOn: $seekPreviewEnabled)
                    #if os(tvOS)
                    .tvFirstSetting()
                    #endif
                    .tvSettingHelp("拖动进度预览", "调整播放进度时，显示目标时间附近的画面预览。")
                Toggle("精确跳转", isOn: $preciseSeek)
                    .tvSettingHelp("精确跳转", "快进、快退和拖动时优先定位到目标时间，可能增加等待。适用于 MPV 和系统播放器。")
                LucentSettingsPicker("缓冲策略", selection: $bufferPolicy, value: Text(LocalizedStringKey(bufferPolicy.title))) {
                    ForEach(PlaybackBufferPolicy.allCases, id: \.self) { policy in
                        Text(LocalizedStringKey(policy.title)).tag(policy)
                    }
                }
                .tvSettingHelp("缓冲策略", "控制远程文件预读和 MPV 点播缓冲。移动网络限制预读，切换影片后生效。")
                .pickerStyle(.menu)
                LucentSettingsPicker("自动隐藏控制栏", selection: $controlsAutoHideDelay, value: controlsAutoHideDelay == 0 ? Text("不自动隐藏") : Text("\(Int(controlsAutoHideDelay)) 秒")) {
                    Text("3 秒").tag(3.0)
                    Text("5 秒").tag(5.0)
                    Text("8 秒").tag(8.0)
                    Text("不自动隐藏").tag(0.0)
                }
                .tvSettingHelp("自动隐藏控制栏", "播放期间没有操作时，控制栏会在指定时间后收起。")
                .pickerStyle(.menu)
                LucentSettingsPicker("快进 / 快退间隔", selection: $seekInterval, value: Text("\(Int(seekInterval)) 秒")) {
                    ForEach([5.0, 10.0, 15.0, 30.0], id: \.self) { seconds in
                        Text("\(Int(seconds)) 秒").tag(seconds)
                    }
                }
                .tvSettingHelp("快进 / 快退间隔", "设置每次快进或快退跳过的时长。")
                .pickerStyle(.menu)
                Toggle("显示剩余时长", isOn: $showRemainingTime)
                    .tvSettingHelp("显示剩余时长", "播放进度条显示距离片尾还有多久。")
            }
            Section {
                LucentSettingsPicker("画面缩放", selection: $videoScaleMode, value: Text(LocalizedStringKey(VideoScaleMode(rawValue: videoScaleMode)?.title ?? VideoScaleMode.fit.title))) {
                    ForEach(VideoScaleMode.allCases, id: \.rawValue) { mode in
                        Text(LocalizedStringKey(mode.title)).tag(mode.rawValue)
                    }
                }
                .tvSettingHelp("画面缩放", "选择保留原比例、拉伸或裁切画面。")
                .pickerStyle(.menu)
            } header: { Text("画面") }
            Section {
                SkipModePicker(title: "默认片头跳过方式", selection: $introMode)
                SkipModePicker(title: "默认片尾跳过方式", selection: $creditsMode)
            }
            Section {
                LucentSettingsPicker("扬声器布局", selection: $atmosLayout, value: Text(verbatim: atmosLayout)) {
                    ForEach(["5.1.2", "5.1.4", "7.1.2", "7.1.4", "9.1.6"], id: \.self) { layout in
                        Text(layout).tag(layout)
                    }
                }
                .tvSettingHelp("扬声器布局", "需片源与音频设备支持。")
                .pickerStyle(.menu)
            } header: { Text("音频输出") } footer: {
                TVSettingsFormFooter("需片源与音频设备支持。")
            }
        }
    }

    private var metadataSection: some View {
        Section {
            LabeledContent("自定义 TMDB", value: metadataTokenConfigured ? "令牌已配置".lucentLocalized : "尚未配置".lucentLocalized)
            SecureField("API 密钥或读取令牌", text: $metadataTokenInput, prompt: lucentFieldPrompt("API 密钥或读取令牌", required: false))
                    .tvSettingHelp("TMDB 令牌", "填写 TMDB 凭据，用于匹配影片资料和图片。")
                .lucentStandaloneFormRow()
                .textContentType(.password).privacySensitive()
                .autocorrectionDisabled().lucentTextInput()
            Button("保存令牌") { saveMetadataToken() }
                    .tvSettingHelp("保存令牌", "保存当前 TMDB 凭据，并重试获取媒体资料。")
                .foregroundStyle(.primary)
                .disabled(metadataTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let metadataTokenStatus {
                Text(metadataTokenStatus.lucentLocalized).font(.subheadline).foregroundStyle(.secondary)
            }
        } header: { Text("在线元数据") } footer: {
            Text("直连失败时自动使用备用服务 tmdb.398000.xyz。该服务可读取查询内容与 TMDB 凭据。")
        }
    }

    private func saveMetadataToken() {
        let value = metadataTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        do {
            try KeychainPasswordStore.setMetadataToken(value)
            metadataTokenInput = ""
            metadataTokenConfigured = true
            metadataTokenStatus = "已保存，正在处理媒体库资料与图片。"
            library.retryLocalLibraryProcessing()
        } catch {
            metadataTokenStatus = "保存失败：请检查系统钥匙串权限。"
        }
    }

    private var libraryPage: some View {
        settingsPage("聚合媒体库") {
            if library.activeProfile?.isChild != true {
                Section("扫描与影片资料") {
                    LucentSettingsPicker("自动扫描", selection: $autoScanInterval, value: Text(LocalizedStringKey(autoScanInterval == 0 ? "仅手动" : autoScanInterval == 604_800 ? "每周" : "每天")), prefersInitialFocus: true) {
                        Text("仅手动").tag(0.0)
                        Text("每天").tag(86_400.0)
                        Text("每周").tag(604_800.0)
                    }
                    .tvSettingHelp("自动扫描", "设置聚合媒体库定期检查文件源的频率。")
                    Toggle("媒体信息探测", isOn: Binding(
                        get: { library.mediaProbeEnabled },
                        set: { library.setMediaProbeEnabled($0) }))
                    .tvSettingHelp("媒体信息探测", "扫描文件时读取编码、分辨率等媒体信息。")
                    LabeledContent("待匹配文件", value: "\(unmatchedItems.count)")
                    Button("重试待匹配文件资料获取", systemImage: "arrow.triangle.2.circlepath") { library.retryLocalLibraryProcessing() }
                    .tvSettingHelp("重试资料获取", "重新尝试匹配文件并补全媒体资料。")
                        .foregroundStyle(.primary)
                    if scanningSources { ProgressView("正在扫描文件源") }
                    Button("刷新聚合媒体库", systemImage: "arrow.clockwise") { refreshLibrary() }
                    .tvSettingHelp("刷新聚合媒体库", "立即重新扫描已启用的文件源。")
                        .foregroundStyle(.primary).disabled(scanningSources)
                    if !unmatchedItems.isEmpty {
                        Menu("手动匹配影片资料", systemImage: "text.magnifyingglass") {
                            ForEach(unmatchedItems.prefix(30)) { item in
                                Button(item.title) { matchingItem = item }
                            }
                        }
                        .tvSettingHelp("手动匹配影片资料", "为尚未匹配的文件手动选择影片资料。")
                        .foregroundStyle(.primary)
                    }
                }
                metadataSection
                Section {
                    Button(role: .destructive) {
                        let removed = library.purgeMissingItems()
                        purgeStatus = removed > 0
                            ? String(format: "已清理 %lld 个失效影片".lucentLocalized, removed)
                            : "没有需要清理的失效影片".lucentLocalized
                    } label: {
                        Label("清理失效影片", systemImage: "trash")
                    }
                    .disabled(!library.items.contains { $0.missingSince != nil })
                    .tvSettingHelp("清理失效影片", "删除失效影片的记录和本地缓存。没有失效影片时无法执行。")
                    if let purgeStatus { Text(purgeStatus.lucentLocalized).font(.subheadline).foregroundStyle(.secondary) }
                } footer: {
                    TVSettingsFormFooter("扫描发现片源中的文件被移除后，影片会标记为失效；此操作会删除失效影片的记录与本地缓存。没有失效影片时按钮不可用。")
                }
            }
        }
    }

    private func refreshLibrary() {
        for scope in library.fileSources where scope.enabled && !scope.needsConfirmation { library.scanFileScope(scope.id) }
    }

    private var profilesPage: some View {
        settingsPage("观看资料") {
            Section {
                ForEach(library.viewerProfiles) { profile in
                    Button { onSelectProfile(profile.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle").font(.title3).foregroundStyle(.secondary)
                            Text(profile.displayName).foregroundStyle(.primary)
                            Spacer()
                            if library.activeProfile?.id == profile.id {
                                Image(systemName: "checkmark").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .tvFirstSetting(profile.id == library.viewerProfiles.first?.id)
                    .tvSettingHelp("观看资料", "切换到这份观看资料，使用它的观看记录和收藏。")
                    .accessibilityAddTraits(library.activeProfile?.id == profile.id ? .isSelected : [])
                }
            }
            if library.activeProfile?.isChild == false {
                Section {
                    Button("管理观看资料") { onAction(.profiles) }
                        .tvSettingHelp("管理观看资料", "添加或编辑观看资料。")
                        .foregroundStyle(.primary)
                }
            }
        }
    }

    private var cellularNetworkPage: some View {
        settingsPage("移动网络") {
            Section {
                Toggle("允许移动网络同步", isOn: $cellularSync)
                Toggle("允许移动网络下载", isOn: $cellularDownloads)
            } footer: {
                Text("关闭后，观看记录和收藏仅在 Wi-Fi 同步，影片下载仅使用 Wi-Fi。")
            }
            Section {
                Toggle("允许移动网络播放", isOn: $cellularPlayback)
            } footer: {
                Text("开启后，移动网络播放不再询问；关闭后播放前会询问。本地文件和已下载影片不受影响。")
            }
        }
        .onChange(of: cellularPlayback) { _, _ in NetworkUsagePolicy.notifySettingsChanged() }
        .onChange(of: cellularSync) { _, _ in NetworkUsagePolicy.notifySettingsChanged() }
        .onChange(of: cellularDownloads) { _, _ in NetworkUsagePolicy.notifySettingsChanged() }
    }

    private var syncPage: some View {
        settingsPage("同步与服务") {
            Section("iCloud") {
                Toggle("iCloud 数据同步", isOn: $library.iCloudSyncEnabled)
                    .disabled(!CloudPlaybackSync.isAvailable)
                    .tvFirstSetting()
                    .tvSettingHelp("iCloud 数据同步", "开启后同步收藏、聚合媒体库观看记录、片源与用户配置。影音服务器观看进度仍与服务器同步。")
                Button("立即同步") { Task { await library.syncNow() } }
                    .tvSettingHelp("立即同步", "现在通过 iCloud 同步应用数据。")
                    .foregroundStyle(.primary)
                    .disabled(!CloudPlaybackSync.isAvailable || !library.iCloudSyncEnabled || library.syncing)
                if !CloudPlaybackSync.isAvailable {
                    Text("此构建未启用 iCloud 签名能力，影音服务器同步仍可使用。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let status = library.syncStatus {
                    Text(LocalizedStringKey(status)).font(.footnote).foregroundStyle(.secondary)
                }
            }
            #if !os(tvOS)
            Section {
                Text("开启后同步收藏、聚合媒体库观看记录、片源与用户配置。影音服务器观看进度仍与服务器同步。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            #endif
            Section("Trakt") {
                Button("Trakt 设置") { onAction(.trakt) }
                    .tvSettingHelp("Trakt 设置", "管理 Trakt 账户与观看记录同步。")
                    .foregroundStyle(.primary)
            }
        }
    }
}

enum AppIconChoice: String, CaseIterable, Identifiable {
    case primary = "AppIconOriginal"
    case graphiteRose = "AppIconGraphiteRose"
    case mintFold = "AppIconMintFold"

    var id: Self { self }
    var systemName: String? {
        guard self != .primary else { return nil }
        #if os(tvOS)
        return rawValue.replacingOccurrences(of: "AppIcon", with: "AppIconTV")
        #else
        return rawValue
        #endif
    }
    var previewName: String {
        #if os(tvOS)
        if self == .primary { return "TVBrandPreview" }
        #endif
        return rawValue + "Preview"
    }

    @MainActor static var current: Self {
        #if os(iOS) || os(tvOS)
        allCases.first { $0.systemName == UIApplication.shared.alternateIconName } ?? .primary
        #else
        UserDefaults.standard.string(forKey: "lucent.appearance.macAppIcon").flatMap(Self.init(rawValue:)) ?? .primary
        #endif
    }

    #if os(macOS)
    static var dockIconRequest: Notification.Name {
        Notification.Name((Bundle.main.bundleIdentifier ?? "com.lucent.app.macos") + ".dockIconRequested")
    }

    @MainActor static func publishDockIcon() {
        guard let id = Bundle.main.bundleIdentifier,
              Bundle.main.object(forInfoDictionaryKey: "NSDockTilePlugIn") != nil else { return }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(id + ".dockIconChanged"), object: current.rawValue, userInfo: nil, deliverImmediately: true)
    }

    @MainActor static func restoreDockIcon() {
        let choice = current
        publishDockIcon()
        if let plugins = Bundle.main.builtInPlugInsURL,
           let plugin = Bundle(url: plugins.appendingPathComponent("LucentDock.docktileplugin")),
           let file = plugin.url(forResource: choice.rawValue, withExtension: "icns"),
           let icon = NSImage(contentsOf: file) {
            NSApplication.shared.applicationIconImage = icon
            return
        }
        guard choice != .primary, let artwork = NSImage(named: choice.previewName) else {
            NSApplication.shared.applicationIconImage = nil
            return
        }
        // Dock replacements bypass the system's app icon mask and optical margins.
        let icon = Image(nsImage: artwork)
            .resizable()
            .frame(width: 440, height: 440)
            .clipShape(RoundedRectangle(cornerRadius: 100, style: .continuous))
            .shadow(color: .black.opacity(0.22), radius: 9, y: 5)
            .frame(width: 512, height: 512)
        let renderer = ImageRenderer(content: icon)
        renderer.scale = 2
        NSApplication.shared.applicationIconImage = renderer.nsImage
    }
    #endif

    var title: LocalizedStringKey {
        switch self {
        case .primary: "默认图标"
        case .graphiteRose: "淡粉石墨"
        case .mintFold: "薄荷折影"
        }
    }
}

#if os(tvOS)
@MainActor @Observable
final class TVAppIconSelection {
    static let shared = TVAppIconSelection()
    private(set) var current = AppIconChoice.current

    private init() {}

    func refresh() {
        let icon = AppIconChoice.current
        if icon != current { current = icon }
        publishEmptyTopShelfArtwork(for: icon)
    }

    private func publishEmptyTopShelfArtwork(for icon: AppIconChoice) {
        guard let directory = RecentTopShelf.directory else { return }
        let selection = RecentTopShelf.emptyArtworkSelection(in: directory)
        let selectedName = try? String(contentsOf: selection, encoding: .utf8)
        do {
            let name = icon.systemName ?? RecentTopShelf.originalArtworkName
            if name == selectedName, icon == .primary || RecentTopShelf.emptyArtwork(in: directory) != nil { return }
            let folder = RecentTopShelf.emptyArtworkDirectory(in: directory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name + ".jpg")
            if icon != .primary, !FileManager.default.fileExists(atPath: file.path) {
                guard let data = emptyTopShelfArtwork(for: icon) else { return }
                try data.write(to: file, options: .atomic)
            }
            try name.write(to: selection, atomically: true, encoding: .utf8)
            TVTopShelfContentProvider.topShelfContentDidChange()
        } catch {
            NSLog("Top Shelf banner write failed (%ld)", (error as NSError).code)
        }
    }

    private func emptyTopShelfArtwork(for icon: AppIconChoice) -> Data? {
        guard let image = UIImage(named: icon.previewName)?.cgImage,
              let left = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: image.height)),
              let right = image.cropping(to: CGRect(x: image.width - 1, y: 0, width: 1, height: image.height)) else { return nil }
        let size = TVTopShelfInsetContent.imageSize
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 2
        let iconSide = size.height
        let inset = (size.width - iconSide) / 2
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.92) { _ in
            // Continue the icon's background colors to each edge of the banner.
            UIImage(cgImage: left).draw(in: CGRect(x: 0, y: 0, width: inset + 1, height: iconSide))
            UIImage(cgImage: right).draw(in: CGRect(x: inset + iconSide - 1, y: 0, width: inset + 1, height: iconSide))
            UIImage(cgImage: image).draw(in: CGRect(x: inset, y: 0, width: iconSide, height: iconSide))
        }
    }
}
#endif

private struct AppIconSettingsSection: View {
    @Environment(\.scenePhase) private var scenePhase
    #if os(tvOS)
    private var selectedName: String? { TVAppIconSelection.shared.current.systemName }
    #else
    @State private var selectedName = AppIconChoice.current.systemName
    #endif
    @State private var isChanging = false
    @State private var showFailure = false

    var body: some View {
        Section("更换图标") {
            HStack(spacing: 12) {
                ForEach(AppIconChoice.allCases) { icon in
                    let selected = selectedName == icon.systemName
                    #if os(tvOS)
                    televisionIconChoice(icon, selected: selected)
                    #else
                    Button {
                        changeIcon(to: icon)
                    } label: {
                        Image(icon.previewName)
                            .resizable()
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxWidth: 58)
                            .clipShape(RoundedRectangle(cornerRadius: 13))
                            .padding(4)
                            .overlay {
                                if selected {
                                    RoundedRectangle(cornerRadius: 17)
                                        .strokeBorder(Color.accentColor, lineWidth: 2)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(icon.title))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    #endif
                }
            }
            #if os(macOS)
            if selectedName != nil {
                Text("自选图标用于程序坞，访达中的应用图标为默认声波图标。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #elseif os(tvOS)
            if showFailure {
                Text("无法更换图标")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
            #endif
        }
        #if os(tvOS)
        .disabled(!UIApplication.shared.supportsAlternateIcons)
        #elseif os(iOS)
        .disabled(isChanging || !UIApplication.shared.supportsAlternateIcons)
        #endif
        .onAppear(perform: refreshSelection)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshSelection() }
        }
        #if !os(tvOS)
        .alert("无法更换图标", isPresented: $showFailure) {
            Button("好", role: .cancel) {}
        }
        #endif
    }

    #if os(tvOS)
    private func televisionIconChoice(_ icon: AppIconChoice, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24)
        return VStack(spacing: 16) {
            Button {
                changeIcon(to: icon)
            } label: {
                Image(icon.previewName)
                    .resizable()
                    .frame(width: 128, height: 128)
                    .clipShape(shape)
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .padding(8)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(.hoverEffect, shape)
                    .hoverEffect(.lift)
            }
            .buttonStyle(.borderless)
            .tvFirstSetting(selected)
            .accessibilityLabel(Text(icon.title))
            .accessibilityAddTraits(selected ? .isSelected : [])
            Text(icon.title)
                .font(.caption)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
    }
    #endif

    private func refreshSelection() {
        #if os(tvOS)
        TVAppIconSelection.shared.refresh()
        #else
        selectedName = AppIconChoice.current.systemName
        #endif
    }

    private func changeIcon(to icon: AppIconChoice) {
        guard !isChanging, selectedName != icon.systemName else { return }
        showFailure = false
        #if os(macOS)
        UserDefaults.standard.set(icon.rawValue, forKey: "lucent.appearance.macAppIcon")
        AppIconChoice.restoreDockIcon()
        selectedName = icon.systemName
        #else
        isChanging = true
        Task { @MainActor in
            defer {
                refreshSelection()
                isChanging = false
            }
            do {
                try await UIApplication.shared.setAlternateIconName(icon.systemName)
            } catch {
                showFailure = true
            }
        }
        #endif
    }
}

#if os(macOS)
private struct MacSettingsSheetLink<Destination: View>: View {
    let title: LocalizedStringKey
    let showsDone: Bool
    @ViewBuilder let destination: () -> Destination
    @State private var presented = false

    init(_ title: LocalizedStringKey, showsDone: Bool = true, @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title
        self.showsDone = showsDone
        self.destination = destination
    }

    var body: some View {
        Button { presented = true } label: {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $presented) {
            NavigationStack {
                destination()
                    .navigationTitle(title)
                    .lucentNavigationTitleStyle()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsDone { MacSettingsDoneBar { presented = false } }
            }
            .frame(width: 580, height: 520)
        }
    }
}
struct MacSettingsDoneBar: View {
    var disabled = false
    var title: LocalizedStringKey = "完成"
    var cancel: (() -> Void)? = nil
    let complete: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Spacer()
                if let cancel {
                    Button("取消", action: cancel)
                        .keyboardShortcut(.cancelAction)
                }
                Button(title, action: complete)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(disabled)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .background(.bar)
    }
}
#endif
