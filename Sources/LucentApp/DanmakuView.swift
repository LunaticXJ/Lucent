import SwiftUI
import CoreText
import QuartzCore

@MainActor final class DanmakuModel: ObservableObject {
    @Published private(set) var comments: [DanmakuComment] = []
    struct Origin: Codable, Sendable {
        let serverID: String?
        let name: String
        let anime: String
        let episode: String
        let episodeID: Int64?
        let manual: Bool?

        init(_ match: DandanplayClient.Episode, manual: Bool) {
            self.manual = manual
            serverID = match.server.id
            name = match.server.name
            anime = match.anime
            episode = match.title
            episodeID = match.id
        }

        init(legacy: String) {
            manual = nil
            let parts = legacy.components(separatedBy: " · ")
            serverID = nil
            name = parts.first ?? ""
            anime = parts.dropFirst().first ?? ""
            episode = parts.dropFirst(2).joined(separator: " · ")
            episodeID = nil
        }

        var summary: String { [name, anime, episode].joined(separator: " · ") }
    }
    @Published private(set) var origin: Origin?
    @Published private(set) var revision = UUID()
    enum Phase: String {
        case loading = "正在加载中…"
        case failed = "加载失败"
        case loaded = "加载完成"
    }
    @Published private(set) var phase: Phase = .loading
    @Published private(set) var manualMatch: Bool?
    var phaseLabel: String {
        if phase == .failed, let status, !status.isEmpty { return status }
        if phase == .loading { return phase.rawValue.lucentLocalized }
        guard let manualMatch else { return phase.rawValue.lucentLocalized }
        return (manualMatch ? "手动".lucentLocalized : "自动".lucentLocalized) + phase.rawValue.lucentLocalized
    }
    @Published private(set) var status: String?
    func cacheChoices(_ values: [DandanplayClient.Episode], match: DandanplayClient.Episode) {
        let choices = values.filter { $0.anime == match.anime && $0.server == match.server }
        guard choices.count > 1 else { return }
        Task.detached(priority: .utility) {
            DandanplayClient.saveEpisodes(choices, server: match.server, anime: match.anime)
        }
    }

    private var generation = UUID()
    private var activeItemID: UUID?

    private func seriesKeys(for item: MediaItem) -> [String] {
        guard case .episode(let series, let season, _, _) = item.identity else { return [] }
        let key = "lucent.danmaku.series.\(series).\(season)"
        guard let id = item.metadata?.providerID, id > 0 else { return [key] }
        return [key, "lucent.danmaku.series.\(id).\(season)"]
    }

    private func activate(_ id: UUID) {
        guard activeItemID != id else { return }
        generation = UUID()
        origin = nil
        activeItemID = id
        comments = []
        status = nil
        revision = UUID()
    }

    func load(for item: MediaItem, enabled: Bool, servers: [DandanplayClient.Server]) async {
        activate(item.id)
        guard !Task.isCancelled else { return }
        guard enabled else {
            generation = UUID()
            status = nil
            return
        }
        manualMatch = origin?.manual
        phase = .loading
        status = nil
        let request = UUID()
        generation = request
        if comments.isEmpty { await restore(for: item.id, request: request) }
        guard generation == request, !Task.isCancelled else { return }
        let keys = seriesKeys(for: item)
        if !comments.isEmpty {
            manualMatch = origin?.manual
            phase = .loaded
            return
        }
        manualMatch = false
        guard !servers.isEmpty else {
            phase = .failed
            status = "请先配置弹幕服务器"
            return
        }
        var failure: String?
        let preference = keys.compactMap { UserDefaults.standard.stringArray(forKey: $0) }.first
        for server in servers {
            guard !Task.isCancelled, generation == request else { return }
            do {
                let preferredTitle = preference?.first == server.id ? preference?.last : nil
                guard let match = try await DandanplayClient.exactMatch(for: item, server: server, preferredTitle: preferredTitle) else { continue }
                guard generation == request, !Task.isCancelled else { return }
                let data = try await DandanplayClient.comments(episodeID: match.id, server: server)
                guard !Task.isCancelled, generation == request else { return }
                try await installMatch(match, data: data, item: item, manual: false)
                return
            } catch {
                guard generation == request, !Task.isCancelled else { return }
                failure = DanmakuError.message(for: error)
            }
        }
        guard generation == request, !Task.isCancelled else { return }
        phase = .failed
        status = failure ?? "未自动匹配，请搜索弹幕选集"
    }

