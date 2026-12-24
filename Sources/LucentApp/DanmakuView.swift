import SwiftUI
import CoreText
import QuartzCore

@MainActor final class DanmakuModel: ObservableObject {
    @Published private(set) var comments: [DanmakuComment] = []
    @Published private(set) var source = "未选择弹幕"
    @Published private(set) var revision = UUID()
    @Published var status: String?
    private var generation = UUID()
    private var activeItemID: UUID?

    private func seriesKeys(for item: MediaItem) -> [String] {
        guard case .episode(let series, let season, _, _) = item.identity else { return [] }
        let key = "lucent.danmaku.series.\(series).\(season)"
        guard let id = item.metadata?.providerID, id > 0 else { return [key] }
        return [key, "lucent.danmaku.series.\(id).\(season)"]
    }

    func load(for item: MediaItem, enabled: Bool, servers: [DandanplayClient.Server]) async {
        if activeItemID != item.id {
            activeItemID = item.id
            comments = []
            source = "未选择弹幕"
            revision = UUID()
        }
        if comments.isEmpty { await restore(for: item.id) }
        guard enabled, !Task.isCancelled else { return }
        let keys = seriesKeys(for: item)
        if !comments.isEmpty {
            // Promote older preferences indexed by metadata to the series/season key.
            if let key = keys.first, UserDefaults.standard.object(forKey: key) == nil {
                let existing = keys.dropFirst().compactMap { UserDefaults.standard.stringArray(forKey: $0) }.first
                let sourceParts = source.components(separatedBy: " · ")
                let server = servers.first { $0.name == sourceParts.first }
                if let existing {
                    UserDefaults.standard.set(existing, forKey: key)
                } else if let server, sourceParts.count == 3 {
                    UserDefaults.standard.set([server.id, sourceParts[1]], forKey: key)
                }
            }
            return
        }
        let request = generation
        let preference = keys.compactMap { UserDefaults.standard.stringArray(forKey: $0) }.first
        var ordered = servers
        if let preferredID = preference?.first, let index = ordered.firstIndex(where: { $0.id == preferredID }) {
            ordered.insert(ordered.remove(at: index), at: 0)
        }
        for server in ordered {
            guard !Task.isCancelled, generation == request else { return }
            do {
                let preferredTitle = preference?.first == server.id ? preference?.last : nil
                guard let match = try await DandanplayClient.exactMatch(for: item, server: server, preferredTitle: preferredTitle) else { continue }
                let data = try await DandanplayClient.comments(episodeID: match.id, server: server)
                guard !Task.isCancelled, generation == request else { return }
                try await installMatch(match, data: data, item: item)
                return
            } catch {
                guard generation == request else { return }
            }
        }
    }

    func installMatch(_ match: DandanplayClient.Episode, data: Data, item: MediaItem) async throws {
        guard activeItemID == item.id else { throw CancellationError() }
        try await install(data: data, source: "\(match.server.name) · \(match.anime) · \(match.title)", itemID: item.id)
        for key in seriesKeys(for: item) {
            UserDefaults.standard.set([match.server.id, match.anime], forKey: key)
        }
    }
    private struct Saved: Codable, Sendable { let comments: [DanmakuComment]; let source: String }
    private static func url(_ id: UUID) -> URL {
        #if os(tvOS)
        let directory: FileManager.SearchPathDirectory = .cachesDirectory
        #else
        let directory: FileManager.SearchPathDirectory = .applicationSupportDirectory
        #endif
        return FileManager.default.urls(for: directory, in: .userDomainMask)[0]
            .appendingPathComponent("Danmaku", isDirectory: true).appendingPathComponent(id.uuidString + ".json")
    }
    func restore(for id: UUID) async {
        let request = UUID(); generation = request
        let url = Self.url(id)
        let saved = await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url), data.count <= 25_000_000 else { return Optional<Saved>.none }
            return try? JSONDecoder().decode(Saved.self, from: data)
        }.value
        guard generation == request, !Task.isCancelled, let saved else { return }
        comments = saved.comments; source = saved.source; revision = UUID()
    }
    func install(data: Data, source: String, itemID: UUID) async throws {
        let request = UUID(); generation = request
        let url = Self.url(itemID)
        let values = try await Task.detached(priority: .userInitiated) {
            let values = try DanmakuParser.parse(data)
            guard !values.isEmpty else { throw DanmakuError.noComments }
            if let encoded = try? JSONEncoder().encode(Saved(comments: values, source: source)) {
                DanmakuCache.store(encoded, at: url)
            }
            return values
        }.value
        guard generation == request, !Task.isCancelled else { throw CancellationError() }
        comments = values; self.source = source; revision = UUID(); status = nil
    }
    func clear(for id: UUID) {
        generation = UUID(); comments = []; source = "未选择弹幕"; revision = UUID()
        try? FileManager.default.removeItem(at: Self.url(id))
    }
}

