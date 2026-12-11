import SwiftUI
import UniformTypeIdentifiers

/// Credentials are local to this device. No provider's keys are embedded or copied from other apps.
enum PlaybackServiceConfiguration {
    struct SubtitleSession: Codable {
        let login: OpenSubtitlesClient.Login
        let expires: Date
    }
    static func subtitleSession() -> OpenSubtitlesClient.Login? {
        guard let raw = try? KeychainPasswordStore.playbackServiceSecret("opensubtitles-session"),
              let data = raw.data(using: .utf8),
              let value = try? JSONDecoder().decode(SubtitleSession.self, from: data), value.expires > Date() else { return nil }
        return value.login
    }
    static func saveSession(_ login: OpenSubtitlesClient.Login) throws {
        let value = SubtitleSession(login: login, expires: Date().addingTimeInterval(23 * 3600))
        let data = try JSONEncoder().encode(value)
        try KeychainPasswordStore.setPlaybackServiceSecret(String(decoding: data, as: UTF8.self), key: "opensubtitles-session")
    }
}

enum PlaybackServiceScope { case subtitles, danmaku }

struct PlaybackServicesView: View {
    @Environment(\.dismiss) private var dismiss
    let scope: PlaybackServiceScope
    @AppStorage("lucent.danmaku.scrollFixedComments") private var scrollFixedComments = false
    @AppStorage("lucent.danmaku.blocked") private var blockedDanmakuWords = ""
    @AppStorage(CustomDanmakuServers.key) private var danmakuServersData = Data()
    @State private var editingDanmakuServer: CustomDanmakuServer?
    @State private var key = ""
    @State private var username = ""
    @State private var password = ""
    @State private var status: String?
    @State private var busy = false
    @State private var loggedIn = false

