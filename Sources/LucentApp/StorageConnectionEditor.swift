import SwiftUI

struct ServerAddressDraft {
    var name = ""
    var host = ""
    var path = ""
    var port = ""
    var usesHTTPS = true
    var showsPassword = false

    init(address: String = "", name: String = "", defaultPort: String = "") {
        self.name = name
        port = defaultPort
        guard let parts = URLComponents(string: address), parts.host != nil else { return }
        host = parts.host ?? ""
        path = parts.path == "/" ? "" : parts.path
        port = parts.port.map(String.init) ?? ""
        usesHTTPS = parts.scheme?.lowercased() == "https"
    }

    mutating func absorbPastedAddress() {
        let value = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.contains("://"), let parts = URLComponents(string: value),
              ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
              let parsedHost = parts.host, parts.user == nil, parts.password == nil else { return }
        host = parsedHost
        path = parts.path == "/" ? "" : parts.path
        port = parts.port.map(String.init) ?? ""
        usesHTTPS = parts.scheme?.lowercased() == "https"
    }

    var address: String? {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty, !cleanHost.contains("://"),
              !cleanHost.contains(where: { $0.isWhitespace }),
              !cleanHost.contains("/"), !cleanHost.contains("@"),
              !cleanHost.contains("?"), !cleanHost.contains("#") else { return nil }
        let cleanPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanPort.isEmpty || Int(cleanPort).map({ (1...65535).contains($0) }) == true else { return nil }
        var parts = URLComponents()
        parts.scheme = usesHTTPS ? "https" : "http"
        parts.host = cleanHost
        parts.port = Int(cleanPort)
        parts.path = cleanPath.isEmpty ? "/" : (cleanPath.hasPrefix("/") ? cleanPath : "/" + cleanPath)
        return parts.url?.absoluteString
    }
}



struct StorageConnectionEditor: View {
    enum Kind { case smb, webDAV, ftp }
    @EnvironmentObject private var library: LibraryStore
    @StateObject private var discovery = SMBDiscovery()
    let kind: Kind
    var existingID: UUID? = nil
    let close: () -> Void
    var embedded = false
    @State private var name = ""
    @State private var host = ""
    @State private var path = ""
    @State private var port = "443"
    @State private var https = true
    @State private var username = ""
    @State private var password = ""
    @State private var domain = ""
    @State private var share = ""
    @State private var syncAllowed = true
    #if !os(tvOS)
    @State private var showPassword = false
    #endif
    @State private var loaded = false
    @State private var passwordLoaded = false
    @State private var shares: [String] = []
    @State private var checking = false
    @State private var shareRequest = UUID()
    @State private var error: String?
    private var title: String { (existingID == nil ? "添加 " : "编辑 ") + (kind == .smb ? "SMB" : (kind == .ftp ? "FTP" : "WebDAV")) }
    private var valid: Bool {
        !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !host.isEmpty &&
        (kind == .smb ? !share.isEmpty : address != nil)
    }
    private var address: String? {
        let rawPort = port.trimmingCharacters(in:.whitespacesAndNewlines)
        guard rawPort.isEmpty || (Int(rawPort).map { (1...65535).contains($0) } == true) else { return nil }
        var value = URLComponents(); value.scheme = kind == .ftp ? "ftp" : (https ? "https" : "http")
        value.host = host.trimmingCharacters(in:.whitespacesAndNewlines)
        value.port = Int(rawPort)
        let trimmed = path.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !trimmed.split(separator:"/").contains("..") else { return nil }
        value.path = trimmed.isEmpty ? "/" : (trimmed.hasPrefix("/") ? trimmed : "/" + trimmed)
        return value.url?.absoluteString
    }
    @ViewBuilder var body: some View {
        #if os(macOS)
        connectionForm
        #else
        if embedded {
            editorPage
        } else {
            NavigationStack { editorPage }
        }
        #endif
    }

