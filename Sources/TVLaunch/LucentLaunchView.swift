#if os(tvOS)
import SwiftUI

struct LucentLaunchConfiguration {
    var duration: TimeInterval = 3.5
    var reducedDuration: TimeInterval = 0.8
    var widthFraction: CGFloat = 0.20
    var waveAmplitude: Double = 0.20
    var wavePeriod: TimeInterval = 0.76
    var background = Color("LucentLaunchBackground")
    var sweepColors: [Color] = [
        Color(red: 0.50, green: 0.74, blue: 1),
        Color(red: 0.45, green: 1, blue: 0.87)
    ]

    // All cues use reference seconds. Changing duration scales the complete sequence.
    let activation = 0.6
    let rhythm = 1.2
    let sweep = 2.0
    let lockup = 2.7
    let dissolve = 3.2
    let end = 3.5
}

struct LucentLaunchView: View {
    var configuration = LucentLaunchConfiguration()
    let finish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var launchFocus
    @State private var fading = false

    var body: some View {
        let duration = reduceMotion ? configuration.reducedDuration : configuration.duration
        GeometryReader { geometry in
            let width = geometry.size.width * configuration.widthFraction
            ZStack {
                configuration.background
                    .focusable()
                    .focusEffectDisabled()
                    .prefersDefaultFocus(in: launchFocus)
                    .onExitCommand(perform: finish)
                    .accessibilityLabel("Lucent")
                LucentAnimatedLogo(configuration: configuration, reducedMotion: reduceMotion)
                    .frame(width: width, height: width * 472 / 660)
                    .accessibilityHidden(true)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .ignoresSafeArea()
        .focusScope(launchFocus)
        .opacity(fading ? 0 : 1)
        .task {
            // Animate only the overlay. The underlying TabView stays mounted throughout.
            let fade = reduceMotion ? 0.15 : duration * (configuration.end - configuration.dissolve) / configuration.end
            do {
                try await Task.sleep(for: .seconds(duration - fade))
                withAnimation(.easeInOut(duration: fade)) { fading = true }
                try await Task.sleep(for: .seconds(fade))
            } catch { return }
            finish()
        }
    }
}

struct LucentAnimatedLogo: View {
    let configuration: LucentLaunchConfiguration
    let reducedMotion: Bool
    @State private var running = false

    var body: some View {
        Color.clear
            .keyframeAnimator(initialValue: 0.0, trigger: running) { content, time in
                content.overlay {
                    LogoFrame(configuration: configuration, t: reducedMotion ? configuration.dissolve : time)
                }
            } keyframes: { _ in
                LinearKeyframe(configuration.end, duration: configuration.duration)
            }
            .onAppear { running = !reducedMotion }
    }
}

private struct LogoFrame: View {
    let configuration: LucentLaunchConfiguration
    let t: TimeInterval

    // The six PNGs share the original crop. Only vary height around each bar's own midpoint.
    private struct Layer {
        let image: String
        let centerY: CGFloat
        let onset: Double
        let phase: Double
    }

    private static let layers = [
        Layer(image: "LaunchLeft1", centerY: 236.5, onset: 0, phase: 0),
        Layer(image: "LaunchLeft2", centerY: 235.5, onset: 0.15, phase: 1.1),
        Layer(image: "LaunchLeft3", centerY: 234, onset: 0.30, phase: 2.2),
        Layer(image: "LaunchPlay", centerY: 236, onset: 0.60, phase: 0),
        Layer(image: "LaunchRight1", centerY: 238, onset: 0.88, phase: 2.7),
        Layer(image: "LaunchRight2", centerY: 236.5, onset: 1.00, phase: 0.5)
    ]

    private static let playScale = KeyframeTimeline(initialValue: 0.88) {
        SpringKeyframe(1.0, duration: 0.55, spring: .init(duration: 0.48, bounce: 0.22))
    }

    var body: some View {
        ZStack {
            ForEach(Self.layers, id: \.image) { layer in
                let age = t - layer.onset
                let isPlay = layer.image == "LaunchPlay"
                let scale = isPlay ? Self.playScale.value(time: max(0, age)) : wave(layer, at: t)
                Image(layer.image)
                    .resizable()
                    .interpolation(.high)
                    .scaleEffect(x: isPlay ? scale : 1, y: scale,
                                 anchor: UnitPoint(x: 0.5, y: layer.centerY / 472))
                    .opacity(smooth(age / 0.3))
            }
        }
        .overlay {
            if t > configuration.sweep && t < configuration.lockup {
                let progress = (t - configuration.sweep) / (configuration.lockup - configuration.sweep)
                LinearGradient(colors: [.clear] + configuration.sweepColors + [.clear],
                               startPoint: UnitPoint(x: progress * 1.4 - 0.4, y: 0.5),
                               endPoint: UnitPoint(x: progress * 1.4, y: 0.5))
                    .blendMode(.sourceAtop)
            }
        }
        .compositingGroup()
        .overlay(alignment: .bottom) {
            GeometryReader { proxy in
                let width = proxy.size.width
                Text(verbatim: "Lucent")
                    .font(.system(size: width * 0.15, weight: .medium))
                    .tracking(width * 0.016)
                    .foregroundStyle(.white)
                    .fixedSize()
                    .position(x: width / 2, y: proxy.size.height + width * 0.17)
                    .opacity(smooth((t - configuration.lockup) / (configuration.dissolve - configuration.lockup)))
            }
        }
    }

    private func wave(_ layer: Layer, at time: Double) -> Double {
        let stretch = smooth((time - layer.onset) / 0.36)
        let strength = smooth((time - layer.onset) / 0.55) * (1 - smooth((time - configuration.sweep) / 0.6))
        let phase = (time - configuration.rhythm) * 2 * .pi / configuration.wavePeriod - layer.phase
        return 0.18 + 0.82 * stretch + configuration.waveAmplitude * strength * sin(phase)
    }

    private func smooth(_ fraction: Double) -> Double {
        let x = min(1, max(0, fraction))
        return x * x * (3 - 2 * x)
    }
}

#Preview("Lucent tvOS") {
    @Previewable @State var visible = true
    Button("重新播放") { visible = true }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(visible)
        .overlay {
            if visible {
                LucentLaunchView { visible = false }
            }
        }
}
#endif