/// Precomputes collision-free lanes; drawing only visits the current time window.
struct DanmakuLayout: Sendable {
    struct Entry: Sendable {
        let comment: DanmakuComment
        let lane: Int
        let width: Double
        let mode: DanmakuComment.Mode
    }
    let id = UUID()
    let entries: [Entry]
    let duration: Double
    let lanes: Int
    init(comments: [DanmakuComment], width: Double, height: Double, fontSize: Double,
         area: Double, duration: Double, scrollFixedComments: Bool) {
        self.duration = duration
        lanes = max(1, min(24, Int(max(0, height - 80) * area / (fontSize + 9))))
        var moving = [Entry?](repeating: nil, count: lanes)
        var fixed = [Double](repeating: -.infinity, count: lanes)
        var result: [Entry] = []
        for comment in comments {
            let length = comment.text.unicodeScalars.reduce(0.0) { $0 + ($1.value < 128 ? 0.62 : 1) }
            let textWidth = max(fontSize, length * fontSize) + 16
            let mode = scrollFixedComments ? .scroll : comment.mode
            if mode == .scroll {
                if let lane = moving.indices.first(where: { index in
                    guard let previous = moving[index] else { return true }
                    let gap = comment.time - previous.comment.time
                    let oldSpeed = (width + previous.width) / duration
                    let speed = (width + textWidth) / duration
                    let cleared = gap * oldSpeed - previous.width
                    guard cleared > 24 else { return false }
                    return speed <= oldSpeed || cleared - (speed - oldSpeed) * max(0, duration - gap) > 24
                }) {
                    let entry = Entry(comment: comment, lane: lane, width: textWidth, mode: mode)
                    moving[lane] = entry; result.append(entry)
                }
            } else if let lane = fixed.indices.first(where: { fixed[$0] <= comment.time }) {
                fixed[lane] = comment.time + duration
                result.append(.init(comment: comment, lane: lane, width: textWidth, mode: mode))
            }
        }
        entries = result
    }
    func active(at time: Double, lookAhead: Double = 0) -> ArraySlice<Entry> {
        func lower(_ target: Double) -> Int {
            var lo = 0, hi = entries.count
            while lo < hi { let mid = (lo + hi) / 2; if entries[mid].comment.time < target { lo = mid + 1 } else { hi = mid } }
            return lo
        }
        return entries[lower(time - duration)..<lower(time + lookAhead + 0.00001)]
    }
}

private enum DanmakuFontSize {
    static let defaultValue = 16.0

    static func normalized(_ value: Double) -> Double {
        value == 17 ? defaultValue : value
    }
}

struct DanmakuOverlay: View {
    let comments: [DanmakuComment]
    let time: Double
    let playing: Bool
    let rate: Double
    let headroom: CGFloat
    @AppStorage("lucent.danmaku.opacity") private var opacity = 0.8
    @AppStorage("lucent.danmaku.fontSize") private var savedFontSize = DanmakuFontSize.defaultValue
    @AppStorage("lucent.danmaku.area") private var area = 0.5
    @AppStorage("lucent.danmaku.duration") private var duration = 12.0
    @AppStorage("lucent.danmaku.offset") private var offset = 0.0
    @AppStorage("lucent.danmaku.blocked") private var blocked = ""
    @AppStorage("lucent.danmaku.scrollFixedComments") private var scrollFixedComments = false
    @State private var layout: DanmakuLayout?
    @Environment(\.displayScale) private var scale