    @ViewBuilder private var editorPage: some View {
        #if os(tvOS)
        TVSecondaryFormLayout(title: LocalizedStringKey(title),
                              storageSymbol: kind == .smb ? "externaldrive.connected.to.line.below" : "network",
                              cancel: close) {
            connectionForm
        }
        #else
        connectionForm
        #endif
    }

    private var connectionFieldSpacing: CGFloat {
        #if os(tvOS)
        14
        #else
        22
        #endif
    }

    @ViewBuilder private var connectionLayout: some View {
        #if os(macOS)
        MacConnectionSheet(title: LocalizedStringKey(title), cancel: close) {
            Section {
                TextField("名称", text: $name, prompt: lucentFieldPrompt("名称", required: true))
            }
            Section("服务器地址") {
                TextField("主机", text: $host, prompt: lucentFieldPrompt("主机", required: true))
                if kind != .smb {
                    TextField("路径", text: $path, prompt: lucentFieldPrompt("路径", required: false))
                    TextField("端口号", text: $port, prompt: lucentFieldPrompt("端口号", required: false))
                    if kind == .webDAV { Toggle("HTTPS", isOn: $https).toggleStyle(.switch) }
                } else {
                    TextField("共享名称", text: $share, prompt: lucentFieldPrompt("共享名称", required: true))
                }
            }
            Section("登录信息") {
                TextField("用户名", text: $username, prompt: lucentFieldPrompt("用户名", required: false))
                MacPasswordField(text: $password, visible: $showPassword).privacySensitive()
                if kind == .smb { TextField("域名", text: $domain, prompt: lucentFieldPrompt("域名", required: false)) }
            }
            if kind == .ftp { Text("FTP 明文传输，仅限可信局域网。").foregroundStyle(.secondary) }
            if kind == .smb { Section { shareDiscovery } }
            Section { Toggle("允许云端同步", isOn: $syncAllowed).toggleStyle(.switch) }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        } action: {
            Button(existingID == nil ? "添加" : "保存", action: save).disabled(!valid)
        }
        #else
        ScrollView {
            VStack(alignment: .leading, spacing: connectionFieldSpacing) {
                LucentFormField("名称") { TextField("名称", text: $name, prompt: lucentFieldPrompt("名称", required: true)) }
                LucentFormField("同步") { Toggle("允许云端同步",isOn:$syncAllowed) }
                if kind == .webDAV {
                    LucentFormField("协议") { Toggle("HTTPS",isOn:$https) }
                }
                LucentFormField("服务器地址") { TextField("服务器地址", text: $host, prompt: lucentFieldPrompt("服务器地址", required: true)).lucentURLInput() }
                if kind != .smb {
                        LucentFormField("路径") { TextField("路径", text: $path, prompt: lucentFieldPrompt("路径", required: false)) }
                LucentFormField("端口号") { TextField("端口号", text: $port, prompt: lucentFieldPrompt("端口号", required: false)).lucentTimeInput() }
                }
                LucentFormField("用户名") { TextField("用户名", text: $username, prompt: lucentFieldPrompt("用户名", required: false)).textContentType(.username) }
                LucentFormField("密码") {
                    #if os(tvOS)
                    SecureField("密码", text: $password, prompt: lucentFieldPrompt("密码", required: false)).textContentType(.password).privacySensitive()
                    #else
                    LucentPasswordInput(text: $password, visible: $showPassword).privacySensitive()
                    #endif
                }
                if kind == .ftp { Text("FTP 明文传输，仅限可信局域网。").foregroundStyle(.secondary) }
                if kind == .smb {
                    LucentFormField("域名") { TextField("域名", text: $domain, prompt: lucentFieldPrompt("域名", required: false)) }
                    LucentFormField("共享名称") { TextField("共享名称", text: $share, prompt: lucentFieldPrompt("共享名称", required: true)) }
                    shareDiscovery
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red).frame(maxWidth:.infinity,alignment:.leading) }
                #if os(tvOS)
                LabeledContent {
                    TVConnectionSubmitButton(title: existingID == nil ? "添加" : "保存", action: save)
                        .disabled(!valid)
                } label: {
                    EmptyView()
                }
                #endif
            }
            #if !os(tvOS)
            .padding(.horizontal, 20)
            #endif
            #if os(tvOS)
            .font(.callout)
            #endif
            .padding(.top, 24)
            .padding(.bottom, 32)
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
        .background(LucentUI.page)
        #endif
    }

