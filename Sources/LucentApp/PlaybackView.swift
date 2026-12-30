import AVKit
import CoreImage
import Combine
import SwiftUI
import LucentAether
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(macOS)
private struct PlaybackTitlebarProbe: NSViewRepresentable {
    @Binding var centerY: CGFloat

    final class Probe: NSView {
        var update: ((CGFloat) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard let button = window?.standardWindowButton(.closeButton),
                  !button.isHiddenOrHasHiddenAncestor else {
                update?(18)
                return
            }
            let rect = convert(button.bounds, from: button)
            let distance = isFlipped ? rect.midY - bounds.minY : bounds.maxY - rect.midY
            update?(distance > 0 ? distance : 18)
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.update = { [weak view] value in
            DispatchQueue.main.async {
                guard view?.window != nil, abs(centerY - value) > 0.25 else { return }
                centerY = value
            }
        }
        view.needsLayout = true
    }
}
#endif

enum PlaybackHDRBrightness {
    static let choices: [Double] = [1, 1.5, 2, 2.5, 3]
    static let defaultValue = 1.5

    static func migrated(_ value: Double) -> Double {
        value == 1.35 ? defaultValue : value
    }

    static func label(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    static func effective(_ value: Double, available: CGFloat) -> CGFloat {
        let value = migrated(value)
        guard available.isFinite, available > 1, choices.contains(value) else { return 1 }
        return min(available, CGFloat(value))
    }
}

// Apply exposure to the subtitle only, in linear light. Retain the source alpha and layout.
private actor SubtitleBitmapRenderer {
    static let shared = SubtitleBitmapRenderer()
    private let context = CIContext(options: [.cacheIntermediates: false])

    func render(_ source: CGImage, gain: CGFloat) -> CGImage? {
        guard !Task.isCancelled, gain > 1,
              let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return nil }
        let input = CIImage(cgImage: source)
        let adjusted = input.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: log2(Double(gain))])
        guard let output = context.createCGImage(adjusted, from: input.extent, format: .RGBAh, colorSpace: space)
        else { return nil }
        return CGImageCreateCopyWithContentHeadroom(Float(gain), output)
    }
}

private struct SubtitleBitmapView: View {
    let source: CGImage
    let gain: CGFloat

    private struct Key: Equatable {
        let source: ObjectIdentifier
        let gain: CGFloat
    }
    @State private var rendered: (source: CGImage, gain: CGFloat, image: CGImage)?

    var body: some View {
        let image = rendered.flatMap { $0.source === source && $0.gain == gain ? $0.image : nil } ?? source
        Image(decorative: image, scale: 1)
            .resizable()
            .allowedDynamicRange(gain > 1 ? .high : .standard)
            .task(id: Key(source: ObjectIdentifier(source), gain: gain)) {
                guard gain > 1 else { rendered = nil; return }
                let result = await SubtitleBitmapRenderer.shared.render(source, gain: gain)
                guard !Task.isCancelled else { return }
                rendered = result.map { (source, gain, $0) }
            }
    }
}

private struct PlaybackRateEditor: View {
    @State private var input: String
    let close: () -> Void
    let apply: (Float) -> Void

    init(rate: Float, close: @escaping () -> Void, apply: @escaping (Float) -> Void) {
        _input = State(initialValue: String(rate))
        self.close = close
        self.apply = apply
    }

    private var speed: Float? {
        let number = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard let value = Float(number), (0.5...8).contains(value) else { return nil }
        return value
    }

    private func confirm() {
        guard let speed else { return }
        apply(speed)
        close()
    }

    var body: some View {
        #if os(tvOS)
        VStack(spacing: 0) {
            Text("自定义速度").playerDrawerHeading()
                .frame(maxWidth: .infinity, alignment: .leading)
                .playerDrawerHeaderInsets()
            PlayerSettingRows {
                TextField("播放速度", text: $input)
                    .keyboardType(.decimalPad)
                    .onSubmit(confirm)
                TVPlayerAdjustment(title: "播放速度", value: Text(verbatim: input + "×"),
                    increase: { adjust(1) }, decrease: { adjust(-1) },
                    reset: { input = "1.0" }).drawerInitialFocus()
                Button("应用", action: confirm).disabled(speed == nil)
            }
        }
        #else
        VStack(spacing: 0) {
            HStack {
                Text("自定义速度").playerDrawerHeading()
                Spacer()
                PlayerApplyButton(action: confirm).disabled(speed == nil)
            }.playerDrawerHeaderInsets()
            Divider()
            PlayerSettingGroup {
                HStack {
                    Text("播放速度")
                    Spacer()
                    TextField("0.5–8", text: $input)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                        .multilineTextAlignment(.trailing)
                        .frame(width: 96)
                        .onSubmit(confirm)
                    Text("×")
                }.playerDrawerRowSize()
            }.padding(14)
            Text("请输入 0.5 到 8 之间的倍速")
                .foregroundStyle(.secondary).padding(.bottom, 16)
        }
        #if os(macOS)
        .frame(maxHeight: .infinity, alignment: .top)
        .frame(maxHeight: PlayerControlStyle.scaled(710))
        #endif
        #endif
    }

    #if os(tvOS)
    private func adjust(_ direction: Int) {
        let units = Int(((speed ?? 1) * 20).rounded()) + direction
        input = String(Float(min(160, max(10, units))) / 20)
    }
    #endif
}

private struct MediaDetailsPanel: View {
    typealias Stream = JellyfinItem.MediaSource.Stream
    let session: PlaybackSession
    let item: MediaItem
    let remoteID: String
    let seriesID: String?
    @State private var rows: [Stream] = []
    private var source: JellyfinItem.MediaSource? { session.observedMediaSource ?? session.serverTracks.mediaSource }
    private var report: PlaybackDiagnostics { session.diagnostics }
    private var filename: String { session.mediaFileName }

    private func rate(_ bits: Int?) -> String? {
        guard let bits, bits > 0 else { return nil }
        let mbps = Double(bits) / 1_000_000
        return mbps >= 1 ? mbps.formatted(.number.precision(.fractionLength(0...2))) + " Mbps"
                         : (Double(bits) / 1000).formatted(.number.precision(.fractionLength(0...1))) + " kbps"
    }

    private var runningTime: String? {
        let seconds = session.duration > 0 ? session.duration : item.duration ?? 0
        guard seconds.isFinite, seconds > 0, seconds < Double(Int.max) else { return nil }
        let n = Int(seconds)
        let clock = n >= 3600 ? String(format: "%d:%02d:%02d", n/3600, n/60%60, n%60)
                              : String(format: "%02d:%02d", n/60, n%60)
        return clock + "（" + String(n) + " s）"
    }

    private var totalRate: Int? {
        if let bits = source?.bitrate, bits > 0 { return bits }
        if let size = source?.size, size > 0, session.duration.isFinite, session.duration > 0 {
            return Int(exactly: (Double(size) * 8 / session.duration).rounded())
        }
        return nil
    }

    private func readStreams() {
        let observed = session.observedStreams.flatMap { try? JSONDecoder().decode([Stream].self, from: $0) } ?? []
        let cached = item.technicalInfo?.streams ?? []
        let remote = source?.mediaStreams ?? []
        var result: [Stream] = []
        for kind in ["Video", "Audio", "Subtitle"] {
            for candidates in [remote, cached, observed] {
                let found = candidates.filter { $0.type?.lowercased() == kind.lowercased() && $0.isExternal != true }
                if !found.isEmpty { result += found; break }
            }
        }
        rows = result
    }

    private func line(_ title: LocalizedStringKey, _ value: String?) -> some View {
        Group {
            if let value = MediaInfoLabels.known(value), value != "待识别" {
                #if os(tvOS)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 20) {
                        Text(title).foregroundStyle(.secondary).fixedSize()
                        Spacer(minLength: 0)
                        Text(verbatim: value).monospacedDigit().fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).foregroundStyle(.secondary)
                        Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 10)
                #else
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(title).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    Text(verbatim: value).multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: 42).padding(.vertical, 3)
                #endif
            }
        }
    }

    private var sectionFont: Font {
        #if os(tvOS)
        .caption
        #else
        .headline
        #endif
    }

    private func block<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(sectionFont)
            content()
        }
        .font(.caption)
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .focusable()
        #else
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).playerDrawerFont(.footnote).foregroundStyle(.secondary).padding(.leading, 10)
            VStack(spacing: 0) {
                Group(subviews: content()) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { PlayerSettingDivider() }
                        row
                    }
                }
            }.padding(.horizontal, 13).padding(.vertical, 4)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        #endif
    }

    private func codec(_ raw: String?) -> String? {
        guard let label = MediaInfoLabels.codec(raw) else { return nil }
        switch label {
        case "HEVC": return "H.265 / HEVC (High Efficiency Video Coding)"
        case "H.264": return "H.264 / AVC (Advanced Video Coding)"
        case "AAC": return "AAC (Advanced Audio Coding)"
        default: return label
        }
    }

    private func video(_ track: Stream?, index: Int) -> some View {
        let width = track?.width ?? item.technicalInfo?.width ?? 0
        let height = track?.height ?? item.technicalInfo?.height ?? 0
        let pixels = track?.pixelFormat ?? session.mediaFeatures.videoPixelFormat
        return block("视频流".lucentLocalized + " #" + String(index)) {
            line("编码格式", codec(track?.codec ?? session.mediaFeatures.videoCodec ?? report.videoCodec))
            line("编码规格", track?.profile ?? session.mediaFeatures.videoProfile)
            if width > 0 && height > 0 {
                line("分辨率", "\(width) × \(height)")
                let ratio = Double(width) / Double(height)
                line("画面比例", track?.aspectRatio ?? ratio.formatted(.number.precision(.fractionLength(2))) + ":1")
            } else {
                line("分辨率", report.resolution)
                line("画面比例", track?.aspectRatio)
            }
            if let fps = track?.averageFrameRate, fps > 0, fps.isFinite {
                line("帧率", fps.formatted(.number.precision(.fractionLength(1...3))) + " fps")
            }
            line("像素格式", pixels)
            if let bits = track?.bitDepth, bits > 0 { line("色彩深度", "\(bits) bit") }
            line("动态范围", track?.videoRangeType ?? session.mediaFeatures.dynamicRange ?? report.dynamicRange)
            line("比特率", rate(track?.bitRate))
            line("色彩空间", track?.colorSpace)
            line("色彩传递", track?.colorTransfer)
            line("基色", track?.colorPrimaries)
        }
    }

    private func audio(_ track: Stream?, index: Int) -> some View {
        let fallback = session.audioOptions.indices.contains(index) ? session.audioOptions[index] : nil
        return block("音频流".lucentLocalized + " #" + String(index)) {
            line("编码格式", codec(track?.codec ?? (index == 0 ? session.mediaFeatures.audioCodec ?? report.audioCodec : nil)))
            line("音频规格", track?.profile)
            line("标题", track?.title ?? track?.displayTitle ?? fallback)
            line("语言", track?.language)
            if let count = track?.channels, count > 0 { line("声道数量", "\(count)ch") }
            line("声道布局", track?.channelLayout)
            line("比特率", rate(track?.bitRate))
            if let hz = track?.sampleRate, hz > 0 { line("采样率", "\(hz) Hz") }
        }
    }

    var body: some View {
        let videos = rows.filter { $0.type?.lowercased() == "video" }
        let audios = rows.filter { $0.type?.lowercased() == "audio" }
        let subs = rows.filter { $0.type?.lowercased() == "subtitle" }
        let videoCount = max(videos.count, MediaInfoLabels.known(report.resolution) == nil && MediaInfoLabels.known(report.videoCodec) == nil ? 0 : 1)
        let audioCount = max(audios.count, session.audioOptions.count, MediaInfoLabels.known(report.audioCodec) == nil ? 0 : 1)
        return VStack(spacing: 0) {
            Text("媒体信息")
                #if os(tvOS)
                .playerDrawerHeading()
                #else
                .playerDrawerHeading()
                #endif
                .frame(maxWidth: .infinity, alignment: .leading)
                .playerDrawerHeaderInsets()
            #if os(macOS)
            Divider()
            #endif
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .overlay {
                            EpisodeCardArtwork(itemID: remoteID, storedItem: item, seriesID: seriesID, currentLocation: item.location, previewOnly: true)
                        }.clipShape(RoundedRectangle(cornerRadius: 16))
                        .accessibilityHidden(true)
                    #if os(tvOS)
                    .focusable().drawerInitialFocus()
                    #endif
                    block("基础信息".lucentLocalized) {
                        line("文件名称", filename)
                        line("媒体时长", runningTime)
                        line("封装格式", MediaInfoLabels.container(source?.container ?? session.mediaFeatures.container, filename: filename) ?? report.container)
                        line("比特率", rate(totalRate))
                        if videoCount + audioCount + subs.count > 0 {
                            line("媒体流数量", String(videoCount + audioCount + subs.count))
                        }
                        if let size = source?.size, size > 0 {
                            line("文件大小", ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        }
                    }
                    if videoCount > 0 {
                        Text("视频信息").font(sectionFont).padding(.leading, 10)
                        ForEach(0..<videoCount, id: \.self) { i in video(videos.indices.contains(i) ? videos[i] : nil, index: i) }
                    }
                    if audioCount > 0 {
                        Text("音频信息").font(sectionFont).padding(.leading, 10)
                        ForEach(0..<audioCount, id: \.self) { i in audio(audios.indices.contains(i) ? audios[i] : nil, index: i) }
                    }
                    ForEach(subs.indices, id: \.self) { i in
                        block("字幕流".lucentLocalized + " #" + String(i)) {
                            line("编码格式", codec(subs[i].codec))
                            line("标题", subs[i].title ?? subs[i].displayTitle)
                            line("语言", subs[i].language)
                        }
                    }
                }
                #if os(tvOS)
                .padding(.horizontal, 38).padding(.vertical, 20)
                #else
                .padding(14)
                #endif
            }
            #if os(tvOS)
            .scrollIndicators(.hidden)
            .clipped()
            #else
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            #endif
        }
        #if os(tvOS)
        .frame(maxHeight: .infinity)
        #else
        .playerDrawerFont(.subheadline)
        .frame(maxHeight: 740)
        #endif
        .task(id: item.id) { readStreams() }
        .onChange(of: session.diagnostics.hasReadStreamInfo) { _, _ in readStreams() }
    }
}

// Keep animation updates local to the visible cover, independent of the player clock.
private struct PlaybackWaveMark: View {
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var start = Date()
    @State private var stopped: Date?

    private var moving: Bool { playing && visible && !reduceMotion }
    #if os(tvOS)
    private let size: CGFloat = 40
    #else
    private let size = PlayerControlStyle.scaled(24)
    #endif

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving && stopped == nil)) { tick in
            let phase = (stopped ?? tick.date).timeIntervalSince(start) * (2 * Double.pi / 1.2)
            let elapsed = max(0, tick.date.timeIntervalSince(stopped ?? start))
            let fraction = min(1, elapsed / 0.18)
            let fade = fraction * fraction * (3 - 2 * fraction)
            let amplitude = moving ? fade : (stopped == nil ? 0 : 1 - fade)
            HStack(spacing: size * 0.08) {
                ForEach(0..<5, id: \.self) { index in
                    let rest = [0.34, 0.68, 1.0, 0.64, 0.32][index]
                    let angle = phase + Double(index) * 1.42
                    let pulse = 0.6 + 0.28 * sin(angle) + 0.1 * sin(2 * angle + 0.4)
                    let height = rest + amplitude * (pulse - rest)
                    Capsule().frame(width: size * 0.136, height: size * height)
                }
            }
            .frame(width: size, height: size)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
        .accessibilityHidden(true)
        #if os(macOS)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        #else
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        #endif
        .onChange(of: moving, initial: true) { _, active in
            if active { start = Date(); stopped = nil }
            else if visible && !reduceMotion { stopped = Date() }
            else { stopped = nil }
        }
        .task(id: stopped) {
            guard stopped != nil else { return }
            do { try await Task.sleep(for: .milliseconds(190)) } catch { return }
            stopped = nil
        }
    }
}

private struct EpisodeCardArtwork: View {
    @EnvironmentObject private var library: LibraryStore
    let itemID: String
    let storedItem: MediaItem?
    let seriesID: String?
    let currentLocation: MediaLocation
    var previewOnly = false
    private var server: (base: String, token: String, sourceID: UUID)? {
        switch currentLocation {
        case .embyItem(let id, _):
            if let source = library.embySources.first(where: { $0.id == id }),
               let token = try? KeychainPasswordStore.embyToken(for: id) { return (source.baseAddress, token, id) }
        case .jellyfinItem(let id, _):
            if let source = library.jellyfinSources.first(where: { $0.id == id }),
               let token = try? KeychainPasswordStore.jellyfinToken(for: id) { return (source.baseAddress, token, id) }
        default: break
        }
        return nil
    }
    var body: some View {
        SeriesArtwork(baseAddress: server?.base, sourceID: server?.sourceID, token: server?.token, itemID: itemID, backdrop: true,
            fallback: storedItem?.metadata?.backdropPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w500\($0)") }
                ?? storedItem.flatMap { library.posterURL(for: $0) },
            seriesFallbackID: seriesID,
            preferredURL: storedItem?.catalogEpisode?.stillPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w500\($0)") },
            maximumWidth: 500, targetPixelSize: previewOnly ? CGSize(width: 500, height: 281) : nil)
    }
}

enum PlayerControlStyle {
    static let secondary = Color.white.opacity(0.64)
    static let rowFill = Color.white.opacity(0.055)
    static let selectedFill = Color.white.opacity(0.14)
    static let divider = Color.white.opacity(0.1)
    #if os(tvOS)
    static let controlSize: CGFloat = 60
    static let panelRadius: CGFloat = 24
    static let rowHeight: CGFloat = 64
    static let panelInset: CGFloat = 20
    static let outerInset: CGFloat = 60
    #else
    static let controlSize: CGFloat = 44
    static let panelRadius: CGFloat = 26
    static let rowHeight: CGFloat = 58
    static let panelInset: CGFloat = 16
    static let outerInset: CGFloat = 20
    #endif
    static func scaled(_ size: CGFloat) -> CGFloat {
        #if os(tvOS)
        size * 1.65
        #else
        size
        #endif
    }
    static func panelWidth(_ available: CGFloat) -> CGFloat {
        #if os(tvOS)
        min(620, max(520, available * 0.32))
        #else
        min(400, max(300, available * 0.46))
        #endif
    }
}

private struct PlaybackNetworkSpeed: View {
    let session: PlaybackSession
    let loading: Bool
    @State private var rate: Double?
    @State private var receivedData = false