    var body: some View {
        let fontSize = DanmakuFontSize.normalized(savedFontSize)
        GeometryReader { geometry in
            DanmakuSurface(layout: layout, size: geometry.size, fontSize: fontSize, scale: scale,
                           time: time - offset, rate: playing ? rate : 0, headroom: headroom)
            .task(id: "\(geometry.size)|\(comments.count)|\(fontSize)|\(area)|\(duration)|\(blocked)|\(scrollFixedComments)") {
                let comments = self.comments, size = geometry.size
                let words = blocked.components(separatedBy: .newlines).filter { !$0.isEmpty }
                let font = fontSize, area = area, duration = duration
                let scrollFixedComments = self.scrollFixedComments
                let value = await Task.detached(priority: .userInitiated) {
                    DanmakuLayout(comments: comments.filter { comment in !words.contains { comment.text.localizedCaseInsensitiveContains($0) } },
                                  width: size.width, height: size.height, fontSize: font, area: area,
                                  duration: duration, scrollFixedComments: scrollFixedComments)
                }.value
                guard !Task.isCancelled else { return }; layout = value
            }
        }
        .opacity(opacity).allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct DanmakuSurface {
    let layout: DanmakuLayout?
    let size: CGSize
    let fontSize: Double
    let scale: CGFloat
    let time: Double
    let rate: Double
    let headroom: CGFloat

    @MainActor func makeCoordinator() -> DanmakuRenderer { DanmakuRenderer() }
}

#if os(macOS)
extension DanmakuSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = CALayer()
        view.wantsLayer = true
        view.layer?.addSublayer(context.coordinator.track)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { context.coordinator.update(self) }
}
#else
extension DanmakuSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.layer.addSublayer(context.coordinator.track)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.update(self) }
}
#endif

// The track's local time is media time plus a bias (CA reserves beginTime zero).
@MainActor private final class DanmakuRenderer {
    let track = CALayer()
    private let bias = 3600.0
    private var scene: DanmakuSurface?
    private var lastSample: Double?
    private var layers: [Int: CALayer] = [:]
    private var pending: [Int: Task<Void, Never>] = [:]
    private var wake: Task<Void, Never>?
    private let painter = DanmakuPainter()

    func update(_ next: DanmakuSurface) {
        guard let layout = next.layout, let parent = track.superlayer else { return }
        let changed = scene?.layout?.id != layout.id || scene?.size != next.size ||
            scene?.scale != next.scale || scene?.fontSize != next.fontSize
        let relight = !changed && scene?.headroom != next.headroom
        let now = CACurrentMediaTime()
        guard changed || relight || scene?.rate != next.rate || lastSample != next.time else { return }
        lastSample = next.time
        let drift = abs(track.convertTime(now, from: nil) - bias - next.time)
        let sync = changed || scene?.rate != next.rate || drift > 0.12 ||
            (next.rate == 0 && scene?.time != next.time)
        guard sync || relight else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if changed {
            for layer in layers.values { layer.removeFromSuperlayer() }
            layers.removeAll()
            track.frame = CGRect(origin: .zero, size: next.size)
            track.masksToBounds = true
        }
        if changed || relight {
            for task in pending.values { task.cancel() }
            pending.removeAll()
        }
        scene = next
        if sync {
            track.beginTime = parent.convertTime(now, from: nil)
            track.timeOffset = bias + next.time
            track.speed = Float(next.rate)
        }
        refresh(relight: relight)
    }

