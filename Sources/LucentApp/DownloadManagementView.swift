#if !os(tvOS)
import SwiftUI

struct DownloadNotice: Identifiable {
    let id = UUID()
    let added: Int
}

extension View {
    func downloadNotice(_ notice: Binding<DownloadNotice?>) -> some View {
        overlay(alignment: .bottom) {
            if let result = notice.wrappedValue {
                Group {
                    if result.added > 0 {
                        Label("已添加下载", systemImage: "checkmark.circle")
                    } else {
                        Text("没有可新增的下载任务")
                    }
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 24)
                .allowsHitTesting(false)
                .task(id: result.id) {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    if notice.wrappedValue?.id == result.id { notice.wrappedValue = nil }
                }
            }
        }
    }
}


private func fileSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
}

private struct OfflineFile {
    let size: Int64
    let date: Date
}

private struct DownloadStorage {
    var capacity: Int64 = 0
    var available: Int64 = 0
    var files: [UUID: OfflineFile] = [:]

    static func read(folder: URL, names: [String: UUID]) async -> Self {
        var result = Self()
        let volume = try? folder.deletingLastPathComponent().resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        result.capacity = Int64(volume?.volumeTotalCapacity ?? 0)
        result.available = Int64(volume?.volumeAvailableCapacity ?? 0)
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        for (name, id) in names where !name.contains("/") && !name.contains("..") {
            guard let info = try? folder.appendingPathComponent(name).resourceValues(forKeys: keys),
                  let size = info.fileSize else { continue }
            result.files[id] = OfflineFile(size: Int64(size), date: info.contentModificationDate ?? .distantPast)
        }
        return result
    }
}

struct DownloadManagementView: View {
    @EnvironmentObject private var library: LibraryStore
    #if os(macOS)
    @State private var showingPreferences = false
    #endif
    @State private var completed = false
    @State private var editing = false
    @State private var selection = Set<UUID>()
    @State private var deleting = Set<UUID>()
    @State private var storage = DownloadStorage()
    @State private var sort = 0
    @State private var busy = false
    private var jobs: [UUID: DownloadJob] { library.downloadJobs }

    private var offline: [MediaItem] {
        library.visibleItems.filter { $0.downloadFileName != nil && storage.files[$0.id] != nil }.sorted {
            if sort == 1 {
                let left = $0.identity?.seriesName ?? $0.title
                let right = $1.identity?.seriesName ?? $1.title
                if left == right, case .episode(_, let s1, let e1, _) = $0.identity,
                   case .episode(_, let s2, let e2, _) = $1.identity { return (s1, e1) < (s2, e2) }
                return left.localizedStandardCompare(right) == .orderedAscending
            }
            if sort == 2 { return (storage.files[$0.id]?.size ?? 0) > (storage.files[$1.id]?.size ?? 0) }
            return (storage.files[$0.id]?.date ?? .distantPast) > (storage.files[$1.id]?.date ?? .distantPast)
        }
    }

