import AVKit
import CoreImage
import SwiftUI

enum VideoScaleMode: String, CaseIterable {
    // Keep the persisted fill value for the existing aspect-preserving crop mode.
    case fit, stretch, fill

    var title: String {
        switch self {
        case .fit: "等比适应"
        case .stretch: "拉伸全屏"
        case .fill: "裁切全屏"
        }
    }
    var videoGravity: AVLayerVideoGravity {
        switch self {
        case .fit: .resizeAspect
        case .stretch: .resize
        case .fill: .resizeAspectFill
        }
    }
}

/// Reads the asset already opened by AVPlayer. No second URL probe/demuxer is
/// started for the information panel, and audio/video failures are independent.
@MainActor
enum NativePlaybackMediaInfo {
    static func read(asset: AVAsset, selectedAudioSubtype: UInt32?) async -> PlaybackMediaFeatures {
        var result = PlaybackMediaFeatures.unknown
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let descriptions = try? await track.load(.formatDescriptions),
           let description = descriptions.first {
            let tag = fourCC(CMFormatDescriptionGetMediaSubType(description))
            result.videoCodecTag = tag
            result.videoCodec = ["hev1", "hvc1", "dvhe", "dvh1"].contains(tag ?? "") ? "hevc" : tag
            let dimensions = CMVideoFormatDescriptionGetDimensions(description)
            if dimensions.width > 0, dimensions.height > 0 {
                result.resolution = "\(dimensions.width)×\(dimensions.height)"
            }
            if descriptions.contains(where: DolbyVisionSupport.formatHasDolbyVision) {
                result.dynamicRange = "Dolby Vision"
            } else {
                let transfer = CMFormatDescriptionGetExtension(description,
                    extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                result.dynamicRange = MediaInfoLabels.dynamicRange(transfer: transfer)
            }
        }
        if let selectedAudioSubtype { result.audioCodec = fourCC(selectedAudioSubtype) }
        else if let track = try? await asset.loadTracks(withMediaType: .audio).first,
                let description = try? await track.load(.formatDescriptions).first {
            result.audioCodec = fourCC(CMFormatDescriptionGetMediaSubType(description))
        }
        return result
    }

    static func streamData(asset: AVAsset) async -> Data? {
        var rows: [[String:Any]] = []
        for (type, name) in [(AVMediaType.video,"Video"),(.audio,"Audio"),(.subtitle,"Subtitle"),(.text,"Subtitle")] {
            for track in (try? await asset.loadTracks(withMediaType:type)) ?? [] {
                guard !Task.isCancelled else { return nil }
                var row: [String:Any] = ["Type":name,"Index":Int(track.trackID),"IsExternal":false]
                if let description = try? await track.load(.formatDescriptions).first {
                    let tag = fourCC(CMFormatDescriptionGetMediaSubType(description))
                    row["Codec"] = tag; if type == .video { row["CodecTag"] = tag }
                }
                row["Language"] = try? await track.load(.languageCode)
                rows.append(row)
            }
        }
        return try? JSONSerialization.data(withJSONObject:rows)
    }

    private static func fourCC(_ code: UInt32) -> String? {
        let bytes = [UInt8((code >> 24) & 0xff), UInt8((code >> 16) & 0xff),
                     UInt8((code >> 8) & 0xff), UInt8(code & 0xff)]
        guard bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces)
    }
}

#if DEBUG && os(iOS)
import ObjectiveC