    private func refresh(relight: Bool = false) {
        wake?.cancel()
        guard let scene, let layout = scene.layout else { return }
        let time = track.convertTime(CACurrentMediaTime(), from: nil) - bias
        let lead = max(1, scene.rate)
        let window = layout.active(at: time, lookAhead: lead).indices
        for (id, layer) in layers where !window.contains(id) {
            layer.removeFromSuperlayer()
            layers[id] = nil
        }
        for (id, task) in pending where !window.contains(id) {
            task.cancel()
            pending[id] = nil
        }
        for id in window where (relight || layers[id] == nil) && pending[id] == nil {
            let entry = layout.entries[id]
            pending[id] = Task { [weak self, painter] in
                let image = await painter.draw(entry.comment, font: scene.fontSize, scale: scene.scale, headroom: scene.headroom)
                guard !Task.isCancelled, let self else { return }
                self.pending[id] = nil
                if let image { self.install(image, entry: entry, id: id) }
            }
        }
        guard scene.rate > 0 else { return }
        // Let Core Animation handle starts and expirations between batches.
        let next = window.endIndex
        var delay: Double
        if next < layout.entries.count {
            delay = max(0.25, (layout.entries[next].comment.time - lead - time) / scene.rate)
        } else if let last = window.last {
            delay = max(0.25, (layout.entries[last].comment.time + layout.duration - time) / scene.rate + 0.01)
        } else { return }
        if !window.isEmpty { delay = min(delay, layout.duration / scene.rate + 0.1) }
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(min(delay, 600)))
            if !Task.isCancelled { self?.refresh() }
        }
    }

    private func install(_ image: CGImage, entry: DanmakuLayout.Entry, id: Int) {
        guard let scene, let layout = scene.layout else { return }
        // Replace just the bitmap so the existing animation stays on its timeline.
        let layer = layers[id] ?? CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if #available(iOS 26, tvOS 26, macOS 26, *) {
            layer.preferredDynamicRange = image.contentHeadroom > 1 ? .high : .standard
        } else {
            #if os(iOS) || os(macOS)
            layer.wantsExtendedDynamicRangeContent = image.contentHeadroom > 1
            #endif
        }
        layer.contents = image
        guard layers[id] == nil else { return }
        layer.contentsScale = scene.scale
        layer.bounds.size = CGSize(width: CGFloat(image.width) / scene.scale, height: CGFloat(image.height) / scene.scale)
        let inset = Double(entry.lane) * (scene.fontSize + 9)
        let top = entry.mode == .bottom ? scene.size.height - 100 - inset : 12 + inset
        var y = top - 3 + layer.bounds.height / 2
        #if os(macOS)
        y = scene.size.height - y
        #endif
        let dx = layer.bounds.width / 2 - 3
        layer.position = CGPoint(x: (scene.size.width - entry.width) / 2 + dx, y: y)
        layer.opacity = 0
        let visible = CABasicAnimation(keyPath: "opacity")
        visible.fromValue = 1
        visible.toValue = 1
        visible.duration = layout.duration
        let group = CAAnimationGroup()
        group.animations = [visible]
        if entry.mode == .scroll {
            let motion = CABasicAnimation(keyPath: "position.x")
            motion.fromValue = scene.size.width + dx
            motion.toValue = dx - entry.width
            motion.duration = layout.duration
            group.animations?.append(motion)
        }
        group.beginTime = bias + entry.comment.time
        group.duration = layout.duration
        group.isRemovedOnCompletion = false
        track.addSublayer(layer)
        layer.add(group, forKey: "comment")
        layers[id] = layer
    }
}