    var body: some View {
        let tasks = library.visibleItems.filter { jobs[$0.id] != nil }.sorted {
            (jobs[$0.id]?.created ?? .distantPast) < (jobs[$1.id]?.created ?? .distantPast)
        }
        let files = offline
        let rows = completed ? files : tasks
        let ids = Set(rows.map(\.id))
        let selected = ids.intersection(selection)
        let downloadTabs = Picker("下载管理", selection: $completed) {
            Text("下载中 \(tasks.count)").tag(false)
            Text("已下载 \(files.count)").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden()
        VStack(spacing: 0) {
            #if os(macOS)
            HStack(spacing: 12) {
                downloadTabs
                    .fixedSize()
                Spacer()
                if !editing {
                    Button("下载设置", systemImage: "gearshape") { showingPreferences = true }
                }
                selectionButton(empty: rows.isEmpty)
            }
            .padding(16)
            #else
            downloadTabs.padding()
            #endif
            if !editing && !rows.isEmpty {
                controls(rows, ids: ids)
                    #if os(macOS)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    #else
                    .padding(.horizontal).padding(.vertical, 10)
                    #endif
            }
            Divider()
            Group {
                if rows.isEmpty {
                    ContentUnavailableView(completed ? "暂无已下载视频" : "暂无下载任务",
                                           systemImage: completed ? "film.stack" : "arrow.down.circle")
                } else {
                    List(rows) { item in
                        if editing {
                            row(item)
                        } else {
                            row(item)
                                .swipeActions { deleteButton(item) }
                                .contextMenu { deleteButton(item) }
                        }
                    }
                    .listStyle(.plain)
                    #if os(macOS)
                    .scrollContentBackground(.hidden)
                    #endif
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if editing {
                LucentSelectionBar(ids: ids, selection: $selection) {
                    batchActions(selected)
                }
                .padding(.top, 8)
            }
            capacity
        }
        #if os(macOS)
        .background(LucentUI.page)
        .sheet(isPresented: $showingPreferences) {
            NavigationStack {
                DownloadPreferences()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MacSettingsDoneBar { showingPreferences = false }
            }
            .frame(width: 580, height: 520)
        }
        #else
        .navigationTitle("下载管理")
        .lucentNavigationTitleStyle()
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !editing {
                    NavigationLink { DownloadPreferences() } label: { Label("下载设置", systemImage: "gearshape") }
                }
                selectionButton(empty: rows.isEmpty)
            }
        }
        #endif
        .onDisappear { finishSelection() }
        .onChange(of: completed) { _, _ in finishSelection() }
        .onChange(of: ids) { _, newIDs in
            selection.formIntersection(newIDs)
            if newIDs.isEmpty { finishSelection() }
        }
        .confirmationDialog("删除 \(deleting.count) 个本机下载？", isPresented: Binding(
            get: { !deleting.isEmpty }, set: { if !$0 { deleting.removeAll() } }), titleVisibility: .visible,
            presenting: deleting) { target in
                Button("删除", role: .destructive) {
                    for id in target.intersection(ids) {
                        if completed { library.removeDownload(id: id) }
                        else { library.cancelDownload(id: id) }
                    }
                    finishSelection()
                }
            } message: { _ in Text("仅删除本机文件和下载进度，保留媒体库记录与源文件。") }
        .task(id: library.visibleItems.compactMap(\.downloadFileName)) {
            library.restoreInterruptedDownloads()
            repeat {
                var names = [String: UUID]()
                for item in library.visibleItems {
                    if let name = item.downloadFileName { names[name] = item.id }
                }
                let snapshot = await DownloadStorage.read(folder: library.downloadsFolder, names: names)
                if Task.isCancelled { return }
                storage = snapshot
                try? await Task.sleep(for: .seconds(5))
            } while !Task.isCancelled
        }
    }

    private func selectionButton(empty: Bool) -> some View {
        LucentSelectionButton(title: "选择下载", editing: $editing, selection: $selection)
            .disabled(busy || (empty && !editing))
    }

    @ViewBuilder private var capacity: some View {
        if storage.capacity > 0 {
            Divider()
            VStack(spacing: 7) {
                ProgressView(value: 1 - min(1, Double(storage.available) / Double(storage.capacity)))
                    .progressViewStyle(.linear)
                    .accessibilityLabel("设备存储已使用")
                HStack {
                    Text("可用 \(fileSize(storage.available))")
                    Spacer()
                    Text("总量 \(fileSize(storage.capacity))")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
        }
    }

    private func finishSelection() {
        editing = false
        selection.removeAll()
    }

    private func deleteButton(_ item: MediaItem) -> some View {
        Button("删除", systemImage: "trash", role: .destructive) { deleting = [item.id] }
    }

    @ViewBuilder private func batchActions(_ selected: Set<UUID>) -> some View {
        if completed {
            Button("标记为已观看", systemImage: "flag.fill") {
                for id in selected { library.markWatched(id: id) }
                finishSelection()
            }
            Button("标记为未观看", systemImage: "flag") {
                for id in selected { library.markUnwatched(id: id) }
                finishSelection()
            }
        } else {
            let active = selected.filter { jobs[$0]?.active == true }
            let stopped = selected.filter { jobs[$0]?.active == false }
            Button("暂停", systemImage: "pause.fill") {
                change(active, pause: true)
                finishSelection()
            }.disabled(active.isEmpty)
            Button("继续", systemImage: "play.fill") {
                change(stopped, pause: false)
                finishSelection()
            }.disabled(stopped.isEmpty)
        }
        Divider()
        Button("删除", systemImage: "trash", role: .destructive) { deleting = selected }
    }

    private func controls(_ rows: [MediaItem], ids: Set<UUID>) -> some View {
        HStack {
            if completed {
                Text(fileSize(rows.reduce(0) { $0 + (storage.files[$1.id]?.size ?? 0) }))
                Spacer()
                Menu {
                    Picker("排序", selection: $sort) {
                        Text("下载时间").tag(0)
                        Text("名称").tag(1)
                        Text("文件大小").tag(2)
                    }
                } label: { Label("排序", systemImage: "arrow.up.arrow.down") }
            } else {
                let active = ids.filter { jobs[$0]?.active == true }
                let stopped = ids.filter { jobs[$0]?.active == false }
                Text(rateText(rows.reduce(0.0) { $0 + speed($1.id) })).monospacedDigit()
                Spacer()
                Button("全部暂停") { change(active, pause: true) }.disabled(active.isEmpty)
                Button("全部继续") { change(stopped, pause: false) }.disabled(stopped.isEmpty)
            }
        }.font(.subheadline).disabled(busy)
    }

    private func speed(_ id: UUID) -> Double {
        guard let job = jobs[id], job.phase == .running, ProcessInfo.processInfo.systemUptime - job.sampled < 6 else { return 0 }
        return job.rate
    }

    private func change(_ ids: Set<UUID>, pause: Bool) {
        busy = true
        Task {
            let ordered = ids.sorted { (jobs[$0]?.created ?? .distantPast) < (jobs[$1]?.created ?? .distantPast) }
            await library.updateDownloads(ordered, pause: pause)
            busy = false
        }
    }

    @ViewBuilder private func row(_ item: MediaItem) -> some View {
        if editing {
            Button {
                if !selection.insert(item.id).inserted { selection.remove(item.id) }
            } label: {
                HStack {
                    Image(systemName: selection.contains(item.id) ? "checkmark.square.fill" : "square")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(selection.contains(item.id) ? LucentUI.selectionTint : Color.secondary)
                    details(item)
                }.contentShape(Rectangle())
            }.lucentContentButtonStyle()
                .accessibilityAddTraits(selection.contains(item.id) ? .isSelected : [])
        } else if completed {
            NavigationLink { MediaDetailView(itemID: item.id) } label: { details(item) }
        } else if let job = jobs[item.id] {
            HStack {
                details(item)
                Button { change([item.id], pause: job.active) } label: {
                    Gauge(value: job.fraction) {
                        Text(job.active ? "暂停" : "继续下载")
                    } currentValueLabel: {
                        Image(systemName: job.active ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .semibold))
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(.accentColor)
                    .scaleEffect(0.64)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(job.active ? "暂停" : job.phase == .failed ? "重试" : "继续下载")
                .accessibilityValue(job.total > 0 ? job.fraction.formatted(.percent) : fileSize(job.bytes))
                .buttonStyle(.borderless).disabled(busy)
            }
        }
    }

    private func rateText(_ rate: Double) -> String {
        rate < 1 ? "0 B/s" : fileSize(Int64(rate)) + "/s"
    }

    private func details(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Group {
                if case .episode(let series, let season, let number, _) = item.identity {
                    HStack(spacing: 6) {
                        Text(series).lineLimit(1)
                        Text("第 \(season) 季 第 \(number) 集").layoutPriority(1)
                    }
                } else {
                    Text(item.title).lineLimit(1)
                }
            }.font(.headline)
            if completed, let file = storage.files[item.id] {
                Text(fileSize(file.size) + " · " + file.date.formatted(date: .abbreviated, time: .omitted))
                    .foregroundStyle(.secondary)
            } else if let job = jobs[item.id] {
                HStack(spacing: 8) {
                    Text(job.total > 0 ? fileSize(job.bytes) + " / " + fileSize(job.total) : fileSize(job.bytes))
                    status(job, id: item.id)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                if let message = job.message, job.phase == .paused || job.phase == .failed {
                    Text(message).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
    }

    @ViewBuilder private func status(_ job: DownloadJob, id: UUID) -> some View {
        switch job.phase {
        case .waiting: Text("排队中")
        case .retrying: Text("等待重试")
        case .network: Text(NetworkUsagePolicy.shared.route == .cellular ? "等待 Wi-Fi" : "等待网络")
        case .running: Text(rateText(speed(id)))
        case .paused: Text("已暂停")
        case .failed: Text("下载失败")
        }
    }
}

private struct DownloadPreferences: View {
    @EnvironmentObject private var library: LibraryStore
    @AppStorage(DownloadOptions.tasks) var tasks = 2
    @AppStorage(DownloadOptions.streams) var streams = 0
    @AppStorage(DownloadOptions.retries) var retries = 3
    @AppStorage(DownloadOptions.reserve) var reserve = 5
    @AppStorage(NetworkUsagePolicy.downloadKey) var cellular = false

    var body: some View {
        Form {
            Section {
                Picker("同时下载任务数", selection: $tasks) {
                    ForEach(1...5, id: \.self) { Text(String($0)).tag($0) }
                }
                Picker("单任务并发连接", selection: $streams) {
                    Text("自动").tag(0)
                    ForEach([1,2,4,8], id: \.self) { Text(String($0)).tag($0) }
                }
                Picker("失败自动重试", selection: $retries) {
                    ForEach([0,1,2,3,5], id: \.self) { Text("\($0) 次").tag($0) }
                }
            } footer: { Text("并发连接数从下一次下载生效。仅对支持分片和版本校验的 HTTP 文件启用。") }
            Section {
                Picker("最低预留空间", selection: $reserve) {
                    ForEach([1,2,5,10,20], id: \.self) { Text("\($0) GB").tag($0) }
                }
                #if os(iOS)
                Toggle("允许移动网络下载", isOn: $cellular)
                #endif
            }
        }
        .formStyle(.grouped)
        .navigationTitle("下载设置")
        .lucentNavigationTitleStyle()
        .onChange(of: tasks) { _, _ in library.scheduleDownloads() }
        .onChange(of: cellular) { _, _ in NetworkUsagePolicy.notifySettingsChanged() }
    }
}
#endif