// Opt-in transport tracing for the real-device regression. This never runs on
// a normal launch and observes calls without changing their behavior.
extension AVPlayer {
    private nonisolated static let lucentTransportAudit: Void = {
        for (original, replacement) in [
            (#selector(AVPlayer.pause), #selector(AVPlayer.lucentAuditPause)),
            (#selector(setter: AVPlayer.rate), #selector(AVPlayer.lucentAuditSetRate(_:)))
        ] {
            if let lhs = class_getInstanceMethod(AVPlayer.self, original),
               let rhs = class_getInstanceMethod(AVPlayer.self, replacement) {
                method_exchangeImplementations(lhs, rhs)
            }
        }
    }()

    nonisolated static func enableLucentTransportAudit() { _ = lucentTransportAudit }

    @objc private nonisolated func lucentAuditPause() {
        NSLog("Lucent transport pause player=%@ stack=%@", String(describing: ObjectIdentifier(self)),
              Thread.callStackSymbols.prefix(14).joined(separator: "\n"))
        lucentAuditPause()
    }

    @objc private nonisolated func lucentAuditSetRate(_ value: Float) {
        if value == 0 {
            NSLog("Lucent transport rate=0 player=%@ stack=%@", String(describing: ObjectIdentifier(self)),
                  Thread.callStackSymbols.prefix(14).joined(separator: "\n"))
        }
        lucentAuditSetRate(value)
    }
}
#endif

#if os(macOS)
typealias PlaybackDisplay = AVPlayerLayer
#else
typealias PlaybackDisplay = AVPlayerViewController
#endif

#if os(iOS) || os(tvOS)
private extension AVPlayer {
    func configureBackgroundTransport() {
        #if os(tvOS)
        audiovisualBackgroundPlaybackPolicy = .pauses
        #else
        audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        #endif
    }
}

/// Sodalite's native route presents AetherEngine's AVPlayer through AVKit;
/// AetherPlayerView is reserved for its software display layer.
struct AetherAVKitSurface: UIViewControllerRepresentable {
    let player: AVPlayer?
    let bindDisplay: (PlaybackDisplay) -> Void
    var detachForPictureInPicture = false
    var videoGravity: AVLayerVideoGravity = .resizeAspect
    var onReady: @MainActor @Sendable (Bool) -> Void = { _ in }
    final class Coordinator {
        var observation: NSKeyValueObservation?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        // Disable AVKit's controls before player binding or gravity can load its view.
        controller.showsPlaybackControls = false
        controller.player = detachForPictureInPicture ? nil : player
        player?.configureBackgroundTransport()
        controller.videoGravity = videoGravity
        bindDisplay(controller)
        #if os(tvOS)
        controller.view.isUserInteractionEnabled = false
        #endif
        controller.allowsPictureInPicturePlayback = false
        #if os(iOS)
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        #endif
        let callback = onReady
        context.coordinator.observation = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, change in
            let ready = change.newValue ?? false
            Task { @MainActor in callback(ready) }
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        let boundPlayer = detachForPictureInPicture ? nil : player
        if controller.player !== boundPlayer { controller.player = boundPlayer }
        // AVKit resets gravity on a player rebind. Set the visible controller,
        // not only Aether's separate, unmounted native AVPlayerLayer.
        if controller.videoGravity != videoGravity { controller.videoGravity = videoGravity }
    }
}

struct PlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    let bindDisplay: (PlaybackDisplay) -> Void
    var detachForPictureInPicture = false
    var videoGravity: AVLayerVideoGravity = .resizeAspect

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        // Disable AVKit's controls before player binding or gravity can load its view.
        controller.showsPlaybackControls = false
        controller.player = detachForPictureInPicture ? nil : player
        player.configureBackgroundTransport()
        controller.videoGravity = videoGravity
        bindDisplay(controller)
        #if os(tvOS)
        controller.view.isUserInteractionEnabled = false
        #endif
        controller.allowsPictureInPicturePlayback = false
        #if os(iOS)
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        #endif
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        let boundPlayer = detachForPictureInPicture ? nil : player
        if controller.player !== boundPlayer { controller.player = boundPlayer }
        if controller.videoGravity != videoGravity { controller.videoGravity = videoGravity }
    }
}
#elseif os(macOS)
struct AetherAVKitSurface: NSViewRepresentable {
    let player: AVPlayer?
    let bindDisplay: (PlaybackDisplay) -> Void
    var detachForPictureInPicture = false
    var videoGravity: AVLayerVideoGravity = .resizeAspect
    var onReady: @MainActor @Sendable (Bool) -> Void = { _ in }
    final class VideoView: NSView {
        let videoLayer = AVPlayerLayer()
        var observation: NSKeyValueObservation?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(videoLayer)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() { super.layout(); videoLayer.frame = bounds }
    }
    func makeNSView(context: Context) -> VideoView {
        let view = VideoView(frame: .zero)
        bindDisplay(view.videoLayer)
        view.videoLayer.player = detachForPictureInPicture ? nil : player
        view.videoLayer.videoGravity = videoGravity
        let callback = onReady
        view.observation = view.videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, change in
            let ready = change.newValue ?? false
            Task { @MainActor in callback(ready) }
        }
        return view
    }
    func updateNSView(_ view: VideoView, context: Context) {
        let boundPlayer = detachForPictureInPicture ? nil : player
        if view.videoLayer.player !== boundPlayer { view.videoLayer.player = boundPlayer }
        view.videoLayer.videoGravity = videoGravity
    }
}