// Serialize rasterization off the UI actor, including the soft shadow.
private actor DanmakuPainter {
    func draw(_ comment: DanmakuComment, font: CGFloat, scale: CGFloat, headroom: CGFloat) -> CGImage? {
        guard !Task.isCancelled, let face = CTFontCreateUIFontForLanguage(.emphasizedSystem, font, nil) else { return nil }
        let rgb = comment.color
        func channel(_ value: UInt32) -> CGFloat {
            let c = CGFloat(value & 255) / 255
            return c + 0.32 * c * (1 - c)
        }
        let color = CGColor(red: channel(rgb >> 16), green: channel(rgb >> 8),
                            blue: channel(rgb), alpha: 1)
        let extended = headroom > 1 ? CGColorSpace(name: CGColorSpace.extendedLinearSRGB) : nil
        var ink = color
        if let extended, let components = color.converted(to: extended, intent: .relativeColorimetric,
                                                           options: nil)?.components, components.count == 4 {
            let boosted = components.prefix(3).map { $0 * headroom } + [1]
            ink = CGColor(colorSpace: extended, components: boosted) ?? color
        }
        let string = NSAttributedString(string: comment.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): face,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink
        ])
        let line = CTLineCreateWithAttributedString(string)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let pixels = min(8192, Int(ceil((width + 6) * scale)))
        let height = Int(ceil((ascent + descent + 6) * scale))
        let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let bitmap: CGBitmapInfo = extended == nil ? format : [format, .floatComponents, .byteOrder16Little]
        guard height <= 512, let context = CGContext(data: nil, width: pixels, height: height,
            bitsPerComponent: extended == nil ? 8 : 16, bytesPerRow: 0, space: extended ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmap.rawValue) else {
            return headroom > 1 ? draw(comment, font: font, scale: scale, headroom: 1) : nil
        }
        context.scaleBy(x: scale, y: scale)
        let origin = CGPoint(x: 3, y: (descent * scale).rounded() / scale + 3)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: scale, color: CGColor(gray: 0, alpha: 0.9))
        context.textPosition = origin
        CTLineDraw(line, context)
        context.restoreGState()
        // Reinforce partially covered pixels once in the cached bitmap, without a stroke.
        context.setAlpha(0.65)
        context.textPosition = origin
        CTLineDraw(line, context)
        guard let image = context.makeImage() else { return nil }
        guard extended != nil else { return image }
        return CGImageCreateCopyWithContentHeadroom(Float(headroom), image) ?? image
    }
}