    var body: some View {
        ZStack {
            if rate != nil || (loading && receivedData) {
                Text(verbatim: Self.formatted(rate ?? 0))
                    .lineLimit(1)
            }
        }
        .allowsHitTesting(false)
        .task {
            var last = session.transferSample()
            receivedData = last.hasReceivedData
            rate = last.mpvRate
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                let current = session.transferSample()
                receivedData = current.hasReceivedData || receivedData
                rate = current.speed(since: last) ?? current.estimatedSpeed(since: last)
                last = current
            }
        }
    }

    private static func formatted(_ bytes: Double) -> String {
        if bytes >= 1_000_000 { return String(format: "%.1f MB/s", bytes / 1_000_000) }
        if bytes >= 1000 { return String(format: "%.0f KB/s", bytes / 1000) }
        return String(format: "%.0f B/s", bytes)
    }
}

private func playbackNetworkSymbol(_ route: NetworkUsagePolicy.Route) -> String? {
        switch route {
        case .wifi: "wifi"
        case .cellular: "cellularbars"
        case .wired: "cable.connector"
        case .offline: "wifi.slash"
        case .unknown: nil
        }
    }

#if os(iOS)
private struct MobilePlaybackStatus: View {
    let title: String
    let session: PlaybackSession
    let loading: Bool
    @State private var route = NetworkUsagePolicy.shared.route
    @State private var ownsMonitoring = false
    @State private var battery = UIDevice.current.batteryLevel
    @State private var charging = false

    private func updateBattery() {
        battery = UIDevice.current.batteryLevel
        charging = UIDevice.current.batteryState == .charging
    }

    var body: some View {
        GeometryReader { geometry in
            let side = min(180, geometry.size.width * 0.39)
            HStack(spacing: 6) {
                HStack(spacing: 7) {
                    TimelineView(.everyMinute) { clock in
                        Text(clock.date, format: .dateTime.hour().minute())
                    }
                    if let symbol = playbackNetworkSymbol(route) { Image(systemName: symbol) }
                    PlaybackNetworkSpeed(session: session, loading: loading)
                        .layoutPriority(1)
                }
                .monospacedDigit()
                .minimumScaleFactor(0.72)
                .frame(width: side, alignment: .leading)
                Text(verbatim: title)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 4) {
                    if battery >= 0 {
                        Text(battery.formatted(.percent.precision(.fractionLength(0))))
                        Image(systemName: charging ? "battery.100.bolt" : "battery.\(Int((battery * 4).rounded()) * 25)percent")
                            .font(.system(size: 17))
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: side, alignment: .trailing)
            }
            .lineLimit(1)
            .font(.system(size: 13, weight: .medium))
            .frame(height: geometry.size.height)
        }
        .frame(height: 20)
        .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
        .onAppear {
            route = NetworkUsagePolicy.shared.route
            ownsMonitoring = !UIDevice.current.isBatteryMonitoringEnabled
            if ownsMonitoring { UIDevice.current.isBatteryMonitoringEnabled = true }
            updateBattery()
        }
        .onDisappear {
            if ownsMonitoring { UIDevice.current.isBatteryMonitoringEnabled = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NetworkUsagePolicy.changed).receive(on: RunLoop.main)) { _ in
            route = NetworkUsagePolicy.shared.route
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in updateBattery() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in updateBattery() }
    }
}
#endif

#if os(tvOS)
// Keep only the local, frame-accurate Dolby Vision conversion alive during suspension.
@MainActor
private final class TelevisionStillCaptureLease {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(_ extraction: Task<CGImage?, Never>) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Lucent departure frame") { [weak self] in
            extraction.cancel()
            self?.finish()
        }
    }

    func finish() {
        guard identifier != .invalid else { return }
        let task = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }
}

private struct TelevisionPlayerOverlayBackHandler: UIViewRepresentable {
    let enabled: Bool
    let seekingEnabled: Bool
    let autoScanning: Bool
    let revealEnabled: Bool
    let revealWithoutFocus: () -> Void
    let verticalNavigationEnabled: Bool
    let moveVertically: (Bool) -> Void
    let action: () -> Void
    let seek: (Int) -> Void
    let release: () -> Void

    func makeUIView(context: Context) -> ObserverView {
        ObserverView()
    }

    func updateUIView(_ view: ObserverView, context: Context) {
        view.action = action
        if view.recognizer.isEnabled != enabled {
            view.recognizer.isEnabled = enabled
        }
        view.seek = seek
        view.release = release
        view.moveVertically = moveVertically
        view.reveal = revealWithoutFocus
        view.revealTap.isEnabled = revealEnabled
        view.upTap.isEnabled = verticalNavigationEnabled
        view.downTap.isEnabled = verticalNavigationEnabled
        view.autoScanning = autoScanning
        for direction in [view.backward, view.forward] where direction.isEnabled != seekingEnabled {
            direction.isEnabled = seekingEnabled
        }
        view.updateDirectionalPressMode()
    }

    static func dismantleUIView(_ view: ObserverView, coordinator: ()) {
        view.detachRecognizer()
    }

    final class ObserverView: UIView, UIGestureRecognizerDelegate {
        var action: (() -> Void)?
        var seek: ((Int) -> Void)?
        var release: (() -> Void)?
        var moveVertically: ((Bool) -> Void)?
        var autoScanning = false
        private let holdDuration: TimeInterval = 0.35
        lazy var backward = makeDirectionRecognizer(.leftArrow)
        lazy var forward = makeDirectionRecognizer(.rightArrow)

        var reveal: (() -> Void)?
        lazy var revealTap: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleReveal))
            tap.allowedPressTypes = [UIPress.PressType.select, .upArrow, .downArrow].map { NSNumber(value: $0.rawValue) }
            tap.allowedTouchTypes = []
            tap.isEnabled = false
            return tap
        }()
        @objc private func handleReveal() { reveal?() }

        lazy var upTap = makeTap(.upArrow)
        lazy var downTap = makeTap(.downArrow)

        private func makeTap(_ direction: UIPress.PressType) -> UITapGestureRecognizer {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            recognizer.allowedPressTypes = [NSNumber(value: direction.rawValue)]
            recognizer.allowedTouchTypes = []
            return recognizer
        }

        @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
            moveVertically?(recognizer === upTap)
        }

        private func makeDirectionRecognizer(_ direction: UIPress.PressType) -> UILongPressGestureRecognizer {
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleDirection))
            recognizer.delegate = self
            recognizer.minimumPressDuration = holdDuration
            recognizer.allowedPressTypes = [NSNumber(value: direction.rawValue)]
            recognizer.allowedTouchTypes = []
            return recognizer
        }

        // The focus engine can recognize a move before the hold threshold.
        // Keep observing the physical press even when SwiftUI handles that move.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            !autoScanning && (gestureRecognizer === backward || gestureRecognizer === forward)
        }

        func updateDirectionalPressMode() {
            let duration = autoScanning ? 0 : holdDuration
            for recognizer in [backward, forward] where recognizer.state == .possible {
                if recognizer.minimumPressDuration != duration {
                    recognizer.minimumPressDuration = duration
                }
            }
        }

        @objc private func handleDirection(_ recognizer: UILongPressGestureRecognizer) {
            let direction = recognizer === backward ? -1 : 1
            let adjustsScan = recognizer.minimumPressDuration == 0
            switch recognizer.state {
            case .began where !adjustsScan:
                seek?(direction)
            case .ended:
                // A scan adjustment owns the press from key-down and fires once
                // on release. The hold that started scanning must not also adjust it.
                if adjustsScan && autoScanning { seek?(direction) }
                release?()
                recognizer.minimumPressDuration = autoScanning ? 0 : holdDuration
            case .cancelled:
                release?()
                recognizer.minimumPressDuration = autoScanning ? 0 : holdDuration
            default:
                break
            }
        }

        // Claim Menu on key-down, including holds. Keep the drawer mounted until
        // release so the same press cannot reach the newly exposed player.
        lazy var recognizer: UILongPressGestureRecognizer = {
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleBack))
            recognizer.minimumPressDuration = 0
            recognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
            recognizer.allowedTouchTypes = []
            recognizer.cancelsTouchesInView = true
            return recognizer
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detachRecognizer()
            for recognizer in [recognizer, backward, forward, upTap, downTap, revealTap] { window?.addGestureRecognizer(recognizer) }
        }

        func detachRecognizer() {
            for recognizer in [recognizer, backward, forward, upTap, downTap, revealTap] { recognizer.view?.removeGestureRecognizer(recognizer) }
        }

        @objc private func handleBack(_ sender: UILongPressGestureRecognizer) {
            guard sender.state == .ended else { return }
            action?()
        }
    }
}

private struct TelevisionSeekButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.focusEffectDisabled()
    }
}

#endif