// The playback window owns full screen and Lucent owns the controls.
typealias PlayerSurface = AetherAVKitSurface
#else
struct PlayerSurface: View {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resizeAspect
    var body: some View { VideoPlayer(player: player) }
}
#endif

// A decoded JPEG can still contain a nearly black, green-only player buffer.
// Sample only on capture or cache restore, never on the video rendering path.
enum ResumePicture {
    static func usable(_ image: CGImage?) -> CGImage? {
        guard let image, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let sample = CGContext(data: nil, width: 32, height: 18, bitsPerComponent: 8,
                                     bytesPerRow: 128, space: space,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue |
                                         CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = sample.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        sample.interpolationQuality = .medium
        sample.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 18))
        var greenOnly = 0
        for offset in stride(from: 0, to: 32 * 18 * 4, by: 4) {
            let other = max(Int(pixels[offset]), Int(pixels[offset + 2]))
            let green = Int(pixels[offset + 1])
            if other <= 5, green >= other + 4 { greenOnly += 1 }
        }
        return greenOnly * 100 >= 95 * 32 * 18 ? nil : image
    }
}

/// Explicit PiP for custom chrome. A companion layer shares the current AVPlayer
/// (no second decoder), following the host-owned approach used by Sodalite.
@MainActor
final class PlayerWindowController: NSObject, ObservableObject, @preconcurrency AVPictureInPictureControllerDelegate {
    @Published private(set) var possible = false
    @Published private(set) var active = false
    let sourceView = PlayerWindowSourceView()
    // The PiP capture layer can be ready before the visible renderer.
    weak var nativeDisplay: PlaybackDisplay?
    weak var aetherDisplay: PlaybackDisplay?

    func videoReady(_ player: AVPlayer, useAether: Bool) -> Bool {
        // PiP owns presentation while the inline renderer is detached.
        if active { return true }
        let display = useAether ? aetherDisplay : nativeDisplay
        return display?.player === player && display?.isReadyForDisplay == true
    }

    private var pip: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var transportObservation: NSKeyValueObservation?
    private var restoring = false
    var onTransport: ((Bool) -> Void)?
    var onClose: (() -> Void)?
    var onActiveChanged: ((Bool) -> Void)?
    var onFailure: ((String) -> Void)?