    var body: some View {
        Form {
            if scope == .subtitles {
                Section {
                    SecureField("API Key", text: $key, prompt: lucentFieldPrompt("API Key", required: true)).lucentStandaloneFormRow().tvFirstSetting()
                        .tvSettingHelp("API Key", "搜索需 API Key。")
                    TextField("OpenSubtitles 用户名", text: $username, prompt: lucentFieldPrompt("OpenSubtitles 用户名", required: true)).lucentStandaloneFormRow()
                    .tvSettingHelp("用户名", "填写 OpenSubtitles 用户名以登录账户。")
                    SecureField("密码", text: $password, prompt: lucentFieldPrompt("密码", required: true)).lucentStandaloneFormRow()
                    .tvSettingHelp("密码", "填写 OpenSubtitles 账户密码。")
                    Button(loggedIn ? "重新登录" : "登录账户") { login() }
                        .tvSettingHelp("登录账户", "登录可使用账户下载额度，约 24 小时后需更新登录状态。")
                        .disabled(key.isEmpty || username.isEmpty || password.isEmpty || busy)
                    if loggedIn {
                        Button("退出账户", role: .destructive) {
                            do { try KeychainPasswordStore.setPlaybackServiceSecret("", key: "opensubtitles-session"); loggedIn = false }
                            catch { status = error.localizedDescription }
                        }
                        .tvSettingHelp("退出账户", "退出本机的 OpenSubtitles 登录。")
                    }
                    Link("申请 OpenSubtitles API Key", destination: URL(string: "https://www.opensubtitles.com/consumers")!)
                    .tvSettingHelp("申请 API Key", "打开 OpenSubtitles 的 API Key 申请页面。")
                } header: { Text("OpenSubtitles") } footer: {
                    TVSettingsFormFooter("搜索需 API Key；登录可使用账户下载额度。登录状态约 24 小时后需更新。")
                }
            }
            if scope == .danmaku {
                Section {
                    Toggle("固定弹幕改为滚动", isOn: $scrollFixedComments)
                        .tvFirstSetting()
                        .tvSettingHelp("固定弹幕改为滚动", "开启后，顶部和底部的固定弹幕都会从右向左滚动。")
                } header: {
                    Text("显示")
                } footer: {
                    TVSettingsFormFooter("开启后，顶部和底部的固定弹幕都会从右向左滚动。")
                }
                Section {
                    ForEach(danmakuServers) { server in danmakuServerRow(server) }
                    if danmakuServers.isEmpty {
                        Text("尚未添加弹幕服务器").foregroundStyle(.secondary)
                    }
                    Button { editingDanmakuServer = CustomDanmakuServer() } label: {
                        Label("添加服务器", systemImage: "plus")
                    }
                    .tvSettingHelp("添加服务器", "填写兼容弹弹play 的服务器地址，保留鉴权路径。")
                } header: {
                    Text("弹幕服务器")
                } footer: {
                    TVSettingsFormFooter("支持兼容弹弹play协议的 API。可填写服务器根地址或以 /api/v2 结尾的地址，并保留服务提供的鉴权路径。")
                }
                Section {
                    #if os(tvOS)
                    TextField("屏蔽词", text: $blockedDanmakuWords, prompt: lucentFieldPrompt("屏蔽词", required: false))
                        .lucentStandaloneFormRow()
                        .accessibilityLabel("屏蔽词")
                        .tvSettingHelp("弹幕屏蔽词", "每行输入一个屏蔽词，适用于所有影片。")
                    #else
                    TextField("屏蔽词", text: $blockedDanmakuWords, prompt: lucentFieldPrompt("屏蔽词", required: false), axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityLabel("屏蔽词")
                    #endif
                } header: {
                    Text("弹幕屏蔽词")
                } footer: {
                    TVSettingsFormFooter("每行输入一个屏蔽词，适用于所有影片。")
                }
            }
            if scope == .subtitles {
                Section {
                    #if !os(macOS)
                    Button("保存配置") { _ = saveSubtitleConfiguration() }.disabled(busy)
                    .tvSettingHelp("保存配置", "保存字幕搜索所用的 API Key。")
                    #endif
                    if busy { ProgressView() }
                    if let status { Text(LocalizedStringKey(status)).font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
        .lucentPageTitle(scope == .subtitles ? "字幕服务配置" : "弹幕服务").lucentNavigationTitleStyle()
        .lucentTextInput().autocorrectionDisabled()
        .modifier(LucentSettingsPageStyle())
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if scope == .subtitles {
                MacSettingsDoneBar(disabled: busy) {
                    if saveSubtitleConfiguration() { dismiss() }
                }
            }
        }
        .sheet(item: $editingDanmakuServer) { server in
            NavigationStack { danmakuServerEditor(server) }
                .frame(width: 580, height: 520)
        }
        #else
        .navigationDestination(item: $editingDanmakuServer) { server in
            #if os(tvOS)
            TVSettingsLayout(title: "弹幕服务器", symbol: "server.rack",
                             initialHelp: "填写弹幕服务器名称和地址。") {
                danmakuServerEditor(server)
            }
            .modifier(TVSecondaryPageChrome(title: "弹幕服务器", actionSize: .regular,
                                            matchesSourceTab: true, showsTitle: false))
            #else
            danmakuServerEditor(server).lucentSecondaryPage()
            #endif
        }
        #endif
        .task {
            if scope == .subtitles {
                key = (try? KeychainPasswordStore.openSubtitlesAPIKey()) ?? ""
                loggedIn = PlaybackServiceConfiguration.subtitleSession() != nil
            }
        }
    }
    private func saveSubtitleConfiguration() -> Bool {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if value != (try KeychainPasswordStore.openSubtitlesAPIKey() ?? "") {
                try KeychainPasswordStore.setPlaybackServiceSecret("", key: "opensubtitles-session")
                loggedIn = false
                try KeychainPasswordStore.setOpenSubtitlesAPIKey(value)
            }
            status = "已保存"
            return true
        } catch {
            status = error.localizedDescription
            return false
        }
    }

    private func danmakuServerEditor(_ server: CustomDanmakuServer) -> some View {
        CustomDanmakuServerEditor(server: server,
            existing: danmakuServers.contains(where: { $0.id == server.id }), save: { newServer in
                storeDanmakuServer(newServer)
                UserDefaults.standard.set("custom:" + newServer.id.uuidString, forKey: "lucent.danmaku.selectedServer")
            }, remove: { persistDanmakuServers(danmakuServers.filter { $0.id != server.id }) })
    }

    private func login() {
        busy = true; status = nil
        Task {
            defer { busy = false }
            do {
                let value = try await OpenSubtitlesClient.login(username: username, password: password, apiKey: key)
                try KeychainPasswordStore.setOpenSubtitlesAPIKey(key)
                try PlaybackServiceConfiguration.saveSession(value)
                loggedIn = true; password = ""; status = "账户已登录"
            } catch { status = error.localizedDescription }
        }
    }

    private var danmakuServers: [CustomDanmakuServer] { CustomDanmakuServers.decode(danmakuServersData) }

    private func danmakuServerRow(_ server: CustomDanmakuServer) -> some View {
        HStack(spacing: 12) {
            Button { editingDanmakuServer = server } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(server.displayName).foregroundStyle(.primary)
                    Text(URLComponents(string: server.address)?.host ?? "")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tvFirstSetting(server.id == danmakuServers.first?.id)
                    .tvSettingHelp("弹幕服务器", "编辑这台弹幕服务器的名称和连接地址。")
            Toggle("启用", isOn: Binding(get: { server.enabled }, set: { enabled in
                var value = server; value.enabled = enabled; storeDanmakuServer(value)
            })).labelsHidden().accessibilityLabel("启用：\(server.displayName)")
                .tvSettingHelp("启用服务器", "启用后可在播放器中选择此弹幕来源。")
        }
    }

    private func storeDanmakuServer(_ server: CustomDanmakuServer) {
        var values = danmakuServers
        if let index = values.firstIndex(where: { $0.id == server.id }) { values[index] = server }
        else { values.append(server) }
        persistDanmakuServers(values)
    }
    private func persistDanmakuServers(_ values: [CustomDanmakuServer]) {
        if let encoded = try? JSONEncoder().encode(values) { danmakuServersData = encoded }
    }
}

private struct CustomDanmakuServerEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var server: CustomDanmakuServer
    let existing: Bool
    let save: (CustomDanmakuServer) -> Void
    let remove: () -> Void
    @State private var busy = false
    @State private var status: String?
    @State private var testTask: Task<Void, Never>?
    private var valid: Bool { (try? server.endpoint()) != nil }
    var body: some View {
        Form {
            Section {
                LabeledContent("名称") { TextField("名称", text: $server.name, prompt: lucentFieldPrompt("名称", required: true))
                        .labelsHidden().multilineTextAlignment(.trailing)
                        .tvSettingHelp("名称", "输入播放器来源列表中显示的名称。") }
                    .lucentStandaloneFormRow()
                LabeledContent("地址") {
                    TextField("地址", text: $server.address, prompt: lucentFieldPrompt("地址", required: true))
                        .labelsHidden().multilineTextAlignment(.trailing)
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        #endif
                }
                .lucentStandaloneFormRow()
                .tvSettingHelp("地址", "仅填写 API 基础地址，无需填写搜索或弹幕接口路径。")
                Toggle("启用", isOn: $server.enabled)
                    .tvSettingHelp("启用", "允许播放器使用该弹幕来源。")
            } footer: { TVSettingsFormFooter("仅填写 API 基础地址，不需要填写搜索或弹幕接口路径。") }
            .disabled(busy)
            Section {
                Button("检测连接") { test() }.disabled(!valid || busy)
                    .tvSettingHelp("检测连接", "检测搜索接口是否兼容，实际弹幕以播放时的匹配结果为准。")
                if busy { ProgressView() }
                if let status { Text(LocalizedStringKey(status)).font(.footnote).foregroundStyle(.secondary) }
            } footer: { TVSettingsFormFooter("检测会验证搜索接口是否兼容；实际弹幕以播放时的匹配和下载结果为准。") }
            Section {
                #if !os(macOS)
                Button("保存配置", action: complete).disabled(!valid || busy)
                    .tvSettingHelp("保存配置", "保存此弹幕服务器并返回列表。")
                #endif
                if existing {
                    Button("删除服务器", role: .destructive) { remove(); dismiss() }.disabled(busy)
                    .tvSettingHelp("删除服务器", "从可用弹幕来源中移除此服务器。")
                }
            }
        }
        .lucentPageTitle("弹幕服务器").lucentNavigationTitleStyle()
        .modifier(LucentSettingsPageStyle())
        .autocorrectionDisabled()
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
        .onChange(of: server) { _, _ in status = nil }
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MacSettingsDoneBar(title: "保存", cancel: { dismiss() }, complete: complete)
        }
        #endif
        .onDisappear { testTask?.cancel() }
    }
    private func complete() {
        guard !busy else { return }
        guard valid else {
            status = server.displayName.isEmpty ? "请输入服务器名称。" : "请输入有效的服务器地址。"
            return
        }
        server.name = server.displayName
        server.address = server.address.trimmingCharacters(in: .whitespacesAndNewlines)
        save(server)
        dismiss()
    }

    private func test() {
        guard let endpoint = try? server.endpoint() else { return }
        busy = true; status = nil
        testTask?.cancel()
        testTask = Task {
            defer { busy = false }
            do {
                _ = try await DandanplayClient.search("Lucent", server: endpoint)
                try Task.checkCancellation()
                status = "连接成功，搜索接口兼容。"
            } catch {
                guard !Task.isCancelled else { return }
                // Do not echo a credential-bearing API URL from an underlying URL error.
                status = DanmakuError.message(for: error)
            }
        }
    }
}

struct SubtitleSearchView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let item: MediaItem
    var onInstalled: (Data, String) -> Void = { _, _ in }
    @State private var query = ""
    @State private var results: [OpenSubtitlesClient.Result] = []
    @State private var busy = false
    @State private var status: String?
    @State private var page = 1
    @State private var hasMore = false
    @State private var importer = false
    @State private var hasSearched = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("影片或剧集名称", text: $query).submitLabel(.search).onSubmit { search() }.disabled(busy)
                    Button("搜索 OpenSubtitles", systemImage: "magnifyingglass") { search() }
                        .disabled(busy || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    #if !os(tvOS)
                    Button("从文件添加字幕", systemImage: "folder.badge.plus") { importer = true }.disabled(busy)
                    #endif
                }
                if let status { Section { Text(LocalizedStringKey(status)).font(.footnote).foregroundStyle(.secondary) } }
                if busy { ProgressView("正在处理…") }
                Section {
                    ForEach(results) { result in
                        Button { download(result) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "captions.bubble").font(.title2).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(result.displayRelease).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
                                    Text("\(result.language.uppercased()) · \(result.downloads) 次下载" + (result.hearingImpaired ? " · 听障字幕" : ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(result.displayFilename).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                            }.padding(.vertical, 4)
                        }.disabled(busy)
                    }
                    if hasSearched && !busy && results.isEmpty { Text("未找到字幕，试试原文片名。").foregroundStyle(.secondary) }
                    if hasMore && !busy { Button("加载更多") { search(more: true) } }
                } header: { if !results.isEmpty { Text("搜索结果") } }
            }
            .lucentPageTitle("添加字幕").lucentNavigationTitleStyle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { query = item.identity?.seriesName ?? item.metadata?.localizedTitle ?? item.title }
            .onChange(of: query) { _, _ in resetResults() }
            #if !os(tvOS)
            .fileImporter(isPresented: $importer, allowedContentTypes: SubtitleParser.supportedExtensions.compactMap { UTType(filenameExtension: $0) }) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size > 0, size <= 5_000_000 else { throw CocoaError(.fileReadTooLarge) }
                    let data = try Data(contentsOf: url)
                    install(data, filename: url.lastPathComponent)
                } catch { status = error.localizedDescription }
            }
            #endif
        }
    }
    private func resetResults() {
        guard !busy else { return }
        results = []; page = 1; hasMore = false; hasSearched = false; status = nil
    }
    private func search(more: Bool = false) {
        busy = true; status = nil
        if !more { results = []; page = 1; hasMore = false }
        let next = more ? page + 1 : 1
        Task {
            defer { busy = false }
            do {
                guard let key = try KeychainPasswordStore.openSubtitlesAPIKey(), !key.isEmpty else {
                    status = "请先在字幕服务配置中填写 OpenSubtitles API Key。"; return
                }
                let language = LocalizationPreferences.current.subtitleSearchLanguage
                let response = try await OpenSubtitlesClient.search(item: item, language: language, apiKey: key,
                    query: query, page: next, session: PlaybackServiceConfiguration.subtitleSession())
                let ids = Set(results.map(\.id))
                let additions = response.filter { !ids.contains($0.id) }
                results += additions; page = next; hasMore = !additions.isEmpty; hasSearched = true
            } catch { status = error.localizedDescription }
        }
    }
    private func download(_ result: OpenSubtitlesClient.Result) {
        busy = true; status = nil
        Task {
            defer { busy = false }
            do {
                guard let key = try KeychainPasswordStore.openSubtitlesAPIKey(), !key.isEmpty else { return }
                let (data, filename) = try await OpenSubtitlesClient.download(fileID: result.id, apiKey: key,
                    session: PlaybackServiceConfiguration.subtitleSession())
                install(data, filename: filename)
            } catch { status = error.localizedDescription }
        }
    }
    private func install(_ data: Data, filename: String) {
        let ext = (filename as NSString).pathExtension.lowercased()
        if ["srt", "vtt", "ass", "ssa"].contains(ext), SubtitleParser.parse(data, fileExtension: ext).isEmpty {
            status = "字幕中没有可读取的时间轴，请选择其他文件。"; return
        }
        if library.installSubtitle(id: item.id, data: data, filename: filename) {
            onInstalled(data, filename); dismiss()
        } else { status = library.errorMessage; library.errorMessage = nil }
    }
}