// Playback publishes time updates while the native menu is open. Rebuild it only
// when its season choices or selection change so the menu can keep its focus.
private struct PlayerSeasonMenu: View, Equatable {
    let seasons: [Int]
    let selection: Int?
    let select: (Int?) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.seasons == rhs.seasons && lhs.selection == rhs.selection
    }

    var body: some View {
        Menu {
            #if os(tvOS)
            Text("季")
            #endif
            Picker("季", selection: Binding(get: { selection }, set: select)) {
                Text("全部剧集").tag(nil as Int?)
                ForEach(seasons, id: \.self) { season in
                    Text(MediaIdentity.seasonTitle(season)).tag(season as Int?)
                }
            }
            .pickerStyle(.inline)
            #if os(macOS)
            .labelsHidden()
            #endif
        } label: {
            HStack(spacing: 5) {
                Text(selection.map { MediaIdentity.seasonTitle($0) } ?? "全部剧集")
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(.system(size: PlayerControlStyle.scaled(13), weight: .medium))
            .padding(.horizontal, 12).frame(minHeight: 40)
            #if !os(tvOS)
            .foregroundStyle(.white.opacity(0.82))
            .lucentVideoGlass()
            #endif
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        #elseif os(tvOS)
        .menuStyle(.button)
        .lucentNativeGlassButton()
        #endif
    }
}

struct PlaybackView: View {
    private struct EpisodeChoice: Identifiable {
        let id: String
        let title: String
        let season: Int
        let number: Int
        let watched: Bool
        let item: MediaItem?
        let remote: JellyfinItem?
        var duration: Double? {
            if let ticks = remote?.runTimeTicks { return Double(ticks) / 10_000_000 }
            return item?.duration ?? item?.technicalInfo?.duration
        }

        var position: Double {
            if let ticks = remote?.userData?.playbackPositionTicks { return Double(ticks) / 10_000_000 }
            return item?.position ?? 0
        }
    }

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    #if os(tvOS)
    @Environment(\.dismissTelevisionPlayback) private var dismissTelevisionPlayback
    #endif
    @State private var captionSettings = CaptionSettings.saved()
    @AppStorage("lucent.subtitleFontScale") private var subtitleFontScale = 1.0
    @AppStorage("lucent.subtitleBackgroundOpacity") private var subtitleBackgroundOpacity = 0.0
    @AppStorage("lucent.player.controlsAutoHideDelay") private var controlsAutoHideDelay = 3.0
    @AppStorage("lucent.player.seekInterval") private var seekInterval = 10.0
    @AppStorage("lucent.player.showRemainingTime") private var showRemainingTime = false
    @AppStorage("lucent.player.videoScaleMode") private var videoScaleModeRaw = VideoScaleMode.fit.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var session: PlaybackSession
    #if !os(iOS)
    @StateObject private var nativeActivity = NativePlaybackActivity()
    #endif
    @State private var seekPosition: Double = 0
    @State private var previousIdleTimerDisabled: Bool?
    @AppStorage("lucent.player.seekPreview") private var seekPreviewEnabled = true
    @State private var isSeeking = false
    #if os(tvOS)
    private enum TelevisionPlaybackFocus: Hashable { case seek, reveal, nextEpisode, panel(ControlPanel) }
    @FocusState private var televisionPlaybackFocus: TelevisionPlaybackFocus?
    private var seekTrackFocused: Bool { televisionPlaybackFocus == .seek }
    private var focusedTelevisionPanelButton: ControlPanel? {
        if case .panel(let panel) = televisionPlaybackFocus { return panel }
        return nil
    }
    @State private var televisionInitialFocusPending = true
    @Namespace private var playerFocusScope
    @State private var restoreControlFocus = false
    @Environment(\.resetFocus) private var resetPlayerFocus
    @State private var pendingScanDirection: Int?
    @State private var loadingTapTarget: Double?
    @State private var televisionScanRate = 0
    @State private var televisionScanOrigin: (time: Double, playing: Bool)?
    @State private var televisionBackHandledAt = Date.distantPast
    @State private var drawerNavigation = TVDrawerNavigation()
    @State private var televisionPanelReturnButton: ControlPanel?
    @State private var televisionPanelAnchors: [ControlPanel: CGRect] = [:]
    #endif
    @AppStorage("lucent.player.continuousPlayback") private var continuousPlayback = true
    @AppStorage("lucent.player.nextEpisodePrompt") private var nextEpisodePrompt = true
    @AppStorage(NextEpisodePolicy.remainingKey) private var remainingPercent = NextEpisodePolicy.defaultRemaining
    @State private var followingEpisode: EpisodeChoice?
    @State private var switchingEpisode = false
    #if os(macOS)
    @FocusState private var macPlaybackFocused: Bool
    @Environment(\.closeMacPlayback) private var closeMacPlayback
    #endif
    @StateObject private var playerWindow = PlayerWindowController()
    @State private var showResumeSpinner = false
    @State private var returningToVideo = false
    @State private var departureCapture: Task<Void, Never>?
    #if os(macOS)
    @State private var wakeRecovery: Task<Void, Never>?
    @State private var macSleeping = false
    #endif
    @StateObject private var danmaku = DanmakuModel()
    @AppStorage(CustomDanmakuServers.key) private var danmakuServersData = Data()
    @AppStorage("lucent.danmaku.enabled") private var danmakuEnabled = false
    private enum PlayerPage {
        case subtitles, danmaku, synopsis, mediaInfo
        case skip, danmakuDisplay, subtitleDisplay, customRate
    }
    @State private var playerPage: PlayerPage?
    @State private var skipDraft = PlaybackSkipDraft()
    @State private var invalidSkipTimes = false
    @State private var resumeAfterSearch = false
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @AppStorage(NetworkUsagePolicy.playbackKey) private var cellularApproved = true
    @State private var showCellularConfirmation = false
    @State private var playbackStarted = false
    @State private var networkSuspended = false
    @State private var resumePlayingAfterNetworkConsent = true
    #endif
    #if os(iOS)
    @StateObject private var gestureVolume = PlaybackVolumeControl()
    @State private var gestureHUD: String?
    @State private var gestureActive = false
    @State private var gesturePreviewing = false
    @State private var gestureStartTime = 0.0
    @State private var gestureTarget = 0.0
    @State private var gestureStartLevel: CGFloat = 0
    @State private var gestureRightSide = false
    @State private var heldRate: Float?
    @State private var originalBrightness: CGFloat?
    @State private var hudTask: Task<Void, Never>?
    #endif
    @AppStorage("lucent.subtitleHDRBrightness") private var subtitleBrightness = PlaybackHDRBrightness.defaultValue
    @AppStorage("lucent.danmaku.hdrBrightness") private var danmakuBrightness = PlaybackHDRBrightness.defaultValue
    @State private var displayHeadroom: CGFloat = 1
    private var danmakuHeadroom: CGFloat {
        PlaybackHDRBrightness.effective(danmakuBrightness, available: displayHeadroom)
    }
    private var subtitleHeadroom: CGFloat {
        PlaybackHDRBrightness.effective(subtitleBrightness, available: displayHeadroom)
    }
    private var subtitleWhite: Color {
        let gain = Double(subtitleHeadroom)
        guard gain > 1 else { return .white }
        if #available(iOS 26, tvOS 26, macOS 26, *) {
            return Color.white.exposureAdjust(log2(gain)).headroom(gain)
        }
        return Color(.sRGBLinear, red: gain, green: gain, blue: gain)
    }
    @State private var controlsLocked = false
    @State private var controlsVisible = true
    @State private var lastControlInteraction = Date()
    @State private var secondaryPanel: ControlPanel?
    private enum ControlPanel: String { case synopsis = "简介", scale = "画面大小", danmaku = "弹幕", audio = "音轨", subtitles = "字幕", rate = "播放速度", chapters = "章节", settings = "更多设置", playlist = "播放列表" }
    private var primaryControlsVisible: Bool {
        #if os(iOS)
        if session.editingSkip { return false }
        #endif
        return controlsVisible && secondaryPanel == nil && !showEpisodeList
    }
    @State private var showEpisodeList = false
    @State private var selectedEpisodeSeason: Int?
    @State private var episodeMenuRevision = 0
    @State private var episodeChoices: [EpisodeChoice] = [] {
        didSet { episodeMenuRevision &+= 1 }
    }
    @State private var episodeLoading = false
    @State private var episodeError: String?
    private let item: MediaItem
    private let onSelectEpisode: ((MediaItem) -> Void)?
    private let transcodeBitrate: Int?
    private let forceRemotePlayback: Bool

    init(item: MediaItem,
         serverMediaSourceID: String? = nil, serverContainer: String? = nil,
         serverDolbyVision: Bool = false,
         mediaFeatures: PlaybackMediaFeatures = .unknown,
         forceRemoteVersion: Bool = false,
         transcodeBitrate: Int? = nil,
         audioStreamIndex: Int? = nil, subtitleStreamIndex: Int? = nil,
         plexPartID: Int? = nil, plexMediaIndex: Int = 0,
         serverTracks: ServerPlaybackTracks = .empty,
         onSelectEpisode: ((MediaItem) -> Void)? = nil) {
        self.item = item
        self.onSelectEpisode = onSelectEpisode
        self.transcodeBitrate = transcodeBitrate
        self.forceRemotePlayback = forceRemoteVersion || transcodeBitrate != nil
        if case .episode(_, let season, _, _) = item.identity {
            _selectedEpisodeSeason = State(initialValue: season)
        }
        _session = StateObject(wrappedValue: PlaybackSession(
            item: item, serverMediaSourceID: serverMediaSourceID,
            serverContainer: serverContainer, serverDolbyVision: serverDolbyVision,
            mediaFeatures: mediaFeatures,
            forceRemoteVersion: forceRemoteVersion, transcodeBitrate: transcodeBitrate,
            audioStreamIndex: audioStreamIndex, subtitleStreamIndex: subtitleStreamIndex,
            plexPartID: plexPartID, plexMediaIndex: plexMediaIndex, serverTracks: serverTracks))
    }

    var body: some View {
        GeometryReader { geometry in
            playerContent
                .task(id: geometry.size.width > geometry.size.height) {
                    #if os(iOS)
                    guard geometry.size.width > geometry.size.height else { return }
                    #endif
                    // Mount the landscape player shell before resolving a source.
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    #if os(iOS)
                    await startWithNetworkConsent()
                    #else
                    session.start(library: library)
                    #endif
                    await loadResumeImage()
                }
        }
        .background(.black)
        #if os(iOS)
        .alert("是否使用移动网络播放？", isPresented: $showCellularConfirmation) {
            Button("取消播放", role: .cancel) { dismiss() }
            Button("使用移动网络播放") {
                cellularApproved = true
                if networkSuspended {
                    networkSuspended = false
                    session.resumeAfterCellularConfirmation(library: library, playing: resumePlayingAfterNetworkConsent)
                } else { session.start(library: library); playbackStarted = true }
            }
        } message: {
            Text("在线播放可能消耗较多移动网络流量。允许后将记住选择，可在设置中关闭。")
        }
        .onReceive(NotificationCenter.default.publisher(for: NetworkUsagePolicy.changed).receive(on: RunLoop.main)) { _ in
            handlePlaybackNetworkChange()
        }
        .onChange(of: playbackStarted) { _, _ in handlePlaybackNetworkChange() }
        #endif
        .onAppear { [session] in
            #if os(iOS)
            if previousIdleTimerDisabled == nil {
                previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
            }
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
            playerWindow.onClose = { [weak session] in session?.setSystemPlayback(false, explicit: true) }
            playerWindow.onActiveChanged = { [weak session] active in session?.setPictureInPictureActive(active) }
            playerWindow.onTransport = { [weak session] playing in session?.setSystemPlayback(playing) }
            playerWindow.onFailure = { [weak session] message in session?.message = message }
        }
        #if os(macOS)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            guard !playerWindow.active else { return }
            wakeRecovery?.cancel()
            macSleeping = true
            captureDeparturePicture()
            if session.playbackRequested { session.markPlaybackBackgrounded() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            guard macSleeping else { return }
            macSleeping = false
            departureCapture?.cancel()
            wakeRecovery?.cancel()
            wakeRecovery = Task { @MainActor in
                await restoreForegroundVideo()
                if !Task.isCancelled { returningToVideo = false }
            }
        }
        #else
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            captureDeparturePicture()
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            #if os(tvOS)
            if phase == .background {
                returningToVideo = true
                restoreControlFocus = true
                televisionPlaybackFocus = nil
            }
            if phase == .active {
                #if DEBUG
                session.auditSnapshot("foreground held=\(playerWindow.hasResumePicture) mounted=\(playerWindow.resumeView.window != nil)")
                #endif
                if !session.playbackRequested { returningToVideo = false }
                if !session.needsReshapedStill {
                    departureCapture?.cancel()
                    departureCapture = nil
                }
                lastControlInteraction = Date()
            }
            #endif
            if phase != .active {
                #if os(tvOS)
                if isSeeking { finishTelevisionSeek(commit: false, restorePosition: false) }
                #else
                isSeeking = false
                session.clearPreview()
                #endif
            }
            #if os(iOS) || os(tvOS)
            if phase == .background, !playerWindow.active { session.markPlaybackBackgrounded() }
            if phase == .active, !session.playbackRequested { returningToVideo = false }
            #endif
        }
        #if os(iOS) || os(tvOS)
        .task(id: scenePhase == .active && session.playbackRequested) {
            guard scenePhase == .active, session.playbackRequested else { return }
            guard !playerWindow.active else { return }
            await restoreForegroundVideo()
            guard !Task.isCancelled else { return }
            returningToVideo = false
            #if os(tvOS)
            restoreTelevisionFocusIfNeeded()
            #endif
        }
        #else
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled else { return }
            guard !macSleeping, !returningToVideo else { return }
            session.synchronizeSystemTransport()
        }
        #endif
        #if DEBUG
        .task {
            if ProcessInfo.processInfo.environment["LUCENT_PLAYBACK_AUDIT"] == "1" {
                await session.runPlaybackAudit()
            }
        }
        #endif
    }

    // Bound generic metadata depth on the main thread, especially in Debug builds.
    // Keep the same layer type and identity while playback state changes.
    private var playerLayers: AnyView {
        AnyView(ZStack {
            ZStack(alignment: .bottom) {
                // Keep surface identities and parentage stable across handovers.
                // Moving an AVKit controller between conditional branches tears
                // it down; moving the MPV view detaches its Metal layer.
                standardPlayerSurface
                    .opacity(!session.useAether && !session.useMPV ? 1 : 0)
                    .allowsHitTesting(false)
                if let engine = session.aetherEngine {
                    aetherSurface(engine)
                        .id(ObjectIdentifier(engine))
                        .opacity(!session.useAether ? 0 :
                            session.useMPV && !session.switchingToAether ? 1 - session.mpvTransitionOpacity : 1)
                        .zIndex(session.switchingToAether ? 1 : 2)
                        .allowsHitTesting(false)
                }
                if let engine = session.mpvEngine {
                    MPVPlayerSurface(engine: engine)
                        .id(ObjectIdentifier(engine))
                        .opacity(!session.useMPV ? 0 :
                            session.switchingToAether ? 1 - session.aetherTransitionOpacity :
                            1)
                        .zIndex(session.switchingToAether ? 2 : 1)
                        .allowsHitTesting(false)
                }
                PlayerWindowSurface(controller: playerWindow, player: nativeWindowPlayer,
                                    gravity: videoScaleMode.videoGravity)
                    .opacity(nativeWindowPlayer == nil ? 0 : 1)
                    .allowsHitTesting(false)
                    .zIndex(2.5)
                    .task(id: item.id) { await monitorVideoDisplay() }
                    #if os(iOS)
                    #if DEBUG
                    .onChange(of: primaryControlsVisible) { _, visible in
                        logDisplayEvent("controls=\(visible)")
                    }
                    .onChange(of: playerWindow.hasResumePicture) { _, visible in
                        logDisplayEvent("still=\(visible)")
                    }
                    .onChange(of: loadingOverlayVisible) { _, visible in
                        logDisplayEvent("spinner=\(visible)")
                    }
                    #endif
                    #endif
                if session.aetherInitialLoadPending {
                    Color.black.zIndex(3).allowsHitTesting(false)
                }
                departurePicture
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .zIndex(3.5)
                if danmakuEnabled, !isScanningForPlayback, !session.isPreparing, !session.aetherInitialLoadPending,
                   !session.currentEngineHasFailed, !danmaku.comments.isEmpty {
                    DanmakuOverlay(comments: danmaku.comments, time: session.currentTime,
                        playing: playbackIsActive && !session.isPreparing && !session.isBuffering && !session.isSeekingPlayback && scenePhase == .active,
                        rate: Double(session.playbackRate), headroom: danmakuHeadroom)
                        .id(danmaku.revision)
                        .zIndex(3.5)
                }
                if !isScanningForPlayback, !session.subtitleText.isEmpty {
                    Group {
                    CaptionLines(text: session.subtitleText, settings: captionSettings,
                                 size: PlayerControlStyle.scaled(22) * subtitleFontScale,
                                 background: subtitleBackgroundOpacity, white: subtitleWhite, gain: subtitleHeadroom)
                        .offset(y: -captionSettings.vertical)
                        .opacity(captionSettings.opacity)
                    }
                        .zIndex(4)
                        .allowsHitTesting(false)
                }
                if let bitmap = session.subtitleBitmap {
                    GeometryReader { geometry in
                        let frame = captionSettings.bitmapFrame(session.subtitleBitmapPosition, viewport: geometry.size,
                                                                 canvas: session.subtitleCanvas, scale: subtitleFontScale)
                        SubtitleBitmapView(source: bitmap, gain: subtitleHeadroom)
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY - captionSettings.vertical)
                            .opacity(captionSettings.opacity)
                    }
                    .zIndex(4)
                    .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            // The video uses the complete viewport. Only chrome retains the
            // horizontal safe area around the Dynamic Island / rounded corners.
            .ignoresSafeArea(.container)
            #if DEBUG
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                EngineLog.emit("[Lucent] video viewport=\(size.width)x\(size.height)")
            }
            #endif
            #if os(iOS)
            playbackGestureSurface
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            PlaybackSystemVolume(control: gestureVolume)
                .frame(width: 120, height: 20).offset(x: -10000).allowsHitTesting(false)
                .onReceive(gestureVolume.changes) { level in
                    guard scenePhase == .active, !gestureActive, heldRate == nil else { return }
                    showGestureHUD(volumeHUDText(level))
                }
            if gestureActive && seekPreviewEnabled && gesturePreviewing {
                seekPreviewCard(at: gestureTarget)
                    .allowsHitTesting(false)
            } else if let gestureHUD {
                Text(gestureHUD).font(.system(size: PlayerControlStyle.scaled(20), weight: .semibold))
                    .padding(.horizontal, 24).padding(.vertical, 16)
                    .lucentVideoGlass()
                    .allowsHitTesting(false)
            }
            #elseif os(tvOS)
            if !controlsVisible && !controlsLocked && secondaryPanel == nil && !showEpisodeList {
                Color.clear
                    .frame(width: LucentUI.controlSize, height: LucentUI.controlSize)
                    .contentShape(Rectangle())
                    .focusable(interactions: .activate)
                    .focused($televisionPlaybackFocus, equals: .reveal)
                    .focusEffectDisabled()
                    .prefersDefaultFocus(true, in: playerFocusScope)
                    .onTapGesture(perform: revealTelevisionControls)
                    .accessibilityLabel("显示播放控制")
                    .accessibilityAddTraits(.isButton)
            }
            #else
            Color.clear.contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        controlsVisible.toggle()
                    }
                    lastControlInteraction = Date()
                }
                .accessibilityLabel("显示或隐藏播放控制")
                .ignoresSafeArea(.container)
            #endif
            VStack(spacing: 0) {
                #if os(tvOS)
                let showClock = !controlsLocked && primaryControlsVisible
                if showClock || loadingOverlayVisible {
                    HStack {
                        if showClock { Text(Date(), style: .time) }
                        Spacer()
                        if scenePhase == .active, !session.didFinish, session.message == nil {
                            PlaybackNetworkSpeed(session: session, loading: loadingOverlayVisible)
                                .id(item.id)
                        }
                    }
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.65), radius: 4, y: 1)
                    .padding(.horizontal, 80).padding(.top, 40)
                }
                #else
                // A native menu needs a stable source even when the HUD times out.
                playbackHeader.playbackChromeVisible(!controlsLocked && primaryControlsVisible)
                    #if os(macOS)
                    .overlay(alignment: .topLeading) {
                        if !primaryControlsVisible && loadingOverlayVisible && scenePhase == .active {
                            PlaybackNetworkSpeed(session: session, loading: true)
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .lucentPlaybackHorizontalPadding()
                                .frame(height: titlebarCenterY * 2)
                        }
                    }
                    #endif
                #endif
                Spacer(minLength: 0)
                #if os(tvOS)
                televisionFooter.playbackChromeVisible(!controlsLocked && primaryControlsVisible)
                #else
                playbackFooter.playbackChromeVisible(!controlsLocked && primaryControlsVisible)
                #endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(tvOS)
            .ignoresSafeArea(.container, edges: .horizontal)
            .focusSection()
            #elseif os(iOS)
            .overlay(alignment: .leading) {
                if primaryControlsVisible {
                    playbackLockButton.padding(.leading, 28)
                }
            }
            #endif
            .simultaneousGesture(TapGesture().onEnded { lastControlInteraction = Date() })
            #if os(iOS)
            // Keep the full-screen control layer out of the touch path while hidden.
            .allowsHitTesting(primaryControlsVisible)
            #endif
            if !controlsVisible, !controlsLocked, secondaryPanel == nil, !showEpisodeList,
               let segment = session.promptedSegment {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        skipButton("跳过\(segment.title)") { session.skipSegment(segment) }
                    }.padding(.horizontal, 28)
                }
                .padding(.bottom, showsNextEpisode ? 140 : 28)
            }
            if !primaryControlsVisible, showsNextEpisode, let followingEpisode {
                nextEpisodeButton(followingEpisode)
                    .padding(.horizontal, 28)
                    #if os(tvOS)
                    .padding(.bottom, 42)
                    #else
                    .padding(.bottom, 28)
                    #endif
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.opacity)
            }
            #if os(tvOS)
            televisionBottomOverlays
            #else
            Group {
                if showEpisodeList { episodeCarousel }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showEpisodeList)
            #endif
            if loadingOverlayVisible {
                loadingOverlay
                    .transition(.opacity)
                    .zIndex(10)
            }
        })
    }

    private var playerContent: some View {
        playerLayers
        .animation(.easeInOut(duration: 0.2), value: showsPlaybackLoading)
        #if os(iOS)
        .statusBarHidden(true)
        .ignoresSafeArea(edges: .bottom)
        #else
        .ignoresSafeArea(edges: .vertical)
        #endif
        .background(.black)
        #if !os(tvOS)
        .foregroundStyle(.white)
        .tint(.white)
        #endif
        .preferredColorScheme(.dark)
        .task(id: "\(item.id)|\(danmakuEnabled)|\(danmakuServersData.hashValue)") {
            // 弹弹play 官方源仅在代码内置凭据已配置时可用。
            await danmaku.load(for: item, enabled: danmakuEnabled,
                servers: (DandanplayCredentials.isConfigured ? [.official] : [])
                    + CustomDanmakuServers.available(danmakuServersData))
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                if primaryControlsVisible, playbackIsActive, !isSeeking, !gestureIsActive,
                   session.engineSwitchTarget == nil,
                   canAutoHidePlaybackControls, session.message == nil,
                   controlsAutoHideDelay > 0,
                   Date().timeIntervalSince(lastControlInteraction) >= controlsAutoHideDelay {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { controlsVisible = false }
                }
            }
        }
        .onChange(of: captionSettings) { _, value in
            if let encoded = try? JSONEncoder().encode(value) {
                UserDefaults.standard.set(encoded, forKey: CaptionSettings.key)
            }
            if session.useMPV {
                session.mpvEngine?.applyCaptionAppearance(value, scale: subtitleFontScale, background: subtitleBackgroundOpacity)
            }
        }
        .onChange(of: [String(subtitleFontScale), String(subtitleBackgroundOpacity),
                       String(session.useMPV), String(session.isPreparing)], initial: true) { _, _ in
            guard session.useMPV, !session.isPreparing else { return }
            session.mpvEngine?.applyCaptionAppearance(captionSettings, scale: subtitleFontScale,
                                                       background: subtitleBackgroundOpacity)
        }
        .onChange(of: subtitleBrightness, initial: true) { _, value in
            let migrated = PlaybackHDRBrightness.migrated(value)
            if value != migrated { subtitleBrightness = migrated }
        }
        .onChange(of: danmakuBrightness, initial: true) { _, value in
            let migrated = PlaybackHDRBrightness.migrated(value)
            if value != migrated { danmakuBrightness = migrated }
        }
        .onChange(of: videoScaleModeRaw) { _, _ in
            session.setVideoScaleMode(videoScaleMode)
        }
        .onChange(of: isSeeking) { _, _ in lastControlInteraction = Date() }
        .onChange(of: playbackIsActive) { _, playing in
            #if !os(iOS)
            nativeActivity.update(playing: playing)
            #endif
            lastControlInteraction = Date()
            if !playing { controlsVisible = true }
        }
        .onChange(of: showEpisodeList) { _, _ in lastControlInteraction = Date() }
        .onChange(of: session.engineSwitchTarget) { _, _ in
            #if os(tvOS)
            finishTelevisionSeek(commit: false, restorePosition: false)
            #else
            isSeeking = false
            session.clearPreview()
            #endif
            controlsVisible = true
            lastControlInteraction = Date()
        }
        .onChange(of: session.message) { _, message in
            if message != nil {
                #if os(tvOS)
                if isSeeking { finishTelevisionSeek(commit: false, restorePosition: false) }
                #endif
                closePanel()
            }
        }
        .onChange(of: item.id) { _, _ in
            skipDraft = PlaybackSkipDraft()
            invalidSkipTimes = false
            departureCapture?.cancel()
            playerWindow.holdPicture(nil)
        }
        .onChange(of: playerWindow.active) { _, active in
            if active {
                departureCapture?.cancel()
                playerWindow.holdPicture(nil)
                returningToVideo = false
            }
        }
        .task(id: item.id) { await loadEpisodeChoices() }
        .onDisappear {
            #if os(macOS)
            wakeRecovery?.cancel()
            #endif
            departureCapture?.cancel()
            playerWindow.holdPicture(nil)
            #if !os(iOS)
            nativeActivity.update(playing: false)
            #endif
            #if os(iOS)
            finishGestureHold()
            hudTask?.cancel()
            if UserDefaults.standard.object(forKey: "lucent.gestures.restoreBrightness") as? Bool ?? true,
               let originalBrightness { UIScreen.main.brightness = originalBrightness }
            #endif
            playerWindow.stop()
            session.close()
            #if os(iOS)
            if let previousIdleTimerDisabled {
                UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
            }
            #endif
        }
        #if os(tvOS)
        .focusScope(playerFocusScope)
        .task(id: scenePhase == .active && !showsPlaybackLoading && !returningToVideo) {
            await Task.yield()
            guard !Task.isCancelled, scenePhase == .active, !showsPlaybackLoading,
                  !returningToVideo else { return }
            restoreTelevisionFocusIfNeeded()
        }
        .task(id: primaryControlsVisible && !session.isPreparing && !session.aetherInitialLoadPending) {
            guard televisionInitialFocusPending, primaryControlsVisible,
                  !session.isPreparing, !session.aetherInitialLoadPending else { return }
            await Task.yield()
            guard !Task.isCancelled, primaryControlsVisible, !controlsLocked, session.message == nil else { return }
            televisionInitialFocusPending = false
            if focusedTelevisionPanelButton == nil, !isSeeking { televisionPlaybackFocus = .seek }
        }
        .task(id: primaryControlsVisible) {
            await Task.yield()
            guard !Task.isCancelled, !controlsLocked,
                  playerPage == nil, secondaryPanel == nil, !showEpisodeList, session.message == nil else { return }
            if controlsVisible {
                if let button = televisionPanelReturnButton {
                    televisionPlaybackFocus = .panel(button)
                    televisionPanelReturnButton = nil
                } else {
                    televisionPlaybackFocus = .seek
                }
            } else {
                televisionPlaybackFocus = showsNextEpisode ? .nextEpisode : .reveal
            }
        }
        .onMoveCommand(perform: controlsVisible ? nil : { direction in
            switch direction {
            case .left: televisionTapSeek(direction: -1)
            case .right: televisionTapSeek(direction: 1)
            case .up, .down: revealTelevisionControls()
            @unknown default: break
            }
        })
        .onChange(of: televisionPlaybackFocus) { _, focus in
            lastControlInteraction = Date()
            if isSeeking, case .panel = focus { finishTelevisionSeek(commit: false) }
        }
        .onPlayPauseCommand {
            revealTelevisionControls()
            televisionSelectSeekTrack()
            if !session.playbackRequested && primaryControlsVisible && playerPage == nil && !controlsLocked {
                televisionPlaybackFocus = .seek
            }
        }
        .onChange(of: acceptsTelevisionScanPress) { _, accepts in
            if !accepts { pendingScanDirection = nil }
        }
        .onChange(of: televisionSeekAvailable) { _, available in
            if available, let direction = pendingScanDirection {
                pendingScanDirection = nil
                startTelevisionScan(direction: direction)
            }
        }
        .onChange(of: canCommitTelevisionTap) { _, ready in
            guard ready, let target = loadingTapTarget else { return }
            loadingTapTarget = nil
            session.seek(to: target, interactive: true)
        }
        .task(id: televisionScanRate) {
            guard televisionScanRate != 0 else { return }
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled && isSeeking {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard !Task.isCancelled, isSeeking else { return }
                let now = clock.now
                let elapsed = last.duration(to: now).components
                last = now
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                let direction = Double(televisionScanRate.signum())
                seekPosition = min(session.duration, max(0, seekPosition + direction * televisionScanMultiplier * seconds))
                session.preview(at: seekPosition, force: true)
                let reachedStart = televisionScanRate < 0 && seekPosition <= 0
                let reachedEnd = televisionScanRate > 0 && seekPosition >= session.duration
                if reachedStart || reachedEnd { finishTelevisionSeek(commit: true) }
            }
        }
        #endif
        #if os(macOS)
        .focusable().focusEffectDisabled().focused($macPlaybackFocused)
        .onAppear { macPlaybackFocused = true }
        .onChange(of: secondaryPanel) { _, panel in if panel == nil { macPlaybackFocused = true } }
        .onKeyPress(.escape) {
            if playerPage != nil { closePlayerPage() }
            else if secondaryPanel != nil { closePanel() }
            else { exitPlayback() }
            return .handled
        }
        .onKeyPress(.space) { guard secondaryPanel == nil, playerPage == nil else { return .ignored }; session.togglePlayback(); return .handled }
        .onKeyPress(.leftArrow) { guard secondaryPanel == nil, playerPage == nil else { return .ignored }; session.skip(by: -seekInterval); return .handled }
        .onKeyPress(.rightArrow) { guard secondaryPanel == nil, playerPage == nil else { return .ignored }; session.skip(by: seekInterval); return .handled }
        #endif
        .onChange(of: followingEpisode != nil, initial: true) { _, available in
            session.hasFollowingEpisode = available
        }
        .onChange(of: readyForNextEpisode) { _, ready in
            if ready, let followingEpisode { selectEpisode(followingEpisode) }
        }
        .disabled(playerPage != nil)
        .accessibilityHidden(playerPage != nil)
        .overlay {
            ZStack {
                if let playerPage {
                    AnyView(pageContent(playerPage))
                        #if os(iOS)
                        .transition((playerPage == .customRate || playerPage == .mediaInfo || playerPage == .skip || playerPage == .danmakuDisplay || playerPage == .subtitleDisplay) ? .identity : .opacity)
                        #endif
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(playerPage != nil)
        }
        #if os(tvOS)
        // Only normal playback uses the focus-based command. Overlays own Menu at the window.
        .environment(drawerNavigation)
        .onExitCommand(perform: playerPage == nil && !televisionOverlayOwnsBack ? { handleTelevisionBack(fromWindow: false) } : nil)
        .background { televisionRemoteHandler }
        #endif
        #if !os(iOS)
        .alert("请输入有效时间，片头与片尾不能覆盖整部影片。", isPresented: $invalidSkipTimes) {
            Button("确定", role: .cancel) {}
        }
        #endif
    }

    #if os(iOS)
    #if DEBUG
    private func logDisplayEvent(_ event: String) {
        let position = String(format: "%.2f", session.currentTime)
        let uptime = String(format: "%.2f", ProcessInfo.processInfo.systemUptime)
        EngineLog.emit("[Lucent] display t=\(position) uptime=\(uptime) " + event)
    }
    #endif

    private var playbackUsesNetwork: Bool {
        item.requiresRemotePlayback(hasDownload: !forceRemotePlayback && library.downloadedURL(for: item) != nil)
    }
    private func startWithNetworkConsent() async {
        guard !playbackStarted, !networkSuspended, !showCellularConfirmation else { return }
        let route = await NetworkUsagePolicy.shared.readyRoute()
        guard !Task.isCancelled else { return }
        if playbackUsesNetwork && !cellularApproved && (route == .cellular || route == .unknown) {
            showCellularConfirmation = true; return
        }
        session.start(library: library); playbackStarted = true
    }
    private func handlePlaybackNetworkChange() {
        let route = NetworkUsagePolicy.shared.route
        guard playbackStarted, !showCellularConfirmation, !networkSuspended,
              NetworkUsagePolicy.playbackNeedsConfirmation(on: route, remote: playbackUsesNetwork, approved: cellularApproved) else { return }
        resumePlayingAfterNetworkConsent = session.suspendForCellularConfirmation()
        networkSuspended = true; showCellularConfirmation = true; controlsVisible = true
    }
    #endif

    private func exitPlayback() {
        if !playerWindow.active, !session.didFinish, !session.isSeekingPlayback, !session.isPreparing,
           LocalMediaCache.shared.videoLimitGB > 0, let native = nativeWindowPlayer {
            native.pause()
            if session.needsReshapedStill {
                let key = session.resumeFrameKey
                let position = session.currentTime
                if session.useAether, let extraction = session.aetherEngine?.residentStillTask(itemSeconds: native.currentTime().seconds) {
                    Task {
                        if let frame = ResumePicture.usable(await extraction.value) { Self.saveResumeImage(frame, key: key, position: position) }
                    }
                }
            } else if let frame = playerWindow.pausedImage(for: native) {
                Self.saveResumeImage(frame, key: session.resumeFrameKey, position: session.currentTime)
            }
        }
        #if os(tvOS)
        if let dismissTelevisionPlayback {
            EngineLog.emit("[Lucent TV Back] exit playback")
            dismissTelevisionPlayback()
            return
        }
        #elseif os(macOS)
        if let closeMacPlayback {
            closeMacPlayback()
            return
        }
        #endif
        dismiss()
    }

    // Follow the screen hosting this player, including when a Mac window changes displays.
    private var screenHeadroom: CGFloat {
        #if os(macOS)
        playerWindow.sourceView.window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1
        #else
        playerWindow.sourceView.window?.windowScene?.screen.currentEDRHeadroom ?? 1
        #endif
    }

    private var playingHDR: Bool {
        if session.useAether && !session.useMPV {
            return (session.aetherEngine?.videoFormat ?? .sdr) != .sdr
        }
        let range = session.diagnostics.dynamicRange
        return range.contains("HDR") || range.contains("HLG") || range.contains("Dolby")
    }

    @MainActor private func monitorVideoDisplay() async {
        displayHeadroom = 1
        var consecutiveHDR = 0
        #if DEBUG && os(iOS)
        var lastReading = ""
        #endif
        while !Task.isCancelled {
            let available = screenHeadroom
            if scenePhase == .active && playingHDR && available >= 1.35 {
                consecutiveHDR = min(2, consecutiveHDR + 1)
                let target = min(3, available)
                if consecutiveHDR == 2 && (displayHeadroom == 1 || target >= displayHeadroom + 0.1 || target < displayHeadroom) {
                    displayHeadroom = target
                }
            } else {
                consecutiveHDR = 0
                if displayHeadroom != 1 { displayHeadroom = 1 }
            }
            #if DEBUG && os(iOS)
            if scenePhase == .active, let screen = playerWindow.sourceView.window?.windowScene?.screen {
                let range = session.diagnostics.dynamicRange
                let layer = playerWindow.sourceView.playerLayer
                let reading = String(format: "brightness=%.2f EDR=%.1f", screen.brightness, available)
                    + " format=\(range) danmaku=\(danmakuEnabled) subtitleEDR=\(subtitleHeadroom) textEDR=\(danmakuHeadroom) ready=\(layer.isReadyForDisplay)"
                    + " avkit=\(session.aetherSurfaceReady) buffering=\(session.isBuffering)"
                    + " bound=\(layer.player === nativeWindowPlayer) pqMetadata=\(layer.player?.currentItem?.appliesPerFrameHDRDisplayMetadata == true)"
                if reading != lastReading {
                    logDisplayEvent(reading)
                    lastReading = reading
                }
            }
            #endif
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    private var nativeWindowPlayer: AVPlayer? {
        // Warm handover layers must stay independent until the new owner commits.
        guard session.engineSwitchTarget == nil, !session.useMPV else { return nil }
        if session.useAether {
            return session.aetherUsesSoftwareSurface || session.aetherInitialLoadPending ? nil : session.aetherAVPlayer
        }
        return session.isPreparing ? nil : session.player
    }

    @ViewBuilder
    private var standardPlayerSurface: some View {
        PlayerSurface(player: session.player, bindDisplay: { [weak playerWindow] in playerWindow?.nativeDisplay = $0 },
                      detachForPictureInPicture: playerWindow.active, videoGravity: videoScaleMode.videoGravity)
    }

    @ViewBuilder
    private func aetherSurface(_ engine: AetherEngine) -> some View {
        if session.aetherUsesSoftwareSurface {
            AetherPlayerSurface(engine: engine)
        } else {
            AetherAVKitSurface(player: session.aetherAVPlayer,
                               bindDisplay: { [weak playerWindow] in playerWindow?.aetherDisplay = $0 },
                               detachForPictureInPicture: playerWindow.active, videoGravity: videoScaleMode.videoGravity) {
                session.aetherSurfaceReady = $0
            }
        }
    }

    #if os(tvOS)
    private func restoreTelevisionFocusIfNeeded() {
        guard restoreControlFocus, scenePhase == .active, !showsPlaybackLoading,
              !controlsLocked, secondaryPanel == nil, !showEpisodeList,
              playerPage == nil, session.message == nil else { return }
        restoreControlFocus = false
        lastControlInteraction = Date()
        resetPlayerFocus(in: playerFocusScope)
        televisionPlaybackFocus = controlsVisible ? .seek : (showsNextEpisode ? .nextEpisode : .reveal)
    }

    #endif

    private func captureDeparturePicture() {
        guard !playerWindow.active, let native = nativeWindowPlayer,
              native.currentItem?.status == .readyToPlay else { return }
        returningToVideo = true
        #if !os(iOS)
        session.pauseNativeForDeparture()
        #endif
        let position = session.currentTime
        let frameKey = session.resumeFrameKey
        departureCapture?.cancel()
        // Install before UIKit snapshots the departing scene. Do not
        // wait for SwiftUI to insert a conditional view on reactivation.
        let reshape = session.needsReshapedStill
        if !reshape, let frame = playerWindow.pausedImage(for: native) {
            playerWindow.holdPicture(frame)
            Self.saveResumeImage(frame, key: frameKey, position: position)
            #if DEBUG
            session.auditSnapshot("departure captured=true synchronous")
            #endif
        } else {
            let extraction = reshape && session.useAether
                ? session.aetherEngine?.residentStillTask(itemSeconds: native.currentTime().seconds) : nil
            #if os(tvOS)
            let lease = extraction.map { TelevisionStillCaptureLease($0) }
            #endif
            departureCapture = Task { @MainActor in
                #if os(tvOS)
                defer { lease?.finish() }
                #endif
                let frame: CGImage?
                if reshape {
                    frame = await withTaskCancellationHandler {
                        ResumePicture.usable(await extraction?.value)
                    } onCancel: { extraction?.cancel() }
                } else {
                    frame = await playerWindow.departureImage(for: native)
                }
                guard !Task.isCancelled, frameKey == session.resumeFrameKey else { return }
                #if os(tvOS)
                // A late conversion must never cover video that has already resumed.
                if scenePhase == .active {
                    guard returningToVideo, !session.isSeekingPlayback, !session.useMPV,
                          abs(session.currentTime - position) < 0.5,
                          nativeWindowPlayer?.timeControlStatus != .playing else { return }
                }
                #endif
                if let frame {
                    playerWindow.holdPicture(frame)
                    Self.saveResumeImage(frame, key: frameKey, position: position)
                }
                #if DEBUG
                session.auditSnapshot("departure captured=\(frame != nil) fallback")
                #endif
            }
        }
    }

    private static func saveResumeImage(_ image: CGImage, key: String, position: Double) {
        guard LocalMediaCache.shared.videoLimitGB > 0 else { return }
        Task.detached(priority: .utility) {
            let data = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
            guard CGImageDestinationFinalize(output) else { return }
            LocalMediaCache.shared.saveResumeFrame(data as Data, key: key, position: position)
        }
    }

    private func loadResumeImage() async {
        let key = session.resumeFrameKey
        let position = session.currentTime
        guard position > 0, !playerWindow.hasResumePicture else { return }
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let data = LocalMediaCache.shared.resumeFrame(key: key, position: position) else { return nil }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return ResumePicture.usable(CGImageSourceCreateImageAtIndex(source, 0, nil))
        }.value
        guard !Task.isCancelled, !playerWindow.hasResumePicture, key == session.resumeFrameKey,
              abs(session.currentTime - position) <= 2, session.isPreparing || session.aetherInitialLoadPending else { return }
        if let image { playerWindow.holdPicture(image) }
    }

    private func restoreForegroundVideo() async {
        await session.restorePlaybackAfterBackground { player in
            playerWindow.videoReady(player, useAether: session.useAether)
        }
    }

    private var canPresentResumedVideo: Bool {
        #if os(macOS)
        // A visible Mac window may play while another app is active.
        !macSleeping
        #else
        scenePhase == .active
        #endif
    }

    private var departurePicture: some View {
        ResumePictureSurface(controller: playerWindow, mode: videoScaleMode)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: canPresentResumedVideo && playerWindow.hasResumePicture) {
            showResumeSpinner = false
            guard canPresentResumedVideo, playerWindow.hasResumePicture else { return }
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            showResumeSpinner = true
        }
        .task(id: canPresentResumedVideo && session.message == nil && playerWindow.hasResumePicture) {
            guard canPresentResumedVideo, session.message == nil, playerWindow.hasResumePicture else { return }
            // The old item can still report ready during a rebuild. Observe
            // the same playing item on two ticks before releasing the still.
            var candidate: ObjectIdentifier?
            var firstTime = CMTime.invalid
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                #if !os(macOS)
                guard UIApplication.shared.applicationState == .active else { continue }
                #endif
                #if os(tvOS)
                if session.didFinish { break }
                if session.useMPV {
                    if session.mpvVideoReady { break }
                    continue
                }
                if session.aetherInitialLoadPending || session.isPreparing {
                    candidate = nil
                    continue
                }
                #else
                if session.useMPV || session.didFinish { break }
                #endif
                if session.message != nil { return }
                if session.aetherUsesSoftwareSurface && !session.isPreparing && !session.isBuffering,
                   session.aetherEngine?.hasFirstFrameReadyForDisplay == true { break }
                guard !session.isSeekingPlayback, let native = nativeWindowPlayer,
                      playerWindow.videoReady(native, useAether: session.useAether),
                      let current = native.currentItem, current.status == .readyToPlay else {
                    candidate = nil
                    continue
                }
                if !session.playbackRequested { break }
                guard native.timeControlStatus == .playing else { candidate = nil; continue }
                let time = current.currentTime()
                if candidate == ObjectIdentifier(current), firstTime.isNumeric, time.isNumeric,
                   time > firstTime { break }
                candidate = ObjectIdentifier(current)
                firstTime = time
            }
            guard !Task.isCancelled else { return }
            playerWindow.holdPicture(nil)
            #if DEBUG
            session.auditSnapshot("foreground released still")
            #endif
        }
    }

    private var loadingOverlayVisible: Bool {
        guard session.message == nil, secondaryPanel == nil, !showEpisodeList else { return false }
        if playerWindow.hasResumePicture { return showResumeSpinner && (returningToVideo || showsPlaybackLoading) }
        return showsPlaybackLoading
    }

    private var showsPlaybackLoading: Bool {
        #if os(tvOS)
        if session.awaitingSeekProgress && !isSeeking { return true }
        #endif
        return session.isPreparing || session.isBuffering || session.isSeekingPlayback
    }

    @ViewBuilder private var loadingOverlay: some View {
        let spinner = LucentLoadingView()
            .progressViewStyle(.circular)
            .controlSize(.large)
            .tint(.white)
            .accessibilityLabel(session.isPreparing ? "正在加载影片" : "正在缓冲")
            .allowsHitTesting(false)
        #if os(iOS)
        // Balance the speed row above the spinner so its center never shifts.
        VStack(spacing: 6) {
            spinner.frame(width: 48, height: 48)
            ZStack {
                if (controlsLocked || !primaryControlsVisible) && scenePhase == .active {
                    PlaybackNetworkSpeed(session: session, loading: true)
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
                        .fixedSize()
                }
            }
            .frame(height: 18)
        }
        .padding(.top, 24)
        .allowsHitTesting(false)
        #else
        spinner
            .frame(width: 80, height: 80)
            #if os(tvOS)
            .scaleEffect(1.5)
            .frame(width: 120, height: 120)
            #endif
        #endif
    }

    #if os(tvOS)
    private func isTelevisionBottomPanel(_ panel: ControlPanel) -> Bool {
        panel == .synopsis || panel == .playlist
    }

    private var televisionBottomOverlays: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                if showEpisodeList || secondaryPanel == .synopsis {
                    VStack(alignment: .leading, spacing: 12) {
                        if showEpisodeList {
                            episodeCarouselContent.focusSection()
                        } else {
                            televisionSynopsis
                                .padding(.horizontal, 28)
                        }
                    }
                    .padding(.horizontal, PlayerControlStyle.outerInset)
                    .padding(.bottom, showEpisodeList ? 20 : 54)
                    .background {
                        LinearGradient(colors: [.clear, .black.opacity(0.5), .black.opacity(0.82)],
                                       startPoint: .top, endPoint: .bottom)
                            .padding(.top, -130).padding(.bottom, -54)
                            .allowsHitTesting(false)
                    }
                    .accessibilityAction(.escape, closeTelevisionPlayerOverlay)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(televisionPanelTransition(showEpisodeList ? .playlist : .synopsis,
                                                          in: geometry.frame(in: .global)))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: showEpisodeList)
        }
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
    }

    @FocusState private var focusedEpisodeID: String?

    @State private var synopsisStreams: [JellyfinItem.MediaSource.Stream] = []

    private func synopsisSpecs(_ choice: EpisodeChoice?) -> String {
        let report = session.diagnostics
        let source = choice?.remote?.mediaSources?.first
        let streams = source?.mediaStreams ?? synopsisStreams
        let video = streams.first { $0.type?.lowercased() == "video" }
        let audio = streams.filter { $0.type?.lowercased() == "audio" }
        let track = audio.first { $0.isDefault == true } ?? audio.first
        var values = [report.resolution, report.dynamicRange].compactMap { MediaInfoLabels.known($0) }
        if let fps = video?.averageFrameRate, fps.isFinite, fps > 0 {
            values.append("\(fps.formatted(.number.precision(.fractionLength(0...2)))) FPS")
        }
        if let bits = source?.bitrate ?? video?.bitRate, bits > 0 {
            values.append("\((Double(bits) / 1_000_000).formatted(.number.precision(.fractionLength(1)))) Mbps")
        }
        if let codec = MediaInfoLabels.codec(report.videoCodec) ?? MediaInfoLabels.codec(video?.codec) {
            values.append(codec)
        }
        if let codec = MediaInfoLabels.codec(report.audioCodec) ?? MediaInfoLabels.codec(track?.codec) {
            values.append(codec)
        }
        return values.joined(separator: "  ·  ")
    }

    private var televisionSynopsis: some View {
        let choice = episodeChoices.first { $0.id == currentEpisodeID || $0.item?.id == item.id }
        let title = MediaInfoLabels.known(item.catalogEpisode?.name) ?? choice?.title ?? item.title
        let summary = [item.catalogEpisode?.overview, choice?.remote?.overview, item.serverSummary, item.metadata?.summary]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        let specs = synopsisSpecs(choice)
        return HStack(spacing: 28) {
            EpisodeCardArtwork(itemID: currentEpisodeID, storedItem: item, seriesID: episodeChoices.first?.remote?.seriesId, currentLocation: item.location)
                .frame(width: 384, height: 216)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    if case .episode(_, let season, let number, _) = item.identity {
                        Text("第\(season)季 第\(number)集")
                    }
                    if session.duration > 0 { Text(Self.timeLabel(session.duration)).monospacedDigit() }
                }
                .font(.system(size: 19, weight: .semibold))
                Text(title).font(.system(size: 34, weight: .bold)).lineLimit(1)
                Text(summary ?? "暂无简介".lucentLocalized)
                    .font(.system(size: 22)).lineSpacing(3)
                    .lineLimit(3...4).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lucentReadableFocus()
                    .focusEffectDisabled()
                if !specs.isEmpty {
                    Text(specs).font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 216)
        .padding(26)
        .lucentVideoGlass(radius: 26)
        .overlay { RoundedRectangle(cornerRadius: 26).strokeBorder(.white.opacity(0.16)) }
        .task(id: item.id) {
            synopsisStreams = item.technicalInfo?.streams ?? []
        }
    }

    #else
    private var episodeCarousel: some View {
        ZStack {
            Color.black.opacity(0.48)
                .ignoresSafeArea()
                .onTapGesture { showEpisodeList = false }
            VStack(spacing: 0) {
                playbackHeader
                Spacer(minLength: 0)
                episodeCarouselContent
                    .background(.linearGradient(colors: [.clear, .black.opacity(0.72), .black.opacity(0.95)],
                                                startPoint: .top, endPoint: .bottom))
            }
        }
        .transition(.opacity)
    }
    #endif

    private var episodeCarouselContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                if item.identity?.seriesName != nil {
                    PlayerSeasonMenu(seasons: Array(Set(episodeChoices.map(\.season))).sorted(),
                                     selection: selectedEpisodeSeason) { selectedEpisodeSeason = $0 }
                        .equatable()
                }
                if episodeLoading { LucentLoadingView().tint(.white) }
                Text("\(filteredEpisodeChoices.count) 集")
                    .font(.caption).foregroundStyle(.white.opacity(0.65))
                Spacer()
            }
            .padding(.horizontal, 28)
            if let episodeError {
                Text(episodeError)
                    .font(.caption).foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 28)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: episodeCardSpacing) {
                        ForEach(filteredEpisodeChoices) { choice in
                            playerEpisodeCard(choice).id(choice.id)
                        }
                    }
                    .padding(.horizontal, 28)
                    #if os(tvOS)
                    .padding(.vertical, 14)
                    #endif
                }
                #if os(tvOS)
                .scrollClipDisabled()
                .task(id: selectedEpisodeChoiceID) {
                    let target = selectedEpisodeChoiceID
                    guard filteredEpisodeChoices.contains(where: { $0.id == target }) else { return }
                    proxy.scrollTo(target, anchor: .center)
                    await Task.yield()
                    guard !Task.isCancelled, showEpisodeList else { return }
                    focusedEpisodeID = target
                }
                #else
                .onAppear { proxy.scrollTo(selectedEpisodeChoiceID, anchor: .center) }
                .onChange(of: episodeChoices.map(\.id)) { _, _ in
                    proxy.scrollTo(selectedEpisodeChoiceID, anchor: .center)
                }
                .onChange(of: selectedEpisodeSeason) { _, _ in
                    if let first = filteredEpisodeChoices.first {
                        proxy.scrollTo(first.id, anchor: .leading)
                    }
                }
                #endif
            }
            .frame(height: episodeCarouselRowHeight, alignment: .top)
        }
        #if !os(tvOS)
        .padding(.top, 18)
        .padding(.bottom, 20)
        #endif
    }

    private var episodeCardWidth: CGFloat {
        #if os(tvOS)
        360
        #else
        190
        #endif
    }

    // Horizontal ScrollView otherwise expands vertically to the player viewport.
    private var episodeCarouselRowHeight: CGFloat {
        #if os(tvOS)
        314
        #else
        148
        #endif
    }

    private var episodeCardSpacing: CGFloat {
        #if os(tvOS)
        32
        #else
        16
        #endif
    }

    private var waveSceneActive: Bool {
        #if os(macOS)
        true
        #else
        scenePhase == .active
        #endif
    }

    private func playerEpisodeCard(_ choice: EpisodeChoice) -> some View {
        let current = choice.id == currentEpisodeID || choice.item?.id == item.id
        let caption = Text("\(choice.number) · \(choice.title)")
        return VStack(alignment: .leading, spacing: PlayerControlStyle.scaled(11)) {
            Button { selectEpisode(choice) } label: {
                playerEpisodeCover(choice, current: current)
            }
            .lucentContentButtonStyle()
            #if os(tvOS)
            .focused($focusedEpisodeID, equals: choice.id)
            .prefersDefaultFocus(choice.id == selectedEpisodeChoiceID, in: playerFocusScope)
            #endif
            .accessibilityLabel(caption)
            .accessibilityValue(Text(choice.watched ? "已观看" : "未观看"))
            .accessibilityAddTraits(current ? .isSelected : [])

            #if os(tvOS)
            VStack(alignment: .leading, spacing: 4) {
                Text(choice.item?.catalogEpisode?.name ?? choice.title)
                    .font(.system(size: 24, weight: .semibold))
                Text("第 \(choice.number) 集")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .accessibilityHidden(true)
            #else
            caption
                .font(.system(size: PlayerControlStyle.scaled(13), weight: current ? .semibold : .medium))
                .foregroundStyle(current ? .white : .white.opacity(0.82))
                .lineLimit(1)
                .accessibilityHidden(true)
            #endif
        }
        .frame(width: episodeCardWidth, alignment: .leading)
    }

    private func playerEpisodeCover(_ choice: EpisodeChoice, current: Bool) -> some View {
        let duration = current && session.duration > 0 ? session.duration : choice.duration
        let position = current ? session.currentTime : choice.position
        return EpisodeCardArtwork(itemID: choice.id, storedItem: choice.item, seriesID: choice.remote?.seriesId ?? episodeChoices.first?.remote?.seriesId, currentLocation: item.location)
            .frame(width: episodeCardWidth, height: episodeCardWidth * 9 / 16)
            .overlay {
                if current {
                    Color.black.opacity(0.22)
                    PlaybackWaveMark(playing: playbackIsActive && !session.isPreparing && !session.isBuffering &&
                                     !session.isSeekingPlayback && !isScanningForPlayback && waveSceneActive)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: current)
            .overlay(alignment: .topTrailing) {
                if choice.watched {
                    Image(systemName: "checkmark")
                        .font(.system(size: PlayerControlStyle.scaled(10), weight: .bold))
                        .foregroundStyle(.black)
                        .padding(PlayerControlStyle.scaled(4))
                        .background(.white, in: Circle())
                        .padding(8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let duration, duration.isFinite, duration > 0 {
                    Text(Self.timeLabel(duration))
                        .font(.system(size: PlayerControlStyle.scaled(11), weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 5))
                        .padding(8)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let duration, duration.isFinite, duration > 0, position.isFinite, position > 0 {
                    Rectangle()
                        .fill(current ? Color.accentColor : .white)
                        .frame(width: episodeCardWidth * min(position / duration, 1),
                               height: PlayerControlStyle.scaled(2))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            #if os(tvOS)
            .overlay {
                if current { RoundedRectangle(cornerRadius: 12).strokeBorder(.white, lineWidth: 4) }
            }
            #endif
    }

    private func openEpisodeList() {
        if case .episode(_, let season, _, _) = item.identity { selectedEpisodeSeason = season }
        #if os(tvOS)
        focusedEpisodeID = nil
        televisionPanelReturnButton = .playlist
        #endif
        secondaryPanel = nil
        controlsVisible = true
        showEpisodeList = true
        lastControlInteraction = Date()
    }

    private var filteredEpisodeChoices: [EpisodeChoice] {
        if item.identity?.seriesName == nil {
            return session.playlistEntries.map { entry in
                EpisodeChoice(id: "playlist-" + String(entry.index), title: entry.title, season: 0,
                              number: entry.index + 1, watched: false, item: nil, remote: nil)
            }
        }
        return episodeChoices.filter { selectedEpisodeSeason == nil || $0.season == selectedEpisodeSeason }
    }

    private var selectedEpisodeChoiceID: String {
        filteredEpisodeChoices.first(where: { $0.id == currentEpisodeID || $0.item?.id == item.id })?.id
            ?? filteredEpisodeChoices.first?.id ?? currentEpisodeID
    }

    private var currentEpisodeID: String {
        if item.identity?.seriesName == nil { return "playlist-" + String(session.currentPlaylistIndex) }
        switch item.location {
        case .embyItem(_, let id), .jellyfinItem(_, let id): return id
        default: return item.id.uuidString
        }
    }

    private var readyForNextEpisode: Bool {
        guard continuousPlayback, scenePhase == .active, followingEpisode != nil,
              !switchingEpisode, playerPage == nil else { return false }
        return session.didFinish || (session.shouldAdvanceEpisode &&
            !session.playlistEntries.indices.contains(session.currentPlaylistIndex + 1))
    }

    private var showsNextEpisode: Bool {
        guard nextEpisodePrompt, followingEpisode != nil, !switchingEpisode,
              !controlsLocked, !isSeeking, !session.isSeekingPlayback, !session.isPreparing,
              !session.didFinish, session.message == nil, secondaryPanel == nil, !showEpisodeList,
              playerPage == nil, scenePhase == .active else { return false }
        return NextEpisodePolicy.shouldPrompt(position: session.currentTime, duration: session.duration,
            credits: session.creditRanges.map { $0.start..<$0.end }, remaining: remainingPercent)
    }

    private func nextEpisodeButton(_ next: EpisodeChoice) -> some View {
        Button("播放下一集", systemImage: "forward.end.fill") { selectEpisode(next) }
            .lucentNativeGlassButton()
            .accessibilityHint(Text(next.title))
            #if os(tvOS)
            .focused($televisionPlaybackFocus, equals: .nextEpisode)
            .task {
                guard !primaryControlsVisible else { return }
                await Task.yield()
                if !Task.isCancelled && !primaryControlsVisible && showsNextEpisode {
                    televisionPlaybackFocus = .nextEpisode
                }
            }
            #endif
    }

    private func adjacentEpisode(forward: Bool) -> EpisodeChoice? {
        guard case .episode(_, let season, let number, _) = item.identity else { return nil }
        let current = (season, number)
        if forward {
            guard let index = NextEpisodePolicy.nextIndex(in: episodeChoices.map { ($0.season, $0.number) }, after: current) else { return nil }
            return episodeChoices[index]
        }
        return episodeChoices.last { ($0.season, $0.number) < current }
    }

    private func selectEpisode(_ choice: EpisodeChoice) {
        if item.identity?.seriesName == nil {
            showEpisodeList = false
            if let entry = session.playlistEntries.first(where: { choice.id == "playlist-" + String($0.index) }),
               entry.index != session.currentPlaylistIndex {
                session.selectPlaylistEntry(entry)
            }
            return
        }
        if choice.id == currentEpisodeID || choice.item?.id == item.id {
            showEpisodeList = false
            return
        }
        guard onSelectEpisode != nil, !switchingEpisode else { return }
        let selected: MediaItem?
        if let stored = choice.item {
            selected = stored
        } else if let remote = choice.remote {
            switch item.location {
            case .embyItem(let sourceID, _):
                selected = library.openEmbyItem(sourceID: sourceID, remote: remote)
            case .jellyfinItem(let sourceID, _):
                selected = library.openJellyfinItem(sourceID: sourceID, remote: remote)
            default:
                selected = nil
            }
        } else {
            selected = nil
        }
        guard let selected else { return }
        switchingEpisode = true
        showEpisodeList = false
        onSelectEpisode?(selected)
    }

    private func loadEpisodeChoices() async {
        guard let series = item.identity?.seriesName else { return }
        episodeLoading = true
        episodeError = nil
        let current = library.localLibraryItems.first { $0.id == item.id } ?? item
        let allowedLocalIDs = Set(library.localLibraryItems.map(\.id))
        let local = library.visibleItems.filter { candidate in
            guard sameEpisodeSource(candidate.location, item.location), candidate.missingSince == nil else { return false }
            switch item.location {
            case .embyItem, .jellyfinItem, .plexItem:
                return candidate.identity?.seriesName == series
            default:
                return allowedLocalIDs.contains(candidate.id) &&
                    (candidate.catalogGroupID == current.catalogGroupID ||
                     (candidate.metadata == nil && candidate.identity?.seriesName == current.identity?.seriesName))
            }
        }
        episodeChoices = local.compactMap { candidate in
            guard case .episode(_, let season, let number, _) = candidate.identity else { return nil }
            return EpisodeChoice(id: candidate.id.uuidString, title: candidate.title,
                                 season: season, number: number, watched: candidate.watched,
                                 item: candidate, remote: nil)
        }.sorted { ($0.season, $0.number, $0.title) < ($1.season, $1.number, $1.title) }
        if episodeChoices.isEmpty,
           case .episode(_, let season, let number, _) = item.identity {
            episodeChoices = [EpisodeChoice(id: currentEpisodeID, title: item.title,
                                            season: season, number: number, watched: item.watched,
                                            item: item, remote: nil)]
        }

        let source: (base: String, userID: String, itemID: String, token: String)?
        do {
            switch item.location {
            case .embyItem(let sourceID, let itemID):
                guard let server = library.embySources.first(where: { $0.id == sourceID }),
                      let token = try KeychainPasswordStore.embyToken(for: sourceID) else {
                    throw PlaybackError.fileUnavailable
                }
                source = (server.baseAddress, server.userID, itemID, token)
            case .jellyfinItem(let sourceID, let itemID):
                guard let server = library.jellyfinSources.first(where: { $0.id == sourceID }),
                      let token = try KeychainPasswordStore.jellyfinToken(for: sourceID) else {
                    throw PlaybackError.fileUnavailable
                }
                source = (server.baseAddress, server.userID, itemID, token)
            default:
                source = nil
            }
            if let source {
                let remote = try await ServerEpisodeClient.episodes(baseAddress: source.base,
                    userID: source.userID, itemID: source.itemID, token: source.token)
                if !remote.isEmpty {
                    episodeChoices = remote.map { episode in
                        EpisodeChoice(id: episode.id, title: episode.name,
                                      season: episode.parentIndexNumber ?? 0,
                                      number: episode.indexNumber ?? 0,
                                      watched: episode.userData?.played ?? false,
                                      item: nil, remote: episode)
                    }
                }
            }
        } catch {
            episodeError = "无法读取服务器剧集：\(error.localizedDescription)"
        }
        guard !Task.isCancelled else { return }
        episodeLoading = false
        if onSelectEpisode != nil, let next = adjacentEpisode(forward: true) {
            // A failed server query can leave a sparse list of previously opened episodes.
            if case .episode(_, let season, let number, _) = item.identity,
               episodeError == nil || (next.season == season && next.number == number + 1) {
                followingEpisode = next
            }
        }
    }

    private func sameEpisodeSource(_ candidate: MediaLocation, _ current: MediaLocation) -> Bool {
        switch (candidate, current) {
        case (.embyItem(let lhs, _), .embyItem(let rhs, _)),
             (.jellyfinItem(let lhs, _), .jellyfinItem(let rhs, _)),
             (.plexItem(let lhs, _, _), .plexItem(let rhs, _, _)):
            return lhs == rhs
        case (.embyItem, _), (.jellyfinItem, _), (.plexItem, _):
            return false
        case (_, .embyItem), (_, .jellyfinItem), (_, .plexItem):
            return false
        default:
            return true
        }
    }

    #if os(macOS)
    @State private var titlebarCenterY: CGFloat = 18

    private var macPlaybackStatus: some View {
        HStack(spacing: 7) {
            PlaybackNetworkSpeed(session: session, loading: loadingOverlayVisible)
            if let symbol = playbackNetworkSymbol(NetworkUsagePolicy.shared.route) {
                Image(systemName: symbol)
            }
            TimelineView(.everyMinute) { clock in
                Text(clock.date, format: .dateTime.hour().minute())
            }
        }
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.75)

    }
    #endif

    private static let videoScaleSymbol = "aspectratio"

    private var subtitleSearchPage: some View {
        SubtitleSearchView(item: library.items.first { $0.id == item.id } ?? item, videoURL: session.activePlaybackURL, onClose: closePlayerPage) { data, filename in
            session.installExternalSubtitle(data, filename: filename)
        }.environmentObject(library)
    }

    #if os(iOS) || os(macOS)
    private var mobilePlaybackTitle: String {
        guard case .episode(let series, let season, let number, let name) = item.identity else {
            return item.title
        }
        let title = MediaInfoLabels.known(series) ?? item.catalogDisplayTitle
        let code = String(format: "S%02dE%02d", season, number)
        let episode = MediaInfoLabels.known(item.catalogEpisode?.name) ?? MediaInfoLabels.known(name)
        return [title, code, episode == title ? nil : episode].compactMap { $0 }.joined(separator: " ")
    }
    #endif

    private var playbackHeader: some View {
        VStack(spacing: 8) {
            #if os(iOS)
            MobilePlaybackStatus(title: mobilePlaybackTitle, session: session, loading: loadingOverlayVisible)
            #endif
            playbackHeaderButtons
        }
        #if os(macOS)
        .frame(height: titlebarCenterY * 2)
        .background { PlaybackTitlebarProbe(centerY: $titlebarCenterY).allowsHitTesting(false) }
        .lucentPlaybackHorizontalPadding().padding(.bottom, 12)
        #else
        .lucentPlaybackHorizontalPadding().padding(.top, 8).padding(.bottom, 12)
        #endif
        .background(.linearGradient(colors: [.black.opacity(0.62), .clear],
                                    startPoint: .top, endPoint: .bottom))
    }

    private var playbackHeaderButtons: some View {
        ZStack {
            #if os(macOS)
            Text(mobilePlaybackTitle)
                .font(.headline)
                .lineLimit(1)
                .padding(.horizontal, 210)
            #endif
            HStack(spacing: 10) {
                #if os(macOS)
                Spacer()
                macPlaybackStatus
                #else
                roundControl("关闭播放器", systemImage: "xmark") {
                    #if os(iOS)
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { exitPlayback() }
                    #else
                    exitPlayback()
                    #endif
                }
                #endif
                #if !os(macOS)
                Spacer()
                #endif
                #if os(iOS)
                HStack(spacing: 0) {
                    menuTool(.scale, "画面大小", symbol: Self.videoScaleSymbol)
                    if !session.useMPV {
                        AudioRoutePicker(player: nativeWindowPlayer)
                            .frame(width: PlayerControlStyle.controlSize, height: PlayerControlStyle.controlSize)
                            .accessibilityLabel("音频输出设备")
                    }
                    if nativeWindowPlayer != nil {
                        toolButton("小窗播放", symbol: "pip.enter") { playerWindow.start() }
                            .disabled(!playerWindow.possible || session.engineSwitchTarget != nil)
                    }
                }
                .buttonStyle(.plain)
                .playbackMenuBar()
                #endif
            }
        }
    }

    private var playbackFooter: some View {
        VStack(spacing: 8) {
            playbackPrompts
            if let message = session.message {
                HStack(spacing: 14) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.red.opacity(0.9))
                    Text(LocalizedStringKey(message)).font(.system(size: PlayerControlStyle.scaled(12)))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading).lineLimit(2)
                    Button("重试") { session.retryPlayback() }
                        .font(.system(size: PlayerControlStyle.scaled(13), weight: .semibold))
                        .padding(.horizontal, 15).frame(minHeight: 36)
                        .background(.white.opacity(0.14), in: Capsule())
                        .disabled(session.engineSwitchTarget != nil)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
            }
            if let target = session.engineSwitchTarget {
                HStack(spacing: 8) {
                    LucentLoadingView().tint(.white).controlSize(.small)
                    Text("正在切换至 \(target.title)…")
                }
                .font(.system(size: PlayerControlStyle.scaled(12), weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            } else if let notice = session.engineSwitchNotice {
                Text(notice).font(.system(size: PlayerControlStyle.scaled(12)))
                    .foregroundStyle(PlayerControlStyle.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 14) {
                Text(Self.timeLabel(isSeeking ? seekPosition : session.currentTime))
                    .frame(minWidth: 52, alignment: .leading)
                seekTrack
                Text(showRemainingTime
                     ? "−" + Self.timeLabel(max(0, session.duration - (isSeeking ? seekPosition : session.currentTime)))
                     : Self.timeLabel(session.duration))
                    .frame(minWidth: 52, alignment: .trailing)
                    .onTapGesture { showRemainingTime.toggle() }
                    .accessibilityLabel(showRemainingTime ? "剩余时长" : "总时长")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { showRemainingTime.toggle() }
            }
            .font(.system(size: PlayerControlStyle.scaled(12), weight: .medium))
            .foregroundStyle(.white.opacity(0.86))

            if showsNextEpisode, let followingEpisode {
                nextEpisodeButton(followingEpisode)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            HStack(spacing: 12) {
                HStack(spacing: 0) {
                    if item.identity?.seriesName != nil || session.playlistEntries.count > 1 {
                        toolButton("播放列表", symbol: "list.bullet", action: openEpisodeList)
                    }
                    playerMenu(.rate) {
                        Text("\(Double(session.playbackRate).formatted(.number.locale(LocalizationPreferences.current.displayLocale)))×")
                            .font(.system(size: PlayerControlStyle.scaled(14), weight: .semibold))
                            .frame(width: PlayerControlStyle.scaled(48), height: PlayerControlStyle.controlSize)
                    }
                    .accessibilityLabel("播放速度 \(Double(session.playbackRate).formatted(.number.locale(LocalizationPreferences.current.displayLocale))) 倍")
                    if session.chapters.count > 1 {
                        menuTool(.chapters, "章节", symbol: "book")
                    }
                }
                .padding(.horizontal, 4)
                .playbackMenuBar()
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 14) {
                    if onSelectEpisode != nil, item.identity?.seriesName != nil {
                        let previous = adjacentEpisode(forward: false)
                        toolButton(previous.map { "上一集，\($0.title)" } ?? "上一集", symbol: "backward.end.fill") {
                            if let previous { selectEpisode(previous) }
                        }
                        .disabled(previous == nil)
                    }
                    toolButton("后退 \(Int(seekInterval)) 秒", symbol: "gobackward.\(Int(seekInterval))") {
                        session.skip(by: -seekInterval)
                    }
                    Button { session.togglePlayback() } label: {
                        Image(systemName: session.currentEngineHasFailed ? "arrow.clockwise" : playbackIsActive ? "pause.fill" : "play.fill")
                            .font(.system(size: PlayerControlStyle.scaled(24), weight: .semibold))
                            .frame(width: PlayerControlStyle.scaled(68), height: PlayerControlStyle.controlSize)
                            .contentShape(Capsule())
                    }
                    #if os(tvOS)
                    .prefersDefaultFocus(true, in: playerFocusScope)
                    #endif
                    .accessibilityLabel(session.currentEngineHasFailed ? "重试播放" : playbackIsActive ? "暂停" : "播放")
                    .lucentVideoGlass()
                    toolButton("前进 \(Int(seekInterval)) 秒", symbol: "goforward.\(Int(seekInterval))") {
                        session.skip(by: seekInterval)
                    }
                    if onSelectEpisode != nil, item.identity?.seriesName != nil {
                        let next = followingEpisode
                        toolButton(next.map { "下一集，\($0.title)" } ?? "下一集", symbol: "forward.end.fill") {
                            if let next { selectEpisode(next) }
                        }
                        .disabled(next == nil)
                    }
                }

                HStack(spacing: 0) {
                    #if os(macOS)
                    menuTool(.scale, "画面大小", symbol: Self.videoScaleSymbol)
                    #endif
                    menuTool(.audio, "音轨，\(audioSummary)", symbol: "waveform.circle")
                    menuTool(.subtitles, "字幕，\(subtitleSummary)", symbol: "captions.bubble")
                    #if os(iOS) || os(macOS)
                    menuTool(.danmaku, "弹幕", symbol: danmakuEnabled ? "d.circle.fill" : "d.circle")
                    #endif
                    menuTool(.settings, "更多设置", symbol: "ellipsis.circle")
                }
                .padding(.horizontal, 4)
                .playbackMenuBar()
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .lucentPlayerButtonStyle()
            .frame(height: PlayerControlStyle.controlSize + 8)
        }
        .lucentPlaybackHorizontalPadding().padding(.top, 12).padding(.bottom, 18)
        .background(.linearGradient(colors: [.clear, .black.opacity(0.48), .black.opacity(0.78)],
                                    startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder private var playbackPrompts: some View {
        let activeSegment = session.promptedSegment
        if let segment = activeSegment {
            HStack {
                skipButton("跳过\(segment.title)") { session.skipSegment(segment) }
                Spacer(minLength: 8)
            }
            .frame(minHeight: 36)
        }
    }

    private func toolButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: PlayerControlStyle.scaled(20), weight: .regular))
                #if !os(tvOS)
                .frame(width: PlayerControlStyle.controlSize, height: PlayerControlStyle.controlSize)
                .contentShape(Rectangle())
                #endif
        }
        .accessibilityLabel(title)
    }

    private var audioSummary: String {
        guard let index = session.selectedAudioIndex, session.audioOptions.indices.contains(index) else {
            return session.isPreparing ? "正在读取" : "自动选择"
        }
        return session.audioOptions[index]
    }

    private var subtitleSummary: String {
        guard session.subtitlesEnabled else { return "关闭" }
        if let index = session.selectedSubtitleIndex, session.subtitleOptions.indices.contains(index) {
            return SubtitleLanguageDisplay.title(session.subtitleOptions[index])
        }
        return session.hasSidecarSubtitle && session.subtitlesEnabled ? "外挂字幕" : "关闭"
    }

    private var currentChapter: PlaybackChapter? {
        session.chapters.last { $0.start <= session.currentTime }
    }

    #if os(tvOS)
    private func handleTelevisionBack(fromWindow: Bool) {
        #if DEBUG
        EngineLog.emit("[Lucent TV Back] owner=\(fromWindow ? "window" : "player") page=\(String(describing: playerPage)) expanded=\(drawerNavigation.expanded != nil) controls=\(controlsVisible)")
        #endif
        guard fromWindow == televisionOverlayOwnsBack else { return }
        guard Date().timeIntervalSince(televisionBackHandledAt) > 0.3 else { return }
        if drawerNavigation.expanded != nil, televisionDrawerOpen {
            televisionBackHandledAt = Date()
            withAnimation(.smooth(duration: 0.2)) { drawerNavigation.expanded = nil }
            return
        }
        if playerPage != nil { televisionBackHandledAt = Date(); closePlayerPage(); return }
        if secondaryPanel != nil || showEpisodeList || isSeeking {
            televisionBackHandledAt = Date()
            if secondaryPanel != nil || showEpisodeList { closeTelevisionPlayerOverlay() }
            else { finishTelevisionSeek(commit: false) }
        } else if controlsVisible {
            controlsVisible = false
        } else {
            exitPlayback()
        }
    }

    private func moveFocusFromTelevisionSeekTrack(up: Bool) {
        guard seekTrackFocused, primaryControlsVisible else { return }
        televisionPlaybackFocus = .panel(up ? .scale : .synopsis)
    }

    private func televisionSelectSeekTrack() {
        lastControlInteraction = Date()
        if isSeeking { finishTelevisionSeek(commit: true) }
        else { session.togglePlayback() }
    }

    // Hold recognition must survive a short seek, buffering, and focus transfer
    // from the hidden-controls button to the timeline after pausing.
    private var acceptsTelevisionScanPress: Bool {
        scenePhase == .active && !controlsLocked && secondaryPanel == nil
            && !showEpisodeList && playerPage == nil && (!controlsVisible || focusedTelevisionPanelButton == nil)
            && !session.didFinish && session.message == nil && session.engineSwitchTarget == nil
    }

    private var televisionSeekAvailable: Bool {
        acceptsTelevisionScanPress && session.duration.isFinite && session.duration > 0
    }

    private var canCommitTelevisionTap: Bool {
        !session.isPreparing && session.duration.isFinite && session.duration > 0
            && !session.didFinish && session.message == nil && session.engineSwitchTarget == nil
    }

    private var televisionDrawerOpen: Bool {
        switch playerPage {
        case .skip, .subtitleDisplay, .danmakuDisplay, .mediaInfo, .customRate: true
        case .subtitles, .danmaku, .synopsis, nil: false
        }
    }

    private var televisionOverlayOwnsBack: Bool {
        televisionDrawerOpen || (playerPage == nil && (secondaryPanel != nil || showEpisodeList || isSeeking))
    }

    private var televisionRemoteHandler: some View {
        // Window-level fallback covers the interval before the drawer acquires
        // focus. Search and other full-screen pages own their own Back command.
        TelevisionPlayerOverlayBackHandler(
            enabled: televisionOverlayOwnsBack,
            seekingEnabled: acceptsTelevisionScanPress,
            autoScanning: isScanningForPlayback,
            revealEnabled: acceptsTelevisionScanPress && !controlsVisible && televisionPlaybackFocus == nil,
            revealWithoutFocus: revealTelevisionControls,
            verticalNavigationEnabled: seekTrackFocused && primaryControlsVisible,
            moveVertically: moveFocusFromTelevisionSeekTrack,
            action: { handleTelevisionBack(fromWindow: true) },
            seek: startTelevisionScan,
            release: { pendingScanDirection = nil }
        )
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func televisionTapSeek(direction: Int) {
        guard acceptsTelevisionScanPress, !isScanningForPlayback else { return }
        let seconds = Double(direction) * seekInterval
        lastControlInteraction = Date()
        if isSeeking {
            shiftTelevisionSeek(by: seconds)
        } else if !canCommitTelevisionTap || loadingTapTarget != nil {
            // Show the requested position without recording it as watched before the first frame.
            let target = max(0, (loadingTapTarget ?? session.televisionSeekPosition) + seconds)
            loadingTapTarget = televisionSeekAvailable ? min(target, session.duration) : target
        } else {
            session.skip(by: seconds)
        }
    }

    private var televisionScanMultiplier: Double {
        let level = abs(televisionScanRate)
        let multiplier = [0.0, 12, 45, (45 + 150) / 2.0, 150][level]
        guard level >= 2 else { return multiplier }
        if session.duration > 7200 { return multiplier * 1.5 }
        if session.duration < 1200 { return multiplier * 0.5 }
        return multiplier
    }

    private func finishTelevisionSeek(commit: Bool, restorePosition: Bool = true) {
        let origin = televisionScanOrigin
        let target = seekPosition
        televisionScanRate = 0
        televisionScanOrigin = nil
        isSeeking = false
        lastControlInteraction = Date()
        guard let origin else {
            if commit { session.seek(to: target, interactive: true) }
            else { session.clearPreview() }
            return
        }

        session.setSystemPlayback(false, explicit: true)
        let destination = commit ? target : origin.time
        if restorePosition, session.isSeekingPlayback || abs(session.currentTime - destination) > 0.15 {
            session.seek(to: destination, resumeAfterSeek: commit || origin.playing, interactive: commit)
        } else {
            session.clearPreview()
            session.setSystemPlayback(commit || origin.playing, explicit: true)
        }
    }

    private func shiftTelevisionSeek(by seconds: Double) {
        guard session.duration.isFinite, session.duration > 0 else { return }
        if !isSeeking {
            seekPosition = session.currentTime
            isSeeking = true
        }
        seekPosition = min(session.duration, max(0, seekPosition + seconds))
        session.preview(at: seekPosition)
        revealTelevisionControls()
    }

    private func startTelevisionScan(direction: Int) {
        #if DEBUG
        session.auditSnapshot("remote scan direction=\(direction) accepted=\(acceptsTelevisionScanPress) visible=\(controlsVisible)")
        #endif
        guard acceptsTelevisionScanPress else { return }
        if !controlsVisible {
            revealTelevisionControls()
            televisionPlaybackFocus = .seek
        }
        guard televisionSeekAvailable else {
            pendingScanDirection = direction
            return
        }
        let nextLevel = min(4, max(-4, televisionScanRate + direction))
        if nextLevel == 0 {
            finishTelevisionSeek(commit: true)
            return
        }
        if televisionScanOrigin == nil {
            let position = min(session.duration, max(0, loadingTapTarget ?? session.televisionSeekPosition))
            loadingTapTarget = nil
            televisionScanOrigin = (position, session.playbackRequested)
            seekPosition = position
            isSeeking = true
            session.setSystemPlayback(false, explicit: true)
            session.preview(at: seekPosition, force: true)
        }
        televisionScanRate = nextLevel
        revealTelevisionControls()
        televisionPlaybackFocus = .seek
    }

    private func closeTelevisionPlayerOverlay() {
        if let panel = secondaryPanel {
            EngineLog.emit(panel == .synopsis ? "[Lucent TV Back] close synopsis" : "[Lucent TV Back] close options")
            closePanel()
        } else if showEpisodeList {
            EngineLog.emit("[Lucent TV Back] close playlist")
            televisionPanelReturnButton = .playlist
            showEpisodeList = false
            revealTelevisionControls()
        }
    }

    private func revealTelevisionControls() {
        lastControlInteraction = Date()
        guard !controlsLocked, secondaryPanel == nil, !showEpisodeList else { return }
        controlsVisible = true
    }

    private var televisionPlaybackTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            if case .episode(let series, _, let number, let name) = item.identity {
                let title = MediaInfoLabels.known(series) ?? item.catalogDisplayTitle
                let episode = MediaInfoLabels.known(item.catalogEpisode?.name)
                    ?? MediaInfoLabels.known(name) ?? item.title
                Text(title)
                    .font(.system(size: 42, weight: .semibold))
                HStack(spacing: 12) {
                    Text("第 \(number) 集").fixedSize()
                    if episode != title && episode != series &&
                        episode.replacingOccurrences(of: " ", with: "") != "第\(number)集" {
                        Text(episode)
                    }
                }
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.secondary)
            } else {
                Text(item.title)
                    .font(.system(size: 38, weight: .semibold))
            }
        }
        .lineLimit(1)
    }

    private var televisionFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 36) {
                televisionPlaybackTitle
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 22) {
                    televisionPanelButton(.scale)
                    televisionPanelButton(.rate)
                    televisionPanelButton(.subtitles)
                    televisionPanelButton(.audio)
                    televisionPanelButton(.danmaku)
                    televisionPanelButton(.settings)
                }
            }
            .frame(maxWidth: .infinity)
            .focusSection()
            HStack(spacing: 20) {
                let position = displayedSeekPosition
                Text(Self.timeLabel(position))
                seekTrack
                    .prefersDefaultFocus(primaryControlsVisible, in: playerFocusScope)
                Text(showRemainingTime
                     ? "−" + Self.timeLabel(max(0, session.duration - position))
                     : Self.timeLabel(session.duration))
            }
            .font(.system(size: 22, weight: .medium).monospacedDigit())
            .foregroundStyle(.white)
            .focusSection()
            if isScanningForPlayback {
                Color.clear.frame(height: 36).accessibilityHidden(true)
            }
            HStack(spacing: 32) {
                televisionPanelButton(.synopsis)
                if item.identity?.seriesName != nil || session.playlistEntries.count > 1 {
                    televisionPanelButton(.playlist)
                }
                if session.chapters.count > 1 {
                    televisionPanelButton(.chapters)
                }
                if showsNextEpisode, let followingEpisode {
                    Spacer()
                    nextEpisodeButton(followingEpisode)
                }
            }
            .font(.system(size: 27, weight: .semibold))
            .padding(.top, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
        }
        .padding(.horizontal, 80)
        .padding(.top, 44)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.32), location: 0.40),
                .init(color: .black.opacity(0.82), location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
    }
    private func televisionPanelButton(_ panel: ControlPanel) -> some View {
        Group {
            if panel == .playlist {
                toolButton(panel.rawValue, symbol: televisionPanelSymbol(panel), action: openEpisodeList)
            } else if panel == .synopsis {
                toolButton(panel.rawValue, symbol: televisionPanelSymbol(panel)) { openPanel(panel) }
            } else {
                menuTool(panel, panel.rawValue, symbol: televisionPanelSymbol(panel))
            }
        }
            .lucentNativeGlassButton(circle: true)
            .frame(width: PlayerControlStyle.controlSize, height: PlayerControlStyle.controlSize)
            .focused($televisionPlaybackFocus, equals: .panel(panel))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                televisionPanelAnchors[panel] = $0
            }
    }

    private func televisionPanelSymbol(_ panel: ControlPanel) -> String {
        switch panel {
        case .synopsis: "info.circle"
        case .scale: Self.videoScaleSymbol
        case .rate: "speedometer"
        case .subtitles: "captions.bubble"
        case .audio: "waveform.circle"
        case .settings: "ellipsis.circle"
        case .playlist: "list.bullet"
        case .chapters: "book"
        case .danmaku: danmakuEnabled ? "d.circle.fill" : "d.circle"
        }
    }
    #endif

    private func openPanel(_ panel: ControlPanel) {
        #if os(tvOS)
        if secondaryPanel == nil { televisionPanelReturnButton = focusedTelevisionPanelButton ?? panel }
        #endif
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
            secondaryPanel = panel
            showEpisodeList = false
        }
        lastControlInteraction = Date()
    }

    private func closePanel() {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
            secondaryPanel = nil
            controlsVisible = true
        }
        lastControlInteraction = Date()
    }

    #if os(tvOS)
    // The overlay and button may have different safe areas. Resolve the button
    // centre in the full overlay so edge-clamped panels still open from the icon.
    private func televisionPanelTransition(_ panel: ControlPanel, in frame: CGRect) -> AnyTransition {
        guard !reduceMotion, frame.width > 0, frame.height > 0,
              let button = televisionPanelAnchors[panel], !button.isEmpty else { return .opacity }
        let origin = UnitPoint(x: (button.midX - frame.minX) / frame.width,
                               y: (button.midY - frame.minY) / frame.height)
        let scale = AnyTransition.scale(scale: isTelevisionBottomPanel(panel) ? 0.55 : 0.18, anchor: origin)
        return .asymmetric(
            insertion: scale.combined(with: .opacity).animation(.spring(duration: 0.32, bounce: 0.08)),
            removal: scale.combined(with: .opacity).animation(.easeIn(duration: 0.18))
        )
    }

    #endif
    private var isScanningForPlayback: Bool {
        #if os(tvOS)
        televisionScanRate != 0
        #else
        false
        #endif
    }

    private var gestureIsActive: Bool {
        #if os(iOS)
        gestureActive || heldRate != nil
        #else
        false
        #endif
    }

    #if os(iOS)
    private func gestureOption(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: "lucent.gestures." + key) as? Bool ?? true
    }
    private func volumeHUDText(_ level: Float) -> String {
        "\("音量".lucentLocalized) \(Int((level * 100).rounded()))%"
    }

    private func showGestureHUD(_ text: String, persistent: Bool = false) {
        hudTask?.cancel()
        gestureHUD = text
        if !persistent {
            hudTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                gestureHUD = nil
            }
        }
        lastControlInteraction = Date()
    }
    private func finishGestureHold() {
        if let heldRate { session.setPlaybackRate(heldRate); self.heldRate = nil }
        gestureHUD = nil
        lastControlInteraction = Date()
    }
    private var playbackGestureSurface: some View {
        PlaybackGestureSurface(
            enabled: !controlsLocked && secondaryPanel == nil && !showEpisodeList && playerPage == nil &&
                scenePhase == .active && session.engineSwitchTarget == nil && !session.isPreparing &&
                !session.isSeekingPlayback && !session.currentEngineHasFailed && playbackStarted && !networkSuspended,
            singleTap: {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { controlsVisible.toggle() }
                lastControlInteraction = Date()
            },
            doubleTap: { x in
                let mode = UserDefaults.standard.string(forKey: "lucent.gestures.doubleTap") ?? "regional"
                guard mode != "off" else { return }
                if mode == "playPause" || (x >= 0.33 && x <= 0.67) {
                    session.togglePlayback()
                    showGestureHUD((session.playbackRequested ? "播放" : "暂停").lucentLocalized)
                } else if session.duration > 0 {
                    let delta = x < 0.33 ? -seekInterval : seekInterval
                    session.skip(by: delta)
                    showGestureHUD("\((delta > 0 ? "快进" : "快退").lucentLocalized) \(Int(abs(delta))) s")
                }
            },
            pan: { value, horizontal, state in
                if state == .began {
                    gestureActive = horizontal ? gestureOption("seek") && session.duration > 0 : gestureOption(value.x > 0.5 ? "volume" : "brightness")
                    gesturePreviewing = horizontal
                    gestureStartTime = session.currentTime
                    gestureTarget = gestureStartTime
                    gestureRightSide = value.x > 0.5
                    gestureStartLevel = gestureRightSide ? CGFloat(gestureVolume.value) : UIScreen.main.brightness
                    return
                }
                guard gestureActive else { return }
                if state == .changed {
                    if horizontal {
                        let span = UserDefaults.standard.object(forKey: "lucent.gestures.seekSpan") as? Double ?? 120
                        gestureTarget = max(0, min(max(0, session.duration - 0.5), gestureStartTime + Double(value.x) * span))
                        session.preview(at: gestureTarget)
                        if !seekPreviewEnabled {
                            showGestureHUD("\(Self.timeLabel(gestureTarget))  \(Int(gestureTarget - gestureStartTime)) 秒", persistent: true)
                        }
                    } else {
                        let level = max(0, min(1, gestureStartLevel - value.y * 1.5))
                        if gestureRightSide { gestureVolume.set(Float(level)) }
                        else {
                            if originalBrightness == nil { originalBrightness = UIScreen.main.brightness }
                            UIScreen.main.brightness = level
                        }
                        let message = gestureRightSide ? volumeHUDText(Float(level)) : "\("亮度".lucentLocalized) \(Int(level * 100))%"
                        showGestureHUD(message, persistent: true)
                    }
                } else if [.ended, .cancelled, .failed].contains(state) {
                    if horizontal && state == .ended && abs(gestureTarget - gestureStartTime) > 0.5 { session.seek(to: gestureTarget, interactive: true) }
                    session.clearPreview()
                    gestureActive = false
                    if !horizontal, gestureRightSide, state == .ended, let gestureHUD {
                        showGestureHUD(gestureHUD)
                    } else {
                        gestureHUD = nil
                    }
                    lastControlInteraction = Date()
                }
            },
            hold: { active in
                if active {
                    guard gestureOption("hold"), session.playbackRequested, heldRate == nil else { return }
                    heldRate = session.playbackRate
                    let rate = UserDefaults.standard.object(forKey: "lucent.gestures.holdRate") as? Double ?? 2
                    session.setPlaybackRate(Float(rate))
                    showGestureHUD("\(rate.formatted(.number.locale(LocalizationPreferences.current.displayLocale)))× 倍速播放", persistent: true)
                } else { finishGestureHold() }
            },
            pinch: { scale in
                guard gestureOption("pinch"), abs(scale - 1) > 0.1 else { return }
                videoScaleModeRaw = scale > 1 ? "fill" : "fit"
                showGestureHUD((scale > 1 ? "铺满屏幕" : "等比适应").lucentLocalized)
            })
        .ignoresSafeArea(.container)
    }
    #endif

    private var canAutoHidePlaybackControls: Bool {
        #if os(tvOS)
        // Playback intent keeps the timeout stable while an engine buffers.
        true
        #else
        !session.isPreparing && !session.isBuffering && !session.isSeekingPlayback
        #endif
    }

    private var playbackIsActive: Bool {
        session.playbackRequested && !session.didFinish
    }

    private var videoScaleMode: VideoScaleMode { VideoScaleMode(rawValue: videoScaleModeRaw) ?? .fit }

    private var seekPreviewWidth: CGFloat {
        #if os(tvOS)
        330
        #else
        160
        #endif
    }

    private func seekPreviewCard(at target: Double) -> some View {
        VStack(spacing: 5) {
            #if os(tvOS)
            let showsThumbnail = isScanningForPlayback || seekPreviewEnabled
            #else
            let showsThumbnail = seekPreviewEnabled
            #endif
            if showsThumbnail {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.65))
                    if let image = session.seekPreview {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                    }
                    if session.seekPreviewLoading { LucentLoadingView().tint(.white) }
                    else if session.seekPreviewUnavailable {
                        Image(systemName: "photo").font(.title3).foregroundStyle(.white.opacity(0.6))
                    }
                }.frame(width: seekPreviewWidth, height: seekPreviewWidth * 9 / 16)
                #if !os(tvOS)
                .overlay(alignment: .bottomTrailing) {
                    if session.seekPreview != nil, let time = session.seekPreviewTime {
                        Text("≈ " + Self.timeLabel(time)).font(.system(size: PlayerControlStyle.scaled(10)))
                            .padding(4).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4)).padding(4)
                    }
                }
                #endif
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            #if !os(tvOS)
            seekTimeBadge(at: target)
            #endif
        }.frame(width: seekPreviewWidth).accessibilityHidden(true)
    }

    #if os(tvOS)
    private var televisionScanBadge: some View {
        HStack(spacing: 5) {
            Image(systemName: televisionScanRate > 0 ? "forward.fill" : "backward.fill")
            Text(abs(televisionScanRate).formatted()).monospacedDigit()
        }
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(.white)
            .fixedSize()
            .padding(.horizontal, 12).padding(.vertical, 5)
            .lucentVideoGlass()
            .accessibilityHidden(true)
    }
    #else
    private func seekTimeBadge(at target: Double) -> some View {
        Text(Self.timeLabel(target))
            .font(.system(size: PlayerControlStyle.scaled(13), weight: .semibold))
            .fixedSize()
            .padding(.horizontal, 12).padding(.vertical, 5)
            .lucentVideoGlass()
            .accessibilityHidden(true)
    }
    #endif

    private var displayedSeekPosition: Double {
        if isSeeking { return seekPosition }
        #if os(tvOS)
        if let loadingTapTarget { return loadingTapTarget }
        if session.isSeekingPlayback { return session.televisionSeekPosition }
        #endif
        return session.currentTime
    }

    private var seekTrack: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let rawFraction = session.duration.isFinite && session.duration > 0
                ? displayedSeekPosition / session.duration : 0
            let fraction = rawFraction.isFinite ? min(1, max(0, rawFraction)) : 0
            let rawBuffered = session.duration.isFinite && session.duration > 0
                ? session.displayedBufferedTime / session.duration : 0
            let buffered = rawBuffered.isFinite ? min(1, max(0, rawBuffered)) : 0
            #if os(tvOS)
            let trackHeight: CGFloat = 10
            #else
            let trackHeight: CGFloat = isSeeking ? 8 : 5
            #endif
            let thumbSize: CGFloat = isSeeking ? 18 : 13
            let track = ZStack(alignment: .leading) {
                Capsule()
                    #if os(tvOS)
                    .fill(.white.opacity(seekTrackFocused ? 0.32 : 0.18))
                    #else
                    .fill(.white.opacity(0.14))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
                    #endif
                    .frame(height: trackHeight)
                if buffered > fraction {
                    Capsule()
                        #if os(tvOS)
                        .fill(.white.opacity(seekTrackFocused ? 0.48 : 0.38))
                        #else
                        .fill(.white.opacity(0.3))
                        #endif
                        .frame(width: max(0, width * buffered), height: trackHeight)
                }
                Capsule()
                    #if os(tvOS)
                    .fill(LinearGradient(
                        colors: seekTrackFocused ? [
                            Color(red: 0.52, green: 0.84, blue: 1),
                            Color(red: 0.12, green: 0.79, blue: 0.85),
                            Color(red: 0.02, green: 0.66, blue: 0.42)
                        ] : [.white.opacity(0.88)],
                        startPoint: .leading, endPoint: .trailing
                    ))
                    #else
                    .fill(.white)
                    #endif
                    .frame(width: max(0, width * fraction), height: trackHeight)
                #if os(tvOS)
                if isSeeking { seekThumb(width: width, fraction: fraction, size: thumbSize) }
                #else
                seekThumb(width: width, fraction: fraction, size: thumbSize)
                #endif
            }
            #if os(tvOS)
            .background {
                Color.clear
                    .frame(height: trackHeight)
                    .lucentVideoGlass(interactive: true)
            }
            #else
            .background {
                if #available(iOS 26, macOS 26, tvOS 26, *) {
                    Capsule()
                        .fill(.clear)
                        .glassEffect(.regular.tint(.black.opacity(0.35)), in: Capsule())
                        .frame(height: trackHeight)
                } else {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .frame(height: trackHeight)
                }
            }
            #endif
            #if !os(tvOS)
            .overlay(alignment: .topLeading) {
                if isSeeking {
                    seekPreviewCard(at: seekPosition)
                        .offset(x: min(max(0, width * fraction - seekPreviewWidth / 2), max(0, width - seekPreviewWidth)),
                                y: seekPreviewEnabled ? -132 : -42)
                        .allowsHitTesting(false)
                }
            }
            #endif
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSeeking)
            .opacity(session.duration > 0 ? 1 : 0.4)
            .frame(height: 42)
            .contentShape(Rectangle())
            #if !os(tvOS)
            track.gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard session.duration.isFinite, session.duration > 0 else { return }
                    isSeeking = true
                    seekPosition = min(1, max(0, value.location.x / width)) * session.duration
                    session.preview(at: seekPosition)
                }
                .onEnded { _ in
                    guard isSeeking else { return }
                    session.seek(to: seekPosition, interactive: true)
                    session.clearPreview()
                    isSeeking = false
                })
            #else
            let previewX = min(max(0, width * fraction - seekPreviewWidth / 2), max(0, width - seekPreviewWidth))
            Button(action: televisionSelectSeekTrack) { track }
                .buttonStyle(TelevisionSeekButtonStyle())
                .focused($televisionPlaybackFocus, equals: .seek)
                .onMoveCommand { direction in
                    switch direction {
                    case .left: televisionTapSeek(direction: -1)
                    case .right: televisionTapSeek(direction: 1)
                    case .up, .down: moveFocusFromTelevisionSeekTrack(up: direction == .up)
                    @unknown default: break
                    }
                }
                .focusEffectDisabled()
                .accessibilityHint("左右键跳转，长按左右键连续快进或快退")
                .overlay(alignment: .topLeading) {
                    if isSeeking {
                        seekPreviewCard(at: seekPosition)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: seekPreviewWidth, height: 0, alignment: .bottom)
                            .offset(x: previewX, y: -14)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if isScanningForPlayback {
                        televisionScanBadge
                            .frame(width: 0, height: 0, alignment: .top)
                            .offset(x: width * fraction, y: 4)
                            .allowsHitTesting(false)
                    }
                }
            #endif
        }
        .frame(height: 42)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Self.timeLabel(session.currentTime))，共 \(Self.timeLabel(session.duration))")
        #if os(tvOS)
        .accessibilityAction(named: Text("快进")) { session.skip(by: seekInterval) }
        .accessibilityAction(named: Text("快退")) { session.skip(by: -seekInterval) }
        #else
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: session.skip(by: seekInterval)
            case .decrement: session.skip(by: -seekInterval)
            @unknown default: break
            }
        }
        #endif
    }

    private func seekThumb(width: CGFloat, fraction: CGFloat, size: CGFloat) -> some View {
        Circle()
            .fill(.white)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.28), radius: 5, y: 1)
            .offset(x: min(max(0, width - size), max(0, width * fraction - size / 2)))
    }

    #if !os(tvOS)
    private var playbackLockButton: some View {
        roundControl("锁定或解锁控制", systemImage: controlsLocked ? "lock.fill" : "lock.open") {
            controlsLocked.toggle()
        }
    }
    #endif

    private func roundControl(_ title: String, systemImage: String,
                              action: @escaping () -> Void) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly).lucentPlayerButtonStyle()
            .font(.system(size: PlayerControlStyle.scaled(19), weight: .medium))
            .frame(width: PlayerControlStyle.controlSize, height: PlayerControlStyle.controlSize)
            .contentShape(Circle())
            .lucentVideoGlass()
    }

    private func skipButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(LocalizedStringKey(title)).font(.system(size: PlayerControlStyle.scaled(12), weight: .semibold)).lineLimit(1)
                Image(systemName: "forward.end.fill").font(.system(size: PlayerControlStyle.scaled(10)))
            }
            .padding(.horizontal, 15).frame(minHeight: 36)
            .lucentVideoGlass(interactive: true)
            .frame(minHeight: 44)
        }
        #if os(tvOS)
        .buttonStyle(.plain)
        #else
        .lucentPlayerButtonStyle()
        #endif
    }

    private static func timeLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let value = Int(seconds)
        let hours = value / 3600
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, value / 60 % 60, value % 60)
        }
        return String(format: "%02d:%02d", value / 60, value % 60)
    }

}