    func bind(_ player: AVPlayer?, gravity: AVLayerVideoGravity) {
        if sourceView.playerLayer.videoGravity != gravity { sourceView.playerLayer.videoGravity = gravity }
        guard sourceView.playerLayer.player !== player else { return }
        stop()
        sourceView.playerLayer.player = player
        #if os(tvOS)
        player?.configureBackgroundTransport()
        #else
        guard let player, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        #if os(iOS)
        player.configureBackgroundTransport()
        #endif
        let controller = AVPictureInPictureController(playerLayer: sourceView.playerLayer)
        controller?.delegate = self
        #if os(iOS)
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        #endif
        pip = controller
        possibleObservation = controller?.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, change in
            let possible = change.newValue ?? false
            Task { @MainActor [weak self] in self?.possible = possible }
        }
        transportObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self, self.active, self.sourceView.playerLayer.player === player else { return }
                let status = player.timeControlStatus
                // Waiting for data is not a user pause.
                if status == .playing { self.onTransport?(true) }
                else if status == .paused { self.onTransport?(false) }
            }
        }
        #endif
    }

    // Keep a sibling of the video layers mounted even while AVKit detaches
    // its item. Only the copied image survives, never a decoder surface.
    #if os(macOS)
    let resumeView: NSView = {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        return view
    }()
    #else
    let resumeView = UIImageView()
    #endif
    @Published private(set) var hasResumePicture = false

    func holdPicture(_ image: CGImage?) {
        guard image != nil || hasResumePicture else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        #if os(macOS)
        resumeView.layer?.contents = image
        resumeView.layer?.backgroundColor = image == nil ? nil : NSColor.black.cgColor
        #else
        resumeView.image = image.map { UIImage(cgImage: $0) }
        resumeView.backgroundColor = image == nil ? .clear : .black
        #endif
        CATransaction.commit()
        hasResumePicture = image != nil
    }

    func pausedImage(for player: AVPlayer) -> CGImage? {
        let layer = sourceView.playerLayer
        guard layer.player === player, let pixels = layer.displayedPixelBuffer() else { return nil }
        return stillImage(pixels)
    }

    // Read from the visible layer first. AVKit may have already stopped
    // presenting it by the time the app resigns active.
    func departureImage(for player: AVPlayer) async -> CGImage? {
        let layer = sourceView.playerLayer
        guard !active, layer.player === player, let item = player.currentItem else { return nil }

        // Like Aether's captureDisplayedFrame, attach a transient output only
        // for this read. Never hold a decoder buffer across suspension.
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()
        ])
        item.add(output)
        defer { item.remove(output) }
        for _ in 0..<30 {
            guard !Task.isCancelled, player.currentItem === item, !active else { return nil }
            let time = player.rate == 0 ? item.currentTime() : output.itemTime(forHostTime: CACurrentMediaTime())
            if time.isNumeric, let pixels = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                return stillImage(pixels)
            }
            do { try await Task.sleep(for: .milliseconds(8)) } catch { return nil }
        }
        return nil
    }

    private func stillImage(_ pixels: CVPixelBuffer) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pixels, options: [.toneMapHDRtoSDR: true])
        let scale = min(1, 1280 / max(1, image.extent.width))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        return ResumePicture.usable(context.createCGImage(small, from: small.extent.integral, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB)))
    }

    func start() {
        guard possible else { return }
        restoring = false
        pip?.startPictureInPicture()
    }
    func stop() {
        // Disconnect callbacks before stopping during engine/surface teardown.
        if active { onActiveChanged?(false) }
        pip?.delegate = nil
        pip?.stopPictureInPicture()
        pip = nil
        possibleObservation = nil
        transportObservation = nil
        possible = false
        active = false
    }
    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        active = true
        onActiveChanged?(true)
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error) {
        active = false
        onActiveChanged?(false)
        onFailure?("小窗启动失败：\(error.localizedDescription)")
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        restoring = true
        // The landscape player stays mounted while the app is in background.
        completionHandler(sourceView.window != nil)
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        active = false
        // Closing the window means pause; restoring fullscreen preserves transport.
        if !restoring { onClose?() }
        onActiveChanged?(false)
        restoring = false
    }
}

#if os(macOS)
final class PlayerWindowSourceView: NSView {
    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    init() { super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { nil }
}
struct PlayerWindowSurface: NSViewRepresentable {
    let controller: PlayerWindowController
    let player: AVPlayer?
    let gravity: AVLayerVideoGravity
    func makeNSView(context: Context) -> PlayerWindowSourceView {
        controller.bind(player, gravity: gravity); return controller.sourceView
    }
    func updateNSView(_ view: PlayerWindowSourceView, context: Context) { controller.bind(player, gravity: gravity) }
}
struct ResumePictureSurface: NSViewRepresentable {
    let controller: PlayerWindowController
    let mode: VideoScaleMode

    func makeNSView(context: Context) -> NSView { controller.resumeView }
    func updateNSView(_ view: NSView, context: Context) {
        view.layer?.contentsGravity = switch mode {
        case .fit: .resizeAspect
        case .fill: .resizeAspectFill
        case .stretch: .resize
        }
    }
}
#else
struct ResumePictureSurface: UIViewRepresentable {
    let controller: PlayerWindowController
    let mode: VideoScaleMode

    func makeUIView(context: Context) -> UIImageView {
        let view = controller.resumeView
        view.isUserInteractionEnabled = false
        view.clipsToBounds = true
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        view.contentMode = switch mode {
        case .fit: .scaleAspectFit
        case .fill: .scaleAspectFill
        case .stretch: .scaleToFill
        }
    }
}

final class PlayerWindowSourceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct PlayerWindowSurface: UIViewRepresentable {
    let controller: PlayerWindowController
    let player: AVPlayer?
    let gravity: AVLayerVideoGravity
    func makeUIView(context: Context) -> PlayerWindowSourceView {
        controller.bind(player, gravity: gravity)
        return controller.sourceView
    }
    func updateUIView(_ view: PlayerWindowSourceView, context: Context) {
        controller.bind(player, gravity: gravity)
    }
}
#endif