    private var shareDiscovery: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("可用的共享")
                    #if os(tvOS)
                    .font(.callout.weight(.semibold))
                    #else
                    .font(.system(size: 15, weight: .semibold))
                    #endif
                    .foregroundStyle(.secondary)
                Spacer()
                Button { findShares() } label: {
                    if checking { ProgressView().controlSize(.small) } else { Text("查找") }
                }.disabled(host.isEmpty || checking)
            }.padding(.horizontal,15)
            if !shares.isEmpty {
                VStack(spacing:0) {
                    ForEach(shares,id:\.self) { value in
                        Button { share = value } label: {
                            HStack { Text(value); Spacer(); Image(systemName:share == value ? "checkmark" : "chevron.right") }
                                .padding(18).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.background(LucentUI.panel,in:RoundedRectangle(cornerRadius:24))
            }
            ForEach(discovery.hosts,id:\.self) { server in
                Button { host = server; findShares() } label: {
                    HStack { Text(server); Spacer(); Image(systemName:"chevron.right").foregroundStyle(.secondary) }
                        .padding(18).frame(maxWidth:.infinity)
                        .background(LucentUI.panel,in:RoundedRectangle(cornerRadius:24))
                }.buttonStyle(.plain)
            }
        }
    }

    private var connectionForm: some View {
        connectionLayout
        .lucentTextInput().autocorrectionDisabled()
        #if os(iOS)
        .navigationTitle(title).lucentNavigationTitleStyle()
        .toolbar {
            LucentEditorToolbar(actionTitle: existingID == nil ? "添加" : "保存", canSave: valid, close: close, save: save)
        }
        #endif
        #if !os(iOS)
        .tint(LucentUI.selectionTint)
        #endif
        #if !os(tvOS)
        .toggleStyle(SwitchToggleStyle(tint: LucentUI.switchTint))
        #endif
        .onChange(of:https) { old,new in if port == (old ? "443" : "80") { port = new ? "443" : "80" } }
        .onChange(of:host) { _,value in absorb(value) }
        .onAppear {
            guard !loaded else { return }; loaded = true
            if kind == .smb { discovery.start() }
            guard let id = existingID else {
                if kind == .ftp { port = "21"; name = "我的 FTP" }
                else { name = kind == .smb ? "我的 SMB" : "我的 WebDAV" }
                return
            }
            if kind == .smb, let source = library.smbSources.first(where: { $0.id == id }) {
                name = source.name; host = source.host; share = source.share; username = source.username
                domain = source.domain ?? ""; syncAllowed = source.syncAllowed != false
                if let value = try? KeychainPasswordStore.get(for:id) { password = value; passwordLoaded = true }
            } else if let source = library.webDAVSources.first(where: { $0.id == id }) {
                name = source.name; username = source.username; syncAllowed = source.syncAllowed != false
                absorb(source.baseAddress)
                if let value = try? KeychainPasswordStore.webDAVPassword(for:id) { password = value; passwordLoaded = true }
            }
        }
        .onDisappear { discovery.stop() }
    }
    private func absorb(_ value: String) {
        guard value.contains("://"), let url = URLComponents(string:value), url.user == nil, url.password == nil,
              let server = url.host, (kind == .ftp ? ["ftp"] : ["smb","http","https"]).contains(url.scheme?.lowercased() ?? "") else { return }
        host = server
        if kind == .ftp { port = url.port.map(String.init) ?? "21"; path = url.path }
        else if kind == .webDAV { https = url.scheme == "https"; port = url.port.map(String.init) ?? (https ? "443" : "80"); path = url.path }
        else if !url.path.isEmpty { share = url.path.trimmingCharacters(in:CharacterSet(charactersIn:"/")) }
    }
    private func findShares() {
        let server = host, user = username, secret = password, realm = domain
        checking = true; error = nil; shares = []
        let request = UUID(); shareRequest = request
        Task {
            defer { if shareRequest == request { checking = false } }
            do {
                let values = try await Task.detached(priority:.userInitiated) { try SMBScanner.shares(host:server,username:user,password:secret,domain:realm) }.value
                guard shareRequest == request, host == server, username == user, password == secret, domain == realm else { return }
                shares = values
            }
            catch { if shareRequest == request { self.error = "无法读取共享，请检查地址与登录信息。可手动填写共享名称。" } }
        }
    }
    private func save() {
        let secret: String? = existingID == nil || passwordLoaded || !password.isEmpty ? password : nil
        let success: Bool
        if kind == .smb {
            success = library.saveSMBConnection(id:existingID,name:name,host:host,share:share,username:username,
                domain:domain,password:secret,syncAllowed:syncAllowed)
        } else if let address {
            success = library.saveWebDAVConnection(id:existingID,name:name,address:address,username:username,
                password:secret,syncAllowed:syncAllowed)
        } else { error = "请检查服务器地址、端口和路径。"; return }
        if success { close() } else { error = library.errorMessage ?? "保存失败"; library.errorMessage = nil }
    }
}