struct DanmakuSettingsView: View {
    @ObservedObject var model: DanmakuModel
    let item: MediaItem
    let close: () -> Void
    #if os(tvOS)
    var panelFocus: FocusState<String?>.Binding? = nil
    var onContentHeight: ((CGFloat) -> Void)? = nil
    static let toggleFocusID = "danmaku-enabled"
    #endif
    @AppStorage("lucent.danmaku.hdrBrightness") private var hdrBrightness = PlaybackHDRBrightness.defaultValue
    @AppStorage("lucent.danmaku.enabled") private var enabled = false
    @AppStorage("lucent.danmaku.opacity") private var opacity = 0.8
    @AppStorage("lucent.danmaku.fontSize") private var savedFontSize = DanmakuFontSize.defaultValue
    @AppStorage("lucent.danmaku.area") private var area = 0.5
    @AppStorage("lucent.danmaku.duration") private var duration = 12.0
    @AppStorage("lucent.danmaku.offset") private var offset = 0.0
    @AppStorage(CustomDanmakuServers.key) private var customServersData = Data()
    @AppStorage("lucent.danmaku.selectedServer") private var selectedServerID = "official"
    @State private var query = ""
    private var servers: [DandanplayClient.Server] {
        // 弹弹play 官方源仅在代码内置凭据已配置时展示。
        (DandanplayCredentials.isConfigured ? [.official] : [])
            + CustomDanmakuServers.available(customServersData)
    }
    private var selectedServer: DandanplayClient.Server? {
        servers.first(where: { $0.id == selectedServerID }) ?? servers.first
    }
    @State private var matches: [DandanplayClient.Episode] = []
    @State private var busy = false
    @State private var searched = false
    @State private var status: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: sectionSpacing) {
                settingsSection("弹幕状态") {
                    #if os(tvOS)
                    if let panelFocus {
                        Toggle("显示弹幕", isOn: $enabled)
                            .televisionOption(panelFocus, id: Self.toggleFocusID)
                    } else {
                        Toggle("显示弹幕", isOn: $enabled)
                    }
                    #else
                    Toggle("显示弹幕", isOn: $enabled)
                        .tint(.gray)
                    #endif
                    if !model.comments.isEmpty { PlayerSettingAction("移除此影片弹幕", role: .destructive) { model.clear(for: item.id) } }
                }
                #if os(tvOS)
                Divider()
                #endif
                settingsSection("手动匹配") {
                    #if os(tvOS)
                    let sources = servers
                    TelevisionSettingMenu(title: "来源", selection: $selectedServerID,
                                          choices: sources.map(\.id)) { id in
                        sources.first { $0.id == id }?.name ?? "未配置".lucentLocalized
                    }
                    .equatable()
                    .disabled(busy || sources.isEmpty)
                    #else
                    settingsMenu("来源", value: servers.isEmpty ? "未配置" : selectedServer?.name ?? "未配置") {
                        Picker("来源", selection: $selectedServerID) {
                            ForEach(servers) { server in Text(server.name).tag(server.id) }
                        }
                    }.disabled(busy || servers.isEmpty)
                    #endif
                    TextField("影片或剧集名称", text: $query)
                        .submitLabel(.search)
                        .onSubmit { if query.count >= 2 && !busy { search() } }
                    Button("搜索弹幕", systemImage: "magnifyingglass") { search() }.playerSettingRow().disabled(query.count < 2 || busy)
                    if item.metadata != nil {
                        Button("按影片资料匹配当前集", systemImage: "sparkles") { search(precise: true) }.playerSettingRow().disabled(busy)
                    }
                    if busy { ProgressView() }
                    if let status {
                        Text(LocalizedStringKey(status))
                            #if os(tvOS)
                            .font(.system(size: 18))
                            .padding(.horizontal, 22).padding(.vertical, 6)
                            .fixedSize(horizontal: false, vertical: true)
                            #else
                            .font(.footnote)
                            #endif
                            .foregroundStyle(.secondary)
                    }
                    if searched && !busy && matches.isEmpty { Text("没有匹配结果，请尝试原文名称。 ").foregroundStyle(.secondary) }
                    ForEach(matches) { match in
                        Button {
                            busy = true; status = nil
                            Task {
                                defer { busy = false }
                                do {
                                    let data = try await DandanplayClient.comments(episodeID: match.id, server: match.server)
                                    try await model.installMatch(match, data: data, item: item)
                                    enabled = true; close()
                                } catch { status = DanmakuError.message(for: error) }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(match.anime).font(.system(size: PlayerControlStyle.scaled(14)))
                                Text(match.title).font(.caption).foregroundStyle(.secondary)
                            }
                        }.playerSettingRow().disabled(busy)
                    }

                }
                #if os(tvOS)
                Divider()
                #endif
                settingsSection("显示") {
                    displayPicker("不透明度", selection: $opacity, values: [0.2, 0.4, 0.6, 0.8, 1]) {
                        $0.formatted(.percent.precision(.fractionLength(0)))
                    }
                    displayPicker("HDR 亮度", selection: $hdrBrightness, values: PlaybackHDRBrightness.choices,
                                  format: PlaybackHDRBrightness.label)
                    displayPicker("字号", selection: Binding(
                        get: { DanmakuFontSize.normalized(savedFontSize) },
                        set: { savedFontSize = $0 }
                    ), values: [14, DanmakuFontSize.defaultValue, 20, 24, 28, 32, 36]) {
                        $0.formatted(.number.precision(.fractionLength(0...2)))
                    }
                    displayPicker("显示区域", selection: $area, values: [0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 1]) {
                        $0.formatted(.percent.precision(.fractionLength(0)))
                    }
                    displayPicker("滚动时长", selection: $duration, values: [4, 6, 8, 10, 12, 14]) {
                        $0.formatted(.number.precision(.fractionLength(0...2))) + " s"
                    }
                }
                #if os(tvOS)
                Divider()
                #endif
                settingsSection("时间同步") {
                    #if os(tvOS)
                    televisionAdjustment("时间偏移", value: "\(offset.formatted(.number.precision(.fractionLength(1)))) 秒",
                                         decreaseLabel: "提前半秒", increaseLabel: "延后半秒",
                                         decrease: { offset = max(-120, offset - 0.5) },
                                         increase: { offset = min(120, offset + 0.5) })
                    PlayerSettingAction("重置偏移") { offset = 0 }
                    #else
                    LabeledContent("时间偏移") {
                        HStack {
                            Button { offset = max(-120, offset - 0.5) } label: {
                                Image(systemName: "minus")
                            }
                            .accessibilityLabel("提前半秒")
                            .disabled(offset <= -120)
                            Text("\(offset.formatted(.number.precision(.fractionLength(1)))) 秒")
                            Button { offset = min(120, offset + 0.5) } label: {
                                Image(systemName: "plus")
                            }
                            .accessibilityLabel("延后半秒")
                            .disabled(offset >= 120)
                        }
                    }
                    Button("重置偏移") { offset = 0 }.disabled(offset == 0)
                    #endif
                }
            }
            .font(.system(size: PlayerControlStyle.scaled(13)))
            #if os(tvOS)
            .padding(10)
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { onContentHeight?($0) }
            #else
            .padding(16)
            #endif
        }
            .task {
                query = item.identity?.seriesName ?? item.metadata?.localizedTitle ?? item.title
                selectedServerID = selectedServer?.id ?? selectedServerID
            }
            .onChange(of: selectedServerID) { _, _ in matches = []; searched = false; status = nil }
            .onChange(of: customServersData) { _, _ in
                selectedServerID = selectedServer?.id ?? selectedServerID
                matches = []; searched = false; status = nil
            }
    }

    private var sectionSpacing: CGFloat {
        #if os(tvOS)
        0
        #else
        22
        #endif
    }

    private func settingsSection<Content: View>(_ title: String?, @ViewBuilder content: () -> Content) -> some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
        #else
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(LocalizedStringKey(title)).font(.system(size: PlayerControlStyle.scaled(12), weight: .semibold)).foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 12, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(PlayerControlStyle.rowFill, in: RoundedRectangle(cornerRadius: 14))
        }
        #endif
    }
    private func search(precise: Bool = false) {
        guard let endpoint = selectedServer else {
            status = "请先在设置的弹幕服务中配置自定义弹幕服务器。"
            return
        }
        busy = true; status = nil; matches = []
        Task {
            defer { busy = false }
            do {
                let episode: Int?
                if case .episode(_, _, let number, _) = item.identity { episode = number } else { episode = nil }
                let values = try await DandanplayClient.search(query,
                    tmdbID: precise ? item.metadata?.providerID : nil,
                    movie: item.identity?.seriesName == nil, episode: precise ? episode : nil, server: endpoint)
                guard endpoint == selectedServer, !Task.isCancelled else { return }
                matches = values
                searched = true
                if precise && matches.isEmpty { status = "资料未匹配到弹幕，可改用片名搜索后手动选集。" }
            }
            catch { status = DanmakuError.message(for: error) }
        }
    }
    private func displayPicker(_ title: LocalizedStringKey, selection: Binding<Double>,
                               values: [Double], format: @escaping (Double) -> String) -> some View {
        let current = selection.wrappedValue
        let options = values.contains(current) ? values : (values + [current]).sorted()
        #if os(tvOS)
        return TelevisionSettingMenu(title: title, selection: selection, choices: options, format: format)
            .equatable()
        #else
        return settingsMenu(title, value: format(current)) {
            Picker(title, selection: selection) {
                ForEach(options, id: \.self) { value in
                    Text(format(value)).tag(value)
                }
            }
        }
        #endif
    }

    #if os(tvOS)
    private func televisionAdjustment(_ title: LocalizedStringKey, value: String,
                                      decreaseLabel: LocalizedStringKey, increaseLabel: LocalizedStringKey,
                                      decrease: @escaping () -> Void, increase: @escaping () -> Void) -> some View {
        TelevisionPlaybackAdjustmentRow(title: title, value: value,
            decreaseLabel: decreaseLabel, increaseLabel: increaseLabel,
            decrease: decrease, increase: increase)
    }
    #endif

    #if !os(tvOS)
    private func settingsMenu<Content: View>(_ title: LocalizedStringKey, value: String,
                                              @ViewBuilder content: @escaping () -> Content) -> some View {
        LabeledContent(title) {
            Menu(content: content) {
                Text(value)
                    .font(.system(size: PlayerControlStyle.scaled(13)))
                    .lineLimit(1)
            }
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(value))
        }
    }
    #endif
}