    func select(_ match: DandanplayClient.Episode, item: MediaItem) async throws {
        activate(item.id)
        let request = UUID()
        generation = request
        manualMatch = true
        phase = .loading
        status = nil
        do {
            let data = try await DandanplayClient.comments(episodeID: match.id, server: match.server)
            guard generation == request, !Task.isCancelled else { throw CancellationError() }
            try await installMatch(match, data: data, item: item, manual: true)
            UserDefaults.standard.set(match.server.id, forKey: "lucent.danmaku.selectedServer")
        } catch {
            if generation == request && activeItemID == item.id {
                phase = .failed
                status = DanmakuError.message(for: error)
            }
            throw error
        }
    }

    private func installMatch(_ match: DandanplayClient.Episode, data: Data, item: MediaItem, manual: Bool) async throws {
        guard activeItemID == item.id else { throw CancellationError() }
        try await install(data: data, origin: Origin(match, manual: manual), itemID: item.id, request: generation)
        for key in seriesKeys(for: item) {
            UserDefaults.standard.set([match.server.id, match.anime], forKey: key)
        }
    }
    private struct Saved: Codable, Sendable {
        let comments: [DanmakuComment]
        let source: String
        let origin: Origin?
    }
    private static func url(_ id: UUID) -> URL {
        #if os(tvOS)
        let directory: FileManager.SearchPathDirectory = .cachesDirectory
        #else
        let directory: FileManager.SearchPathDirectory = .applicationSupportDirectory
        #endif
        return FileManager.default.urls(for: directory, in: .userDomainMask)[0]
            .appendingPathComponent("Danmaku", isDirectory: true).appendingPathComponent(id.uuidString + ".json")
    }
    private func restore(for id: UUID, request: UUID) async {
        let url = Self.url(id)
        let saved = await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url), data.count <= 25_000_000 else { return Optional<Saved>.none }
            return try? JSONDecoder().decode(Saved.self, from: data)
        }.value
        guard generation == request, !Task.isCancelled, let saved else { return }
        guard !saved.comments.isEmpty else { return }
        origin = saved.origin ?? Origin(legacy: saved.source)
        comments = saved.comments
        revision = UUID()
    }
    private func install(data: Data, origin: Origin, itemID: UUID, request: UUID) async throws {
        let url = Self.url(itemID)
        let values = try await Task.detached(priority: .userInitiated) {
            let values = try DanmakuParser.parse(data)
            guard !values.isEmpty else { throw DanmakuError.noComments }
            if let encoded = try? JSONEncoder().encode(Saved(comments: values, source: origin.summary, origin: origin)) {
                DanmakuCache.store(encoded, at: url)
            }
            return values
        }.value
        guard generation == request, !Task.isCancelled else { throw CancellationError() }
        comments = values; self.origin = origin; revision = UUID(); status = nil; phase = .loaded
    }
    func clear(for id: UUID) {
        origin = nil
        generation = UUID(); comments = []; revision = UUID(); status = nil; phase = .failed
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
         area: Double, duration: Double, scrollFixedComments: Bool, spacing: Double = 1) {
        self.duration = duration
        lanes = max(1, min(24, Int(max(0, height - 80) * area / (fontSize + 9 * spacing))))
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
                    guard cleared > 24 * spacing else { return false }
                    return speed <= oldSpeed || cleared - (speed - oldSpeed) * max(0, duration - gap) > 24 * spacing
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
    @AppStorage("lucent.danmaku.spacing") private var spacing = 1.0
    @AppStorage("lucent.danmaku.stroke") private var stroke = 0.0
    @AppStorage("lucent.danmaku.opacity") private var opacity = 0.8
    @AppStorage("lucent.danmaku.fontSize") private var savedFontSize = DanmakuFontSize.defaultValue
    @AppStorage("lucent.danmaku.area") private var area = 0.5
    @AppStorage("lucent.danmaku.duration") private var duration = 12.0
    @AppStorage("lucent.danmaku.offset") private var offset = 0.0
    @AppStorage("lucent.danmaku.showScroll") private var showScroll = true
    @AppStorage("lucent.danmaku.showTop") private var showTop = true
    @AppStorage("lucent.danmaku.showBottom") private var showBottom = true
    @AppStorage("lucent.danmaku.scrollFixedComments") private var scrollFixedComments = false
    @State private var layout: DanmakuLayout?
    @Environment(\.displayScale) private var scale

    var body: some View {
        let fontSize = DanmakuFontSize.normalized(savedFontSize)
        GeometryReader { geometry in
            DanmakuSurface(layout: layout, stroke: stroke, spacing: spacing, size: geometry.size, fontSize: fontSize, scale: scale,
                           time: time - offset, rate: playing ? rate : 0, headroom: headroom)
            .task(id: "\(geometry.size)|\(comments.count)|\(fontSize)|\(area)|\(duration)|\(showScroll)|\(showTop)|\(showBottom)|\(scrollFixedComments)|\(spacing)") {
                let comments = self.comments, size = geometry.size
                let scroll = showScroll, top = showTop, bottom = showBottom
                let font = fontSize, area = area, duration = duration
                let spacing = self.spacing, convertFixed = self.scrollFixedComments
                let value = await Task.detached(priority: .userInitiated) {
                    DanmakuLayout(comments: comments.filter { comment in
                        switch comment.mode {
                        case .scroll: scroll
                        case .top: top
                        case .bottom: bottom
                        }
                    },
                                  width: size.width, height: size.height, fontSize: font, area: area,
                                  duration: duration, scrollFixedComments: convertFixed, spacing: spacing)
                }.value
                guard !Task.isCancelled else { return }; layout = value
            }
        }
        .opacity(min(1, max(0.05, opacity))).allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct DanmakuSurface {
    let layout: DanmakuLayout?
    let stroke: Double
    let spacing: Double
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
        let relight = !changed && (scene?.headroom != next.headroom || scene?.stroke != next.stroke)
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
                let image = await painter.draw(entry.comment, font: scene.fontSize, scale: scene.scale, headroom: scene.headroom, stroke: scene.stroke)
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
        let inset = Double(entry.lane) * (scene.fontSize + 9 * scene.spacing)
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
    func draw(_ comment: DanmakuComment, font: CGFloat, scale: CGFloat, headroom: CGFloat, stroke: Double) -> CGImage? {
        guard !Task.isCancelled, let face = CTFontCreateUIFontForLanguage(.system, font, nil) else { return nil }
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
            return headroom > 1 ? draw(comment, font: font, scale: scale, headroom: 1, stroke: stroke) : nil
        }
        context.scaleBy(x: scale, y: scale)
        let origin = CGPoint(x: 3, y: (descent * scale).rounded() / scale + 3)
        context.saveGState()
        if stroke > 0 {
            context.saveGState()
            context.setLineJoin(.round)
            context.setLineWidth(stroke * 2)
            context.setStrokeColor(CGColor(gray: 0, alpha: 1))
            context.setTextDrawingMode(.stroke)
            context.textPosition = origin
            CTLineDraw(line, context)
            context.restoreGState()
        }
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: scale, color: CGColor(gray: 0, alpha: 0.9))
        context.textPosition = origin
        CTLineDraw(line, context)
        context.restoreGState()
        // Reinforce partially covered pixels once in the cached bitmap, after the first pass.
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
    let openSearch: () -> Void
    let openDisplay: () -> Void
    @AppStorage("lucent.danmaku.hdrBrightness") private var hdrBrightness = PlaybackHDRBrightness.defaultValue
    @AppStorage("lucent.danmaku.enabled") private var enabled = false
    @AppStorage("lucent.danmaku.opacity") private var opacity = 0.8
    @AppStorage("lucent.danmaku.fontSize") private var savedFontSize = DanmakuFontSize.defaultValue
    @AppStorage("lucent.danmaku.area") private var area = 0.5
    @AppStorage("lucent.danmaku.duration") private var duration = 12.0
    @AppStorage("lucent.danmaku.offset") private var offset = 0.0
    @AppStorage("lucent.danmaku.showScroll") private var showScroll = true
    @AppStorage("lucent.danmaku.showTop") private var showTop = true
    @AppStorage("lucent.danmaku.showBottom") private var showBottom = true
    var body: some View {
        Toggle(isOn: $enabled) {
            Text("开启弹幕")
            if enabled { Text(verbatim: model.phaseLabel) }
            else { Text("已关闭") }
        }
        if enabled, model.phase == .loaded, !model.comments.isEmpty {
            if let origin = model.origin {
                let anime = origin.anime.isEmpty ? (item.identity?.seriesName ?? item.title) : origin.anime
                let selection = origin.episode.isEmpty ? anime : anime + " · " + origin.episode
                Menu {
                    #if os(tvOS)
                    Text("弹幕源")
                    #endif
                    Toggle(isOn: $showScroll) { Text("普通弹幕"); Text("\(model.comments.lazy.filter { $0.mode == .scroll }.count) 条弹幕") }
                    Toggle(isOn: $showTop) { Text("顶部弹幕"); Text("\(model.comments.lazy.filter { $0.mode == .top }.count) 条弹幕") }
                    Toggle(isOn: $showBottom) { Text("底部弹幕"); Text("\(model.comments.lazy.filter { $0.mode == .bottom }.count) 条弹幕") }
                } label: {
                    Text(verbatim: origin.name.isEmpty ? "弹幕源".lucentLocalized : origin.name)
                    Text(verbatim: selection)
                }
            }
        }
        Button("搜索弹幕", action: openSearch)
        Button("显示设置", action: openDisplay)
    }
}

struct DanmakuDisplayPanel: View {
    @AppStorage("lucent.danmaku.scrollFixedComments") private var scrollFixedComments = false
    @AppStorage("lucent.danmaku.offset") private var offset = 0.0
    @AppStorage("lucent.danmaku.fontSize") private var size = DanmakuFontSize.defaultValue
    @AppStorage("lucent.danmaku.stroke") private var stroke = 0.0
    @AppStorage("lucent.danmaku.spacing") private var spacing = 1.0
    @AppStorage("lucent.danmaku.duration") private var duration = 12.0
    @AppStorage("lucent.danmaku.opacity") private var opacity = 0.8
    @AppStorage("lucent.danmaku.area") private var area = 0.5
    @AppStorage("lucent.danmaku.hdrBrightness") private var brightness = PlaybackHDRBrightness.defaultValue
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("弹幕显示设置").playerDrawerHeading()
                Spacer()
            }.playerDrawerHeaderInsets()
            Divider()
            PlayerSettingRows {
                PlayerSettingGroup {
                    Toggle("固定弹幕转滚动", isOn: $scrollFixedComments).playerDrawerRowSize().drawerInitialFocus().id("drawerTop")
                    PlayerSettingDivider()
                    adjustment("显示区域", $area, 0.05...1, 0.05, 0.5, "%")
                    PlayerSettingDivider()
                    adjustment("弹幕速度", Binding(get: { 12 / max(1, duration) },
                                               set: { duration = 12 / $0 }), 0.5...3, 0.1, 1, "%")
                    PlayerSettingDivider()
                    adjustment("延迟显示", $offset, -120...120, 0.5, 0, " s")
                    PlayerSettingDivider()
                    adjustment("字体大小", $size, 10...48, 1, DanmakuFontSize.defaultValue)
                    PlayerSettingDivider()
                    adjustment("描边大小", $stroke, 0...3, 0.5, 0)
                    PlayerSettingDivider()
                    adjustment("间距大小", $spacing, 0...3, 0.1, 1, "%")
                    PlayerSettingDivider()
                    adjustment("不透明度", $opacity, 0.05...1, 0.05, 0.8, "%")
                    PlayerSettingDivider()
                    adjustment("HDR 亮度", $brightness, 1...3, 0.5, PlaybackHDRBrightness.defaultValue, "×")
                }
            }
        }.playerDrawerFont(.subheadline).frame(maxHeight: PlayerControlStyle.scaled(710))
    }

    private func adjustment(_ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                            _ step: Double, _ original: Double, _ suffix: String = "") -> some View {
        let number = value.wrappedValue * (suffix == "%" ? 100 : 1)
        #if os(tvOS)
        return TVPlayerAdjustment(title: title, value: Text(verbatim: number.formatted(.number.precision(.fractionLength(0...2))) + suffix),
            increase: { value.wrappedValue = min(range.upperBound, value.wrappedValue + step) },
            decrease: { value.wrappedValue = max(range.lowerBound, value.wrappedValue - step) },
            reset: { value.wrappedValue = original })
        #else
        return HStack(spacing: 6) {
            Text(title).lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            Text(verbatim: number.formatted(.number.precision(.fractionLength(0...2))) + suffix)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            PlayerValueStepper(title: title, value: value, range: range, step: step)
            Button { value.wrappedValue = original } label: {
                Image(systemName: "arrow.counterclockwise")
            }
                #if os(macOS)
                .buttonStyle(.plain)
                #else
                .lucentNativeGlassButton(circle: true)
                #endif
                .accessibilityLabel("重置")
        }.frame(minHeight: 48)
        #endif
    }
}