struct ServerProtocolControl: View {
    @Binding var selection: Bool

    var body: some View {
        #if os(tvOS)
        Picker("协议", selection: $selection) {
            Text("HTTP").tag(false)
            Text("HTTPS").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        #else
        Toggle("HTTPS", isOn: $selection)
            #if os(macOS)
            .toggleStyle(.switch)
            #endif
        #endif
    }
}

struct ServerLineRoute: Identifiable, Hashable {
    let id: UUID
}

#if !os(tvOS)
struct HomeLineMenu: View {
    @EnvironmentObject private var library: LibraryStore
    let catalogID: String

    var body: some View {
        if let lines = library.lineSelection(for: catalogID) {
            Menu("切换线路", systemImage: "arrow.triangle.swap") {
                Picker("切换线路", selection: Binding<UUID?>(
                    get: { lines.selected },
                    set: { id in
                        if id != lines.selected { library.switchLine(id, for: lines.serverID) }
                    }
                )) {
                    Text("主线路").tag(nil as UUID?)
                    ForEach(lines.backups) { line in
                        Text(line.name).tag(Optional(line.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.inline)
            }
        }
    }
}
#endif

struct ServerLineManagementView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let serverID: UUID

    private struct EditorRoute: Identifiable, Hashable {
        let id = UUID()
        var line: ServerConnectionLine? = nil
    }

    @State private var editing: EditorRoute?
    @State private var deleting: ServerConnectionLine?

    private var configuration: (name: String, primary: String, backups: [ServerConnectionLine])? {
        library.serverLines(for: serverID)
    }

    private var canEdit: Bool {
        configuration != nil && library.activeProfile?.isChild != true
    }

    var body: some View {
        page
        #if os(macOS)
            .sheet(item: $editing) { route in editor(line: route.line) }
        #else
            .navigationDestination(item: $editing) { route in
                editor(line: route.line).lucentSecondaryPage()
            }
        #endif
        .alert("删除线路？", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { line in
            Button("删除", role: .destructive) {
                guard canEdit, var lines = configuration?.backups else { return }
                lines.removeAll { $0.id == line.id }
                library.setServerBackupLines(lines, for: serverID)
            }
            Button("取消", role: .cancel) {}
        } message: { line in
            Text(line.name)
        }
    }

    @ViewBuilder private var page: some View {
        #if os(tvOS)
        VStack(spacing: 0) {
            TVSecondaryPageHeader(title: "线路管理", horizontalInset: 0) { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: 40) { sections }
                    .padding(.vertical, 28)
            }
            .scrollClipDisabled()
        }
        .ignoresSafeArea(edges: .top)
        .background(TVAmbientBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .tvPageMargins()
        #elseif os(macOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { sections }
                .padding(MacSourceLayout.pageInset)
        }
        .background(LucentUI.page)
        .navigationTitle("线路管理")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
        }
        #else
        List { sections }
            .listStyle(.insetGrouped)
            .modifier(LucentSettingsPageStyle())
            .navigationTitle("线路管理")
            .lucentNavigationTitleStyle()
        #endif
    }

    @ViewBuilder private var sections: some View {
        if let configuration {
            lineSection("主线路") {
                lineLabel(name: configuration.name, address: configuration.primary, symbol: "server.rack")
            }
            lineSection("备用线路") {
                if configuration.backups.isEmpty && !canEdit {
                    #if os(macOS)
                    MacSourceEmptyRow("尚未添加备用线路")
                    #else
                    Text("尚未添加备用线路").foregroundStyle(.secondary)
                    #endif
                }
                ForEach(Array(configuration.backups.enumerated()), id: \.element.id) { index, line in
                    backupRow(line, index: index, count: configuration.backups.count)
                    #if os(macOS)
                    if index < configuration.backups.count - 1 { Divider() }
                    #endif
                }
                if canEdit {
                    Button { editing = EditorRoute() } label: {
                        Label("新增备用线路", systemImage: "plus.circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                    }
                    #if os(tvOS)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 20))
                    #endif
                }
            }
        } else {
            Text("影视服务器已移除").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func lineSection<Rows: View>(_ title: LocalizedStringKey,
                                                     @ViewBuilder rows: () -> Rows) -> some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 12) {
            TVSourceSectionTitle(title: title)
            VStack(spacing: 16, content: rows).focusSection()
        }
        #elseif os(macOS)
        VStack(alignment: .leading, spacing: MacSourceLayout.sectionSpacing) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: rows)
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
        #else
        Section(title, content: rows)
        #endif
    }

    private func backupRow(_ line: ServerConnectionLine, index: Int, count: Int) -> some View {
        Button { editing = EditorRoute(line: line) } label: {
            lineLabel(name: line.name, address: line.address, symbol: "\(index + 1).circle", editable: canEdit)
        }
        #if os(tvOS)
        .buttonStyle(.borderless)
        .buttonBorderShape(.roundedRectangle(radius: 20))
        #else
        .buttonStyle(.plain)
        #endif
        .disabled(!canEdit)
        .contextMenu {
            Button("编辑线路", systemImage: "pencil") { editing = EditorRoute(line: line) }
            Button("上移", systemImage: "arrow.up") { move(line, by: -1) }.disabled(index == 0)
            Button("下移", systemImage: "arrow.down") { move(line, by: 1) }.disabled(index == count - 1)
            Button("删除线路", systemImage: "trash", role: .destructive) { deleting = line }
        }
    }

    private func lineLabel(name: String, address: String, symbol: String, editable: Bool = false) -> some View {
        HStack(spacing: 16) {
            #if os(tvOS)
            Image(systemName: symbol)
                .font(.system(size: 42, weight: .medium))
                .frame(width: 88, height: 88)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
            #else
            Image(systemName: symbol).font(.title2).frame(width: 28).foregroundStyle(.secondary)
            #endif
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline).lineLimit(1)
                Text(address).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if editable { Image(systemName: "pencil").accessibilityLabel("编辑线路") }
        }
        #if os(tvOS)
        .tvFileSourceRowSurface()
        #else
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        #endif
    }

    private func editor(line: ServerConnectionLine?) -> some View {
        ServerLineEditor(line: line) { updated in
            guard canEdit, var lines = configuration?.backups else { return }
            if let index = lines.firstIndex(where: { $0.id == updated.id }) {
                lines[index] = updated
            } else if line == nil {
                lines.append(updated)
            }
            library.setServerBackupLines(lines, for: serverID)
        }
    }

    private func move(_ line: ServerConnectionLine, by offset: Int) {
        guard canEdit, var lines = configuration?.backups,
              let index = lines.firstIndex(where: { $0.id == line.id }),
              lines.indices.contains(index + offset) else { return }
        lines.swapAt(index, index + offset)
        library.setServerBackupLines(lines, for: serverID)
    }
}

private struct ServerLineEditor: View {
    let line: ServerConnectionLine?
    @Environment(\.dismiss) private var dismiss
    let save: (ServerConnectionLine) -> Void
    @State private var draft: ServerAddressDraft