private extension View {
    @ViewBuilder func playbackMenuBar() -> some View {
        #if os(iOS) || os(macOS)
        // Only the bar's backdrop is glass. Each system menu owns its own source rect.
        fixedSize()
            .background { Color.clear.lucentVideoGlass().allowsHitTesting(false) }
        #else
        lucentVideoGlass()
        #endif
    }

    func playbackChromeVisible(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}

struct PlaybackValueMenu: View {
    let title: LocalizedStringKey
    @Binding var selection: Double
    let values: [Double]
    let format: (Double) -> String

    var body: some View {
        Menu {
            #if os(tvOS)
            Text(title)
            #endif
            Picker(title, selection: $selection) {
                ForEach(values.contains(selection) ? values : (values + [selection]).sorted(), id: \.self) {
                    Text(format($0)).tag($0)
                }
            }.pickerStyle(.inline)
        } label: {
            Text(title)
            Text(format(selection))
        }
    }
}

struct PlaybackOffsetMenu: View {
    let value: Double
    let resetTitle: LocalizedStringKey
    let adjust: (Double) -> Void

    var body: some View {
        Menu {
            #if os(tvOS)
            Text("时间偏移")
            #endif
            Button("提前半秒") { adjust(-0.5) }
            Button("延后半秒") { adjust(0.5) }
            Button(resetTitle) { adjust(-value) }.disabled(value == 0)
        } label: {
            Text("时间偏移")
            Text("\(value.formatted(.number.precision(.fractionLength(1)))) 秒")
        }
        #if !os(macOS)
        .menuActionDismissBehavior(.disabled)
        #endif
    }
}

private extension PlaybackSession {
    func menuAudioTitle(_ index: Int, transcoding: Bool) -> String {
        let tracks = serverTracks.audio
        let option = audioOptions[index]
        return !transcoding && tracks.count == audioOptions.count
            ? Self.audioLabel(tracks[index].title, detail: option) : option
    }
}

// Compare values captured at render time, not live bindings. Video clock and
// buffer publications must not rebuild a menu during its presentation transition.
#if os(iOS)
private struct PlaybackMenuButton: UIViewRepresentable {
    let title: String
    let symbol: String?
    var value: String? = nil
    let actions: @MainActor () -> [UIMenuElement]
    let size: CGFloat

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.titleLabel?.font = .systemFont(ofSize: PlayerControlStyle.scaled(14), weight: .semibold)
        button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(
            pointSize: PlayerControlStyle.scaled(20), weight: .regular, scale: .medium), forImageIn: .normal)
        button.imageView?.adjustsImageSizeForAccessibilityContentSizeCategory = false
        button.tintColor = .label
        return button
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }

    func updateUIView(_ button: UIButton, context: Context) {
        button.setImage(symbol.flatMap { UIImage(systemName: $0) }, for: .normal)
        button.setTitle(value, for: .normal)
        button.accessibilityLabel = title.lucentLocalized
        let choices = UIDeferredMenuElement.uncached { [actions] complete in
            complete(actions())
        }
        button.menu = UIMenu(title: title.lucentLocalized, children: [choices])
    }

    static func audioActions(_ session: PlaybackSession, transcoding: Bool) -> [UIMenuElement] {
        let options = session.audioOptions
        let tracks = session.serverTracks.audio
        var actions: [UIMenuElement] = options.indices.map { index in
            let title = session.menuAudioTitle(index, transcoding: transcoding)
            let parts = title.components(separatedBy: " · ")
            let action = UIAction(title: parts[0], state: session.selectedAudioIndex == index ? .on : .off) { [weak session] _ in
                session?.selectAudio(index)
            }
            if parts.count > 1 { action.subtitle = parts.dropFirst().joined(separator: " · ") }
            return action
        }
        if (transcoding || options.isEmpty) && !tracks.isEmpty {
            let choices = tracks.map { track in
                UIAction(title: track.title, state: session.selectedServerAudioID == track.id ? .on : .off) { [weak session] _ in
                    session?.switchServerAudio(track.id)
                }
            }
            actions.append(UIMenu(title: "服务器音轨".lucentLocalized, children: choices))
        }
        if actions.isEmpty {
            let message = session.isPreparing ? "正在读取音轨" : "没有可切换的音轨"
            actions.append(UIAction(title: message.lucentLocalized, attributes: .disabled) { _ in })
        }
        return actions
    }
}
#endif