struct DanmakuSearchView: View {
    @ObservedObject var model: DanmakuModel
    let item: MediaItem
    let close: () -> Void
    @AppStorage("lucent.danmaku.enabled") private var enabled = false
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
    @State private var selectedMatchID: Int64?
    @State private var searched = false
    @State private var status: String?

    var body: some View {
        NavigationStack {
            #if os(tvOS)
            VStack(spacing: 0) {
                TVSecondaryPageHeader(title: "搜索弹幕", horizontalInset: 0) { EmptyView() }
                List {
                    searchControls
                    resultRows
                }.listStyle(.plain)
            }
            .tvPageMargins()
            .ignoresSafeArea(edges: .top)
            .toolbar(.hidden, for: .navigationBar)
            .background { TVAmbientBackground() }
            #else
            List {
                Section { searchControls }
                Section { resultRows } header: {
                    if !matches.isEmpty { Text("搜索结果") }
                }
            }
            #if os(macOS)
            .listStyle(.inset)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Text("搜索弹幕").font(.headline)
                    Spacer()
                    Button("完成") { close() }.keyboardShortcut(.defaultAction)
                }.padding()
            }
            #else
            .lucentPageTitle("搜索弹幕").lucentNavigationTitleStyle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", action: close) } }
            #endif
            #endif
        }
        .task {
            query = item.identity?.seriesName ?? item.metadata?.localizedTitle ?? item.title
            selectedServerID = selectedServer?.id ?? selectedServerID
            if let origin = model.origin, let server = selectedServer, origin.serverID == server.id {
                let cache = await Task.detached(priority: .utility) {
                    DandanplayClient.cachedEpisodes(server: server, anime: origin.anime)
                }.value
                guard let cache, !busy, !searched, selectedServer == server, !Task.isCancelled else { return }
                matches = cache.episodes
                searched = true
            }
        }
        .onChange(of: selectedServerID) { _, _ in matches = []; searched = false; status = nil }
        .onChange(of: customServersData) { _, _ in
            selectedServerID = selectedServer?.id ?? selectedServerID
            matches = []; searched = false; status = nil
        }
    }

    @ViewBuilder private var searchControls: some View {
        if servers.isEmpty {
            LabeledContent("来源", value: "未配置".lucentLocalized)
        } else {
            Picker("来源", selection: $selectedServerID) {
                ForEach(servers) { Text($0.name).tag($0.id) }
            }.pickerStyle(.menu).disabled(busy)
        }
        TextField("影片或剧集名称", text: $query)
            .submitLabel(.search)
            .onSubmit { if query.count >= 2 && !busy { search() } }
            .disabled(busy)
        Button("搜索弹幕", systemImage: "magnifyingglass") { search() }.disabled(query.count < 2 || busy)
        if item.metadata != nil {
            Button("按影片资料匹配当前集", systemImage: "sparkles") { search(precise: true) }.disabled(busy)
        }
        if selectedMatchID == nil { feedback("正在处理…") }
    }

    @ViewBuilder private func feedback(_ title: LocalizedStringKey) -> some View {
        if busy {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(title)
            }.font(.footnote)
        } else if let status {
            Text(LocalizedStringKey(status)).font(.footnote).foregroundStyle(.red)
        }
    }

    @ViewBuilder private var resultRows: some View {
        if searched && !busy && matches.isEmpty { Text("没有匹配结果，请尝试原文名称。 ").foregroundStyle(.secondary) }
        ForEach(matches) { match in
            Button {
                guard !busy else { return }
                selectedMatchID = match.id
                busy = true; status = nil
                Task {
                    defer { busy = false }
                    do {
                        try await model.select(match, item: item)
                        model.cacheChoices(matches, match: match)
                        enabled = true; close()
                    } catch { status = DanmakuError.message(for: error) }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(match.anime).font(.subheadline)
                    Text(match.title).font(.caption).foregroundStyle(.secondary)
                    if selectedMatchID == match.id {
                        feedback("正在加载弹幕…")
                    }
                }
            }.disabled(busy)
        }
    }

    private func search(precise: Bool = false) {
        guard let endpoint = selectedServer else {
            status = "请先在设置的弹幕服务中配置自定义弹幕服务器。"
            return
        }
        busy = true; selectedMatchID = nil; status = nil; matches = []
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
}