    init(line: ServerConnectionLine?, save: @escaping (ServerConnectionLine) -> Void) {
        self.line = line
        self.save = save
        _draft = State(initialValue: ServerAddressDraft(address: line?.address ?? "", name: line?.name ?? ""))
    }

    private var title: LocalizedStringKey { line == nil ? "新增线路" : "编辑线路" }

    private var trimmedName: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            #if os(macOS)
            MacConnectionSheet(title: title, height: 400, cancel: { dismiss() }) {
                Section {
                    LabeledContent("名称") { nameField }
                    LabeledContent("协议") { ServerProtocolControl(selection: $draft.usesHTTPS) }
                    LabeledContent("服务器地址") { addressField }
                    LabeledContent("路径") { pathField }
                    LabeledContent("端口号") { portField }
                }
            } action: { saveButton }
            #elseif os(tvOS)
            TVSecondaryFormLayout(title: title, storageSymbol: "point.3.connected.trianglepath.dotted") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        labeledFields
                        saveButton
                    }
                    .font(.callout)
                    .padding(.top, 12)
                    .padding(.bottom, 30)
                }
                .scrollClipDisabled()
            }
            #else
            ScrollView {
                VStack(spacing: 20) { labeledFields }.padding()
            }
            .modifier(LucentSettingsPageStyle())
            .navigationTitle(title)
            .lucentNavigationTitleStyle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { saveButton }
            }
            #endif
        }
        .onChange(of: draft.host) { _, _ in draft.absorbPastedAddress() }
    }

    @ViewBuilder private var labeledFields: some View {
        LucentFormField("名称") { nameField }
        LucentFormField("协议") { ServerProtocolControl(selection: $draft.usesHTTPS) }
        LucentFormField("服务器地址") { addressField }
        LucentFormField("路径") { pathField }
        LucentFormField("端口号") { portField }
    }

    private var nameField: some View {
        TextField("名称", text: $draft.name, prompt: lucentFieldPrompt("名称", required: true))
            .lucentTextInput()
    }

    private var addressField: some View {
        TextField("服务器地址", text: $draft.host, prompt: lucentFieldPrompt("服务器地址", required: true))
            .lucentURLInput()
    }

    private var pathField: some View {
        TextField("路径", text: $draft.path, prompt: lucentFieldPrompt("路径", required: false))
            .lucentTextInput()
    }

    private var portField: some View {
        TextField("端口号", text: $draft.port, prompt: lucentFieldPrompt("端口号", required: false))
            .lucentTimeInput()
    }

    @ViewBuilder private var saveButton: some View {
        #if os(tvOS)
        TVConnectionSubmitButton(title: "保存", action: submit)
            .disabled(trimmedName.isEmpty || draft.address == nil)
        #else
        Button("保存", action: submit)
            .disabled(trimmedName.isEmpty || draft.address == nil)
        #endif
    }

    private func submit() {
        guard !trimmedName.isEmpty, let address = draft.address else { return }
        save(ServerConnectionLine(id: line?.id ?? UUID(), name: trimmedName, address: address))
        dismiss()
    }
}