private enum PlaybackMenuState: Equatable {
    case speed(Float)
    case scale(String)
    case audio([String], Int?, [ServerPlaybackTrack], Int?, Bool)
    case subtitles([String], Int?, Bool, Bool, [ServerPlaybackTrack], Int?, String?, Bool,
                   Double, Double, Double, Double)
    case danmaku(Bool, UUID, String)
    case playlist(Int, String?, [PlaylistResolver.Entry], Int)
    case chapters([PlaybackChapter], Int?)
    case settings(MobileSkipProfile, String, Double, PlaybackSkipDraft)
    case nonMenu
}

private struct PlaybackMenuSource: View, Equatable {
    let itemID: UUID
    let state: PlaybackMenuState
    let build: () -> AnyView

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.itemID == rhs.itemID && lhs.state == rhs.state
    }

    var body: some View { build() }
}

private extension PlaybackView {
    private func menuState(_ panel: ControlPanel) -> PlaybackMenuState {
        switch panel {
        case .rate: return .speed(session.playbackRate)
        case .scale: return .scale(videoScaleModeRaw)
        case .audio:
            return .audio(session.audioOptions, session.selectedAudioIndex, session.serverTracks.audio,
                          session.selectedServerAudioID, session.isPreparing)
        case .subtitles:
            return .subtitles(session.subtitleOptions, session.selectedSubtitleIndex, session.subtitlesEnabled,
                              session.hasSidecarSubtitle, session.serverTracks.subtitles, session.selectedServerSubtitleID,
                              session.subtitleNotice, session.engineSwitchTarget != nil, session.subtitleDelay,
                              subtitleFontScale, subtitleBackgroundOpacity, subtitleBrightness)
        case .danmaku: return .danmaku(danmakuEnabled, danmaku.revision, danmaku.phaseLabel)
        case .playlist:
            return .playlist(episodeMenuRevision, episodeError, session.playlistEntries, session.currentPlaylistIndex)
        case .chapters: return .chapters(session.chapters, currentChapter?.id)
        case .settings: return .settings(session.mobileSkip, videoScaleModeRaw, session.duration, skipDraft)
        case .synopsis: return .nonMenu
        }
    }

    private func menuTool(_ panel: ControlPanel, _ title: String, symbol: String) -> some View {
        playerMenu(panel) {
            Image(systemName: symbol)
                .font(.system(size: PlayerControlStyle.scaled(20), weight: .regular))
                #if !os(tvOS)
                .frame(width: PlayerControlStyle.controlSize, height: PlayerControlStyle.controlSize)
                .contentShape(Rectangle())
                #endif
        }
        .accessibilityLabel(title)
    }

    private func playerMenu<Label: View>(_ panel: ControlPanel, @ViewBuilder label: @escaping () -> Label) -> some View {
        PlaybackMenuSource(itemID: item.id, state: menuState(panel)) {
            #if os(iOS)
            if panel == .audio {
                let transcoding = transcodeBitrate != nil
                return AnyView(PlaybackMenuButton(title: panel.rawValue, symbol: "waveform.circle", actions: { [weak session] in
                    guard let session else { return [] }
                    return PlaybackMenuButton.audioActions(session, transcoding: transcoding)
                }, size: PlayerControlStyle.controlSize)
                    .frame(width: PlayerControlStyle.controlSize, height: PlayerControlStyle.controlSize))
            } else if panel == .scale {
                let mode = $videoScaleModeRaw
                return AnyView(PlaybackMenuButton(title: panel.rawValue, symbol: Self.videoScaleSymbol, actions: {
                    VideoScaleMode.allCases.map { choice in
                        UIAction(title: choice.title.lucentLocalized, state: mode.wrappedValue == choice.rawValue ? .on : .off) { _ in
                            mode.wrappedValue = choice.rawValue
                        }
                    }
                }, size: PlayerControlStyle.controlSize)
                    .frame(width: PlayerControlStyle.controlSize, height: PlayerControlStyle.controlSize))
            } else if panel == .rate {
                let width = PlayerControlStyle.scaled(48)
                let value = Double(session.playbackRate).formatted(.number.locale(LocalizationPreferences.current.displayLocale)) + "×"
                return AnyView(PlaybackMenuButton(title: panel.rawValue, symbol: nil, value: value, actions: { [weak session] in
                    guard let session else { return [] }
                    let rate = session.playbackRate
                    var actions: [UIMenuElement] = Self.speedOptions(rate).map { speed in
                        UIAction(title: speed.formatted(.number.precision(.fractionLength(0...2))) + "×",
                                 state: speed == rate ? .on : .off) { _ in session.setPlaybackRate(speed) }
                    }
                    let custom = UIAction(title: "自定义速度".lucentLocalized) { _ in
                        playerPage = .customRate
                    }
                    custom.subtitle = rate.formatted(.number.precision(.fractionLength(1...2))) + "×"
                    actions.append(custom)
                    return actions
                }, size: width)
                    .frame(width: width, height: PlayerControlStyle.controlSize))
            } else {
                return nativeMenu(panel, label: label)
            }
            #else
            nativeMenu(panel, label: label)
            #endif
        }
        .equatable()
    }

    @ViewBuilder private func menuChoices(_ panel: ControlPanel) -> some View {
        switch panel {
        case .scale: scaleChoices
        case .rate: speedChoices
        case .audio: audioChoices
        case .subtitles: subtitleChoices
        case .danmaku:
            DanmakuSettingsView(model: danmaku, item: item, openSearch: { openSearchPage(.danmaku) },
                                openDisplay: {
                                    playerPage = .danmakuDisplay
                                })
        case .playlist: EmptyView()
        case .chapters: chapterChoices
        case .settings: settingsChoices
        case .synopsis: EmptyView()
        }
    }

    private func nativeMenu<Label: View>(_ panel: ControlPanel, @ViewBuilder label: () -> Label) -> AnyView {
        let menu = Menu {
            #if os(macOS)
            switch panel {
            case .audio, .subtitles, .danmaku, .settings:
                Section {
                    menuChoices(panel)
                } header: {
                    Text(LocalizedStringKey(panel.rawValue))
                }
            default:
                menuChoices(panel)
            }
            #else
            Section {
                menuChoices(panel)
            } header: {
                Text(LocalizedStringKey(panel.rawValue))
            }
            #endif
        } label: { label() }
        .menuOrder(.fixed)
        #if os(iOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .contentShape(Rectangle())
        #elseif os(tvOS)
        .menuStyle(.button)
        #elseif os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        return AnyView(menu)
    }

    @ViewBuilder var settingsChoices: some View {
        Button("片头片尾") {
            session.editingSkip = true
            playerPage = .skip
        }
        Button("媒体信息") { playerPage = .mediaInfo }
    }

    var scaleChoices: some View {
        #if os(tvOS)
        ForEach(VideoScaleMode.allCases, id: \.rawValue) { mode in
            Toggle(LocalizedStringKey(mode.title), isOn: Binding(get: { videoScaleModeRaw == mode.rawValue },
                                                                 set: { _ in videoScaleModeRaw = mode.rawValue }))
        }
        #else
        Picker("画面大小", selection: $videoScaleModeRaw) {
            ForEach(VideoScaleMode.allCases, id: \.rawValue) { mode in
                Text(LocalizedStringKey(mode.title)).tag(mode.rawValue)
            }
        }.pickerStyle(.inline)
        #endif
    }

    private static func speedOptions(_ rate: Float) -> [Float] {
        let presets: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3, 4]
        return presets.contains(rate) ? presets : (presets + [rate]).sorted()
    }

    @ViewBuilder var speedChoices: some View {
        let rate = session.playbackRate
        #if os(tvOS)
        ForEach(Self.speedOptions(rate), id: \.self) { speed in
            Toggle(isOn: Binding(get: { rate == speed }, set: { _ in session.setPlaybackRate(speed) })) {
                Text("\(speed.formatted(.number.precision(.fractionLength(0...2))))×")
            }
        }
        #else
        Picker("播放速度", selection: Binding(get: { session.playbackRate }, set: session.setPlaybackRate)) {
            ForEach(Self.speedOptions(rate), id: \.self) {
                Text("\($0.formatted(.number.precision(.fractionLength(0...2))))×").tag($0)
            }
        }.pickerStyle(.inline)
        #endif
        Button("自定义速度") { playerPage = .customRate }
    }

    var chapterChoices: some View {
        ForEach(session.chapters) { chapter in
            let start = Self.timeLabel(chapter.start)
            let end = chapter.end ?? session.chapters.first { $0.start > chapter.start }?.start ?? session.duration
            let interval = end.isFinite && end > chapter.start ? start + " – " + Self.timeLabel(end) : start
            Toggle(isOn: Binding(get: { currentChapter?.id == chapter.id }, set: { _ in
                session.seek(to: chapter.start)
            })) {
                Text(verbatim: chapter.title)
                Text(verbatim: interval)
            }
        }
    }

    @ViewBuilder var audioChoices: some View {
        if !session.audioOptions.isEmpty {
            #if os(tvOS) || os(macOS)
            ForEach(session.audioOptions.indices, id: \.self) { index in
                let parts = session.menuAudioTitle(index, transcoding: transcodeBitrate != nil).components(separatedBy: " · ")
                Toggle(isOn: Binding(get: { session.selectedAudioIndex == index }, set: { _ in session.selectAudio(index) })) {
                    Text(verbatim: parts[0])
                    if parts.count > 1 { Text(verbatim: parts.dropFirst().joined(separator: " · ")) }
                }
            }
            #else
            Picker("音轨", selection: Binding(get: { session.selectedAudioIndex }, set: { index in
                if let index { session.selectAudio(index) }
            })) {
                ForEach(session.audioOptions.indices, id: \.self) { index in
                    Text(verbatim: session.menuAudioTitle(index, transcoding: transcodeBitrate != nil))
                        .tag(Optional(index))
                }
            }.pickerStyle(.inline)
            #endif
        } else if session.serverTracks.audio.isEmpty {
            if session.isPreparing { Text("正在读取音轨") } else { Text("没有可切换的音轨") }
        }
        if (transcodeBitrate != nil || session.audioOptions.isEmpty), !session.serverTracks.audio.isEmpty {
            Menu("服务器音轨") {
                Picker("服务器音轨", selection: Binding(get: { session.selectedServerAudioID }, set: { id in
                    if let id { session.switchServerAudio(id) }
                })) {
                    ForEach(session.serverTracks.audio) { Text($0.title).tag(Optional($0.id)) }
                }.pickerStyle(.inline)
            }
        }
    }

    @ViewBuilder var subtitleChoices: some View {
        Button("搜索字幕") { openSearchPage(.subtitles) }
            .disabled(session.engineSwitchTarget != nil)
        if !session.subtitleOptions.isEmpty {
            Picker("字幕", selection: Binding<Int?>(get: {
                guard session.subtitlesEnabled else { return -1 }
                return session.selectedSubtitleIndex ?? (session.hasSidecarSubtitle ? nil : -1)
            }, set: { index in
                if let index { session.selectEmbeddedSubtitle(index == -1 ? nil : index) }
            })) {
                Text("关闭字幕").tag(Optional(-1))
                ForEach(session.subtitleOptions.indices, id: \.self) { index in
                    Text(SubtitleLanguageDisplay.title(session.subtitleOptions[index])).tag(Optional(index))
                }
            }.pickerStyle(.inline)
        }
        if let notice = session.subtitleNotice { Text(notice) }
        if session.hasSidecarSubtitle {
            Toggle("显示外挂字幕", isOn: Binding(get: { session.subtitlesEnabled }, set: {
                if session.subtitlesEnabled != $0 { session.toggleSidecarSubtitle() }
            }))
        }
        if transcodeBitrate != nil, !session.serverTracks.subtitles.isEmpty {
            Menu("服务器字幕") {
                Picker("服务器字幕", selection: Binding(get: { session.selectedServerSubtitleID }, set: { id in
                    if let id { session.switchServerSubtitle(id) }
                })) {
                    Text("关闭字幕").tag(Optional(0))
                    ForEach(session.serverTracks.subtitles) {
                        Text(SubtitleLanguageDisplay.title($0.title)).tag(Optional($0.id))
                    }
                }.pickerStyle(.inline)
            }
        }
        Button("显示设置") { playerPage = .subtitleDisplay }
    }

    private func openSearchPage(_ page: PlayerPage) {
        guard playerPage == nil else { return }
        resumeAfterSearch = session.playbackRequested && !session.didFinish
        session.setSystemPlayback(false, explicit: true)
        playerPage = page
    }

    func closePlayerPage() {
        guard let page = playerPage else { return }
        if resumeAfterSearch {
            resumeAfterSearch = false
            session.setSystemPlayback(true, explicit: true)
        }
        session.editingSkip = false
        playerPage = nil
        controlsVisible = true
        lastControlInteraction = Date()
        #if os(tvOS)
        drawerNavigation.expanded = nil
        televisionBackHandledAt = Date()
        switch page {
        case .customRate: televisionPlaybackFocus = .panel(.rate)
        case .danmaku, .danmakuDisplay: televisionPlaybackFocus = .panel(.danmaku)
        case .subtitles, .subtitleDisplay: televisionPlaybackFocus = .panel(.subtitles)
        default: televisionPlaybackFocus = .panel(.settings)
        }
        #elseif os(macOS)
        macPlaybackFocused = true
        #endif
    }

    // Keep the playback surface mounted: its onDisappear tears down the session.
    @ViewBuilder private func pageContent(_ page: PlayerPage) -> some View {
        if page == .customRate {
            PlayerSettingsDrawer(dismiss: closePlayerPage) { close in
                PlaybackRateEditor(rate: session.playbackRate, close: close, apply: session.setPlaybackRate)
            }
        } else if page == .mediaInfo {
            PlayerSettingsDrawer(dismiss: closePlayerPage) { _ in
                MediaDetailsPanel(session: session, item: item, remoteID: currentEpisodeID,
                                  seriesID: episodeChoices.first?.remote?.seriesId)
            }
        } else if page == .skip {
            MobileSkipPanel(session: session, item: item, close: closePlayerPage)
                .id(item.id)
        } else if page == .subtitleDisplay {
            PlayerSettingsDrawer(dismiss: closePlayerPage) { _ in
                SubtitleDisplayPanel(session: session, settings: $captionSettings,
                                     scale: $subtitleFontScale, background: $subtitleBackgroundOpacity,
                                     brightness: $subtitleBrightness)
            }
        } else if page == .danmakuDisplay {
            PlayerSettingsDrawer(dismiss: closePlayerPage) { _ in
                DanmakuDisplayPanel()
            }
        } else {
            #if os(macOS)
            if page == .subtitles || page == .danmaku {
                GeometryReader { geo in
                    Color.black.opacity(0.3).ignoresSafeArea().onTapGesture(perform: closePlayerPage)
                    fullPlayerPage(page)
                        .frame(width: min(480, max(0, geo.size.width - 48)),
                               height: min(440, max(0, geo.size.height - 64)))
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                        .shadow(radius: 20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                fullPlayerPage(page)
            }
            #else
            fullPlayerPage(page)
            #endif
        }
    }

    private func fullPlayerPage(_ page: PlayerPage) -> some View {
        Group {
            if page == .subtitles {
                subtitleSearchPage
            } else if page == .danmaku {
                DanmakuSearchView(model: danmaku, item: item, close: closePlayerPage)
            } else {
                NavigationStack {
                    Group {
                        switch page {
                        case .synopsis:
                            ScrollView { Text(item.serverSummary ?? item.metadata?.summary ?? "暂无简介".lucentLocalized).padding() }
                                .navigationTitle("简介")
                        case .customRate, .skip, .danmakuDisplay, .subtitleDisplay: EmptyView()
                        case .subtitles, .danmaku, .mediaInfo: EmptyView()
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("完成", action: closePlayerPage) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background, ignoresSafeAreaEdges: .all)
        #if os(tvOS) || os(macOS)
        .onExitCommand(perform: closePlayerPage)
        #endif
    }
}
