import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Shared semantic styles. Video overlays intentionally stay dark; ordinary pages follow appearance.
enum LucentUI {
    static let aggregateLibrarySymbol = "rectangle.stack"
    static let unmatchedMediaSymbol = "questionmark.square"
    #if os(tvOS)
    static let libraryColumnCount = 6
    static let libraryOverviewColumnCount = 4
    static let detailPageInset = pageInset
    static let detailContentWidth: CGFloat = 1400
    static let detailHeroContentWidth: CGFloat = 960
    static let detailTitleWidth: CGFloat = 460
    static let detailTitleHeight: CGFloat = 170
    #elseif os(macOS)
    static let libraryColumnCount = 3
    static let libraryOverviewColumnCount = 2
    static let sourceContentWidth: CGFloat = 1100
    static let detailPageInset: CGFloat = 18
    static let detailContentWidth: CGFloat = .infinity
    static let detailHeroContentWidth: CGFloat = .infinity
    static let detailTitleWidth: CGFloat = 280
    static let detailTitleHeight: CGFloat = 96
    #else
    static let libraryColumnCount = 3
    static let libraryOverviewColumnCount = 2
    static let sourceContentWidth: CGFloat = 1100
    static let detailContentWidth: CGFloat = 780
    static let detailHeroContentWidth: CGFloat = 660
    static let detailTitleWidth: CGFloat = 250
    static let detailTitleHeight: CGFloat = 100
    #endif
    static var detailSectionTitleFont: Font {
        #if os(tvOS)
        .callout.weight(.semibold)
        #elseif os(macOS)
        .title3.weight(.semibold)
        #else
        .title3.bold()
        #endif
    }
    static func detailTitleSpacing(_ compact: CGFloat) -> CGFloat {
        #if os(tvOS)
        24
        #else
        compact
        #endif
    }

    static var detailCardSpacing: CGFloat {
        #if os(tvOS)
        40
        #else
        13
        #endif
    }
    static var detailCastImageWidth: CGFloat {
        #if os(tvOS)
        176
        #else
        88
        #endif
    }
    static var castCaptionSpacing: CGFloat {
        #if os(tvOS)
        NativeMediaCard.tvCaptionSpacing
        #else
        5
        #endif
    }

    static var detailCastImageHeight: CGFloat {
        detailCastImageWidth * 112 / 88
    }
    static var detailEpisodeImageWidth: CGFloat {
        #if os(tvOS)
        368
        #elseif os(macOS)
        232
        #else
        210
        #endif
    }
    static var detailEpisodeImageHeight: CGFloat {
        #if os(tvOS) || os(macOS)
        detailEpisodeImageWidth * 9 / 16
        #else
        122
        #endif
    }
    static var detailMetadataFont: Font {
        #if os(macOS)
        .callout
        #else
        .caption
        #endif
    }

    static var detailCastNameFont: Font {
        #if os(tvOS)
        .system(size: 27, weight: .semibold)
        #elseif os(macOS)
        .callout.weight(.semibold)
        #else
        .caption.weight(.semibold)
        #endif
    }
    static var detailCastRoleFont: Font {
        #if os(tvOS)
        .system(size: 23)
        #elseif os(macOS)
        .callout
        #else
        .caption2
        #endif
    }
    static var episodeCardSpacing: CGFloat {
        #if os(tvOS)
        54
        #else
        13
        #endif
    }
    @MainActor static var catalogPosterRequestWidth: Int {
        #if os(iOS)
        let screen = UIScreen.main
        let width: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 180 : 130
        return ArtworkSize.card(width, scale: screen.scale)
        #else
        return 500
        #endif
    }
    static var posterCaptionTitleFont: Font {
        #if os(macOS)
        .callout
        #else
        .footnote
        #endif
    }
    static let posterAspectRatio: CGFloat = 2.0 / 3.0
    #if os(tvOS)
    static let controlSize: CGFloat = 72
    static let fieldHeight: CGFloat = 80
    static let pageInset: CGFloat = 60
    static let cardRadius: CGFloat = 20
    static let sectionRadius: CGFloat = 28
    #else
    static let controlSize: CGFloat = 44
    static let fieldHeight: CGFloat = 52
    static let pageInset: CGFloat = 20
    static let cardRadius: CGFloat = 14
    static let sectionRadius: CGFloat = 22
    #endif
    static func detailSize(_ value: CGFloat) -> CGFloat {
        #if os(tvOS)
        value * 1.6
        #else
        value
        #endif
    }
    static var mediaInfoCardHeight: CGFloat? {
        #if os(tvOS)
        nil
        #else
        365
        #endif
    }
    static let switchTint = Color(red: 0.16, green: 0.72, blue: 0.39)
    static let selectionTint = Color.gray
    static let ratingTint = Color.yellow
    static var page: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #elseif os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color.clear
        #endif
    }
    static var serverCardGradient: LinearGradient {
        LinearGradient(colors: [Color(red: 0.30, green: 0.64, blue: 0.98).opacity(0.24), .clear],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func serverCardBorder(selected: Bool = false) -> LinearGradient {
        LinearGradient(colors: [
            Color(red: 0.30, green: 0.64, blue: 0.98).opacity(selected ? 0.48 : 0.32),
            Color.primary.opacity(selected ? 0.14 : 0.06)
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static var panel: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #elseif os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color.primary.opacity(0.08)
        #endif
    }
}

enum LucentSurfaceRole: Equatable { case standard, videoOverlay }
struct LucentGlass<Surface: InsettableShape>: ViewModifier {
    let shape: Surface
    var role: LucentSurfaceRole = .standard
    var interactive = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(role == .videoOverlay ? Color(white: 0.12) : LucentUI.panel, in: shape)
                .overlay(shape.strokeBorder(role == .videoOverlay ? Color.white.opacity(0.14) : Color.primary.opacity(0.12)))
        } else if #available(iOS 26, macOS 26, tvOS 26, *) {
            if role == .videoOverlay {
                content.glassEffect(.regular.tint(.black.opacity(0.42)).interactive(interactive), in: shape)
            } else { content.glassEffect(.regular.interactive(interactive), in: shape) }
        } else {
            if role == .videoOverlay {
                content.background(.regularMaterial, in: shape)
                    .overlay(shape.strokeBorder(.white.opacity(0.12)))
            } else { content.background(.regularMaterial, in: shape) }
        }
    }
}

struct LucentArtworkPlaceholder: View {
    var symbol = "film"
    var showsSymbol = true
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            LinearGradient(colors: scheme == .dark ? [Color(white: 0.12), Color(white: 0.18)] : [Color(white: 0.94), Color(white: 0.87)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            if showsSymbol {
                Image(systemName: symbol).font(.system(size: 28, weight: .ultraLight))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }.accessibilityHidden(true)
    }
}

struct LucentRatingBadge: View {
    let rating: Double
    var body: some View {
        if rating.isFinite && rating > 0 {
            Text(rating.formatted(.number.precision(.fractionLength(1))))
                .font(.caption2.weight(.semibold)).monospacedDigit()
                .foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 3)
                .background(.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel(Text("评分 \(rating.formatted(.number.precision(.fractionLength(1))))"))
        }
    }
}

struct LucentCountBadge: View {
    let count: Int
    var body: some View {
        if count > 0 {
            Text(String(count)).font(.caption.weight(.semibold)).monospacedDigit()
                .foregroundStyle(.white).padding(.horizontal, 6).frame(minHeight: 22)
                .background(Color(red: 0.02, green: 0.57, blue: 0.94), in: Capsule())
        }
    }
}

struct LucentDetailCastLayout<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: LucentUI.detailCardSpacing, content: content)
                #if os(tvOS)
                .padding(.vertical, 20)
                #endif
        }
        #if os(tvOS)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .scrollClipDisabled()
        .lucentDetailFocusRow()
        #endif
    }
}

extension View {
    @ViewBuilder func lucentDetailFocusRow() -> some View {
        #if os(tvOS)
        frame(maxWidth: .infinity, alignment: .leading).focusSection()
        #else
        self
        #endif
    }
}

struct LucentDetailCardFocus: ViewModifier {
    var scale: CGFloat = 1.08

    #if os(tvOS)
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif

    func body(content: Content) -> some View {
        #if os(tvOS)
        content
            .scaleEffect(focused ? scale : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: focused)
            .lucentReadableFocus()
            .focused($focused)
            .focusEffectDisabled()
            .zIndex(focused ? 1 : 0)
        #else
        content
        #endif
    }
}

struct LucentLoadingView: View {
    var title: String? = nil
    var body: some View {
        Group {
            if let title { ProgressView(LocalizedStringKey(title)) }
            else { ProgressView() }
        }.accessibilityLabel(Text(LocalizedStringKey(title ?? "正在加载")))
    }
}

struct LucentStateView: View {
    let title: String
    var symbol = "tray"
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        ContentUnavailableView {
            Label(LocalizedStringKey(title), systemImage: symbol)
        } description: {
            if let message { Text(LocalizedStringKey(message)) }
        } actions: {
            if let actionTitle, let action { Button(LocalizedStringKey(actionTitle), action: action).buttonStyle(.bordered) }
        }
    }
}

struct LucentSettingsPageStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.lucentScrollBackgroundHidden()
            #if !os(tvOS)
            .environment(\.defaultMinListRowHeight, LucentUI.controlSize)
            #endif
            .background(LucentUI.page)
            #if os(iOS)
            .listSectionSpacing(.compact)
            #endif
            #if !os(tvOS)
            .toggleStyle(SwitchToggleStyle(tint: LucentUI.switchTint))
            #endif
            #if os(tvOS)
            .font(.system(size: 29))
            #endif
            #if os(macOS)
            .formStyle(.grouped)
            #endif
    }
}

/// Settings selections use native menus, with a full-row menu label on tvOS.
struct LucentSettingsPicker<Selection: Hashable, Options: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Selection
    private let prefersInitialFocus: Bool
    private let value: Text
    @ViewBuilder let options: () -> Options

    init(_ title: LocalizedStringKey, selection: Binding<Selection>, value: Text, prefersInitialFocus: Bool = false, @ViewBuilder content: @escaping () -> Options) {
        self.title = title
        _selection = selection
        self.prefersInitialFocus = prefersInitialFocus
        self.value = value
        options = content
    }

    var body: some View {
        #if os(tvOS)
        Menu {
            Picker(title, selection: $selection, content: options)
                .pickerStyle(.inline)
        } label: {
            LucentSettingsRow(title: title, icon: nil, value: value)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonBorderShape(.capsule)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .tvFirstSetting(prefersInitialFocus)
        .accessibilityLabel(Text(title))
        .accessibilityValue(value)
        #else
        Picker(title, selection: $selection, content: options)
            #if os(iOS)
            .tint(Color(uiColor: .secondaryLabel))
            #endif
        #endif
    }
}

#if os(tvOS)
private struct TVFirstSettingFocus: ViewModifier {
    @Environment(\.tvSettingsFocusScope) private var scope
    let preferred: Bool

    func body(content: Content) -> some View {
        if let scope, preferred {
            content.prefersDefaultFocus(in: scope)
        } else {
            content
        }
    }
}
#endif

extension View {
    @ViewBuilder func tvFirstSetting(_ preferred: Bool = true) -> some View {
        #if os(tvOS)
        modifier(TVFirstSettingFocus(preferred: preferred))
        #else
        self
        #endif
    }
}

extension View {
    @ViewBuilder func tvSettingHelp(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        #if os(tvOS)
        focusedValue(\.tvSettingsHelp, TVSettingsHelp(title: title, detail: detail))
        #else
        self
        #endif
    }
}

/// Keep the server's classification separate from the numeric community score.
struct ContentRatingBadge: View {
    let rating: String?

    var body: some View {
        if let label = rating?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty, !["unknown", "n/a", "null", "-"].contains(label.lowercased()) {
            Text(verbatim: label)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(.primary.opacity(0.72), lineWidth: 1)
                }
                .layoutPriority(1)
                .accessibilityLabel("内容分级 \(label)")
        }
    }
}

struct SourceEmptyHint: View {
    let text: LocalizedStringKey
    let icon: String

    init(_ text: LocalizedStringKey, icon: String) {
        self.text = text
        self.icon = icon
    }

    var body: some View {
        Label(text, systemImage: icon)
            .font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 10)
    }
}

enum SourceCardLayout {
    #if os(tvOS)
    static let scale: CGFloat = 2.35
    #else
    static let scale: CGFloat = 1
    #endif

    static var inset: CGFloat { 13 * scale }
    static var spacing: CGFloat { 14 * scale }
    static var height: CGFloat { 108 * scale }
    static var radius: CGFloat { 22 * scale }
    static var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 162 * scale, maximum: 188 * scale), spacing: spacing)]
    }
}

struct SourceCardStatistics: View {
    let counts: (movies: Int, series: Int)?

    #if os(iOS)
    private struct StatisticLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 3) {
                configuration.icon
                configuration.title
            }
        }
    }
    #endif

    var body: some View {
        #if os(iOS)
        let spacing: CGFloat = 14
        #else
        let spacing = 10 * SourceCardLayout.scale
        #endif
        HStack(spacing: spacing) {
            Label(counts.map { String($0.movies) } ?? "—", systemImage: "film")
                .accessibilityLabel(Text("电影"))
                .accessibilityValue(Text(counts.map { String($0.movies) } ?? "—"))
            Label(counts.map { String($0.series) } ?? "—", systemImage: "play.rectangle")
                .accessibilityLabel(Text("剧集"))
                .accessibilityValue(Text(counts.map { String($0.series) } ?? "—"))
        }
        #if os(iOS)
        .labelStyle(StatisticLabelStyle())
        .font(.footnote.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        #endif
    }
}

struct ServerSourceCard: View {
    enum Connection {
        case unknown, checking, connected, unavailable

        var label: LocalizedStringKey {
            switch self {
            case .unknown: "尚未检测"
            case .checking: "正在连接"
            case .connected: "已连接"
            case .unavailable: "连接异常"
            }
        }

        var color: Color {
            switch self {
            case .connected: .green
            case .unavailable: .orange
            case .unknown, .checking: .gray
            }
        }
    }

    let name: String
    let asset: String?
    let accent: Color
    let connection: Connection
    let counts: (movies: Int, series: Int)?
    let username: String?
    #if os(iOS)
    var lastVisit: Date? = nil

    @ViewBuilder private var visitLabel: some View {
        if let lastVisit {
            TimelineView(.everyMinute) { context in
                if context.date.timeIntervalSince(lastVisit) < 60 {
                    Text("刚刚")
                } else {
                    Text(lastVisit, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                }
            }
            .accessibilityLabel("上次访问")
            .accessibilityValue(Text(lastVisit, style: .relative))
        } else {
            Text("暂无记录")
        }
    }
    #endif
    let action: () -> Void

    var body: some View {
        let scale = SourceCardLayout.scale
        let cornerRadius = SourceCardLayout.radius
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6 * scale) {
                HStack(alignment: .top, spacing: 6 * scale) {
                    #if os(iOS)
                    Text(name).font(.headline).lineLimit(1)
                    #else
                    Text(name).font(.system(size: 15 * scale, weight: .semibold)).lineLimit(1)
                    #endif
                    Group {
                        if connection == .checking {
                            ProgressView().controlSize(.small)
                        } else {
                            #if os(iOS)
                            Circle().fill(connection.color).frame(width: 7, height: 7)
                            #else
                            Circle().fill(connection.color).frame(width: 6 * scale, height: 6 * scale)
                            #endif
                        }
                    }
                    .padding(.top, 4 * scale)
                    .accessibilityLabel(Text(connection.label))

                    Spacer(minLength: 2 * scale)
                    if let asset {
                        Image(asset).resizable().scaledToFit().frame(width: 32 * scale, height: 32 * scale)
                            .accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 6 * scale)
                SourceCardStatistics(counts: counts)
                #if os(iOS)
                HStack(spacing: 4) {
                    Text(username.flatMap { $0.isEmpty ? nil : $0 } ?? "—")
                    Spacer(minLength: 0)
                    visitLabel.layoutPriority(1)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                #else
                Text(username.flatMap { $0.isEmpty ? nil : $0 } ?? "—")
                    .lineLimit(1)
                #endif
            }
            .font(.system(size: 11 * scale))
            .padding(SourceCardLayout.inset)
            #if os(tvOS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: SourceCardLayout.height)
            #else
            .frame(maxWidth: .infinity, minHeight: SourceCardLayout.height, alignment: .leading)
            #endif
            .background {
                LucentUI.panel
                    .overlay {
                        LinearGradient(colors: [.clear, accent.opacity(0.17)],
                                       startPoint: .bottomLeading, endPoint: .topTrailing)
                    }
                    .clipShape(shape)
            }
            .contentShape(shape)
            #if os(tvOS)
            .contentShape(.hoverEffect, shape)
            .hoverEffect(.highlight)
            #endif
        }
        #if os(tvOS)
        .buttonStyle(.borderless)
        .buttonBorderShape(.roundedRectangle(radius: cornerRadius))
        #else
        .buttonStyle(.plain)
        #endif
        #if !os(macOS)
        .contentShape(.contextMenuPreview, shape)
        #endif
        .accessibilityHint("打开此服务器首页")
    }
}

struct LucentSettingsRow: View {
    let title: LocalizedStringKey
    let icon: String?
    var value: Text? = nil
    var body: some View {
        HStack(spacing: 14) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: LucentUI.controlSize == 72 ? 28 : 17, weight: .medium))
                    #if os(iOS)
                    .imageScale(.large)
                    #endif
                    .frame(width: LucentUI.controlSize == 72 ? 36 : 24, height: value == nil && LucentUI.controlSize == 72 ? 36 : 24)
                    .accessibilityHidden(true)
            }
            Text(title).font(.body)
            Spacer(minLength: 6)
            if let value {
                value.font(.body)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
        }.padding(.vertical, value == nil ? 4 : 0).contentShape(Rectangle())
    }
}

struct LucentFormField<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    @ViewBuilder var body: some View {
        #if os(tvOS)
        LabeledContent(LocalizedStringKey(title)) { content }
        #else
        VStack(alignment: .leading, spacing: 9) {
            Text(LocalizedStringKey(title)).font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary).padding(.leading, 15)
            content.padding(.horizontal, 18).frame(minHeight: LucentUI.fieldHeight)
                .background(LucentUI.panel, in: Capsule())
        }
        #endif
    }
}

func lucentFieldPrompt(_ name: String, required: Bool) -> Text {
    Text(verbatim: String.lucentFormat(required ? "%@(必填)" : "%@(选填)", name.lucentLocalized))
        .foregroundStyle(.secondary)
}

#if os(macOS)
struct MacPasswordField: View {
    @Binding var text: String
    @Binding var visible: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text("密码")
            if text.isEmpty {
                lucentFieldPrompt("密码", required: false)
                    .fixedSize()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            LucentPasswordInput(text: $text, visible: $visible)
        }
    }
}
#endif

struct LucentPasswordInput: View {
    @Binding var text: String
    @Binding var visible: Bool
    var body: some View {
        HStack(spacing: 8) {
            Group {
                #if os(macOS)
                if visible {
                    TextField("密码", text: $text)
                } else {
                    SecureField("密码", text: $text)
                }
                #else
                if visible {
                    TextField("密码", text: $text, prompt: lucentFieldPrompt("密码", required: false))
                } else {
                    SecureField("密码", text: $text, prompt: lucentFieldPrompt("密码", required: false))
                }
                #endif
            }
            .labelsHidden()
            .textContentType(.password)
            .lucentTextInput()
            .autocorrectionDisabled()
            #if os(macOS)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
            #endif
            Button { visible.toggle() } label: {
                Image(systemName: visible ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
                    #if os(macOS)
                    .frame(width: 24, height: 24)
                    #else
                    .frame(minWidth: LucentUI.controlSize, minHeight: LucentUI.controlSize)
                    #endif
            }
            .buttonStyle(.plain)
            .accessibilityLabel(visible ? "隐藏密码" : "显示密码")
        }
    }
}

struct LucentToolbarButton: View {
    let symbol: String
    let label: String
    var role: LucentSurfaceRole = .standard
    let action: () -> Void
    @ViewBuilder var body: some View {
        if #available(iOS 26, macOS 26, tvOS 26, *) {
            Button(action: action) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.regular)
            .buttonSizing(.flexible)
            .frame(width: LucentUI.controlSize, height: LucentUI.controlSize)
            .accessibilityLabel(LocalizedStringKey(label))
        } else {
            Button(action: action) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                    .frame(width: LucentUI.controlSize, height: LucentUI.controlSize)
                    .modifier(LucentGlass(shape: Circle(), role: role, interactive: true))
            }.buttonStyle(.plain).accessibilityLabel(LocalizedStringKey(label))
        }
    }
}

struct LucentSheetToolbar: ToolbarContent {
    let close: () -> Void
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("关闭", systemImage: "xmark", action: close)
        }
        ToolbarItem(placement: .confirmationAction) {
            if let actionTitle, let action { Button(LocalizedStringKey(actionTitle), action: action) }
        }
    }
}

struct LucentSynopsisSheet: View {
    let title: String
    let text: String
    let close: () -> Void
    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text).font(.body).lineSpacing(6).lucentSelectableText()
                    .frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }.lucentPageTitle(title).lucentNavigationTitleStyle()
                .toolbar { LucentSheetToolbar(close: close, actionTitle: "复制") { LucentClipboard.copy(text) } }
        }.modifier(LucentSheetStyle(role: .reader))
    }
}

struct LucentSkeleton: View {
    var radius: CGFloat = 12
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(LinearGradient(colors: scheme == .dark
                ? [.white.opacity(0.07), .white.opacity(0.14), .white.opacity(0.07)]
                : [.black.opacity(0.04), .black.opacity(0.08), .black.opacity(0.04)],
                startPoint: .topLeading, endPoint: .bottomTrailing)).accessibilityHidden(true)
    }
}

struct HomeContinuingCaption: View {
    let item: MediaCard
    var cachedYear: String? = nil
    var titleFont: Font = LucentUI.posterCaptionTitleFont

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            LucentPosterCaption(title: item.seriesName ?? item.name, lines: 1, titleFont: titleFont)
            if let subtitle = Self.subtitle(for: item, cachedYear: cachedYear) {
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    static func subtitle(for item: MediaCard, cachedYear: String?) -> String? {
        guard let season = item.season, let episode = item.episode, episode > 0 else {
            return item.yearText ?? cachedYear
        }
        let label = season == 0 ? MediaIdentity.specialEpisodeTitle(episode) : "S\(season):E\(episode)"
        return item.kind == "Episode" && item.name != item.seriesName ? "\(label) - \(item.name)" : label
    }
}

struct LucentRemoteArtwork: View {
    let request: URLRequest?
    let cacheKey: String
    var maximumPixels = 600
    var symbol = "film"
    var fitsImage = false
    var fallbackArtwork: [URLRequest] = []
    var resumeArtworkKey: String? = nil
    var onImage: ((LucentPlatformImage) -> Void)? = nil
    @State private var image: LucentPlatformImage?
    @State private var loading = true
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if image == nil && loading && request != nil {
                    LucentSkeleton(radius: 0)
                } else {
                    LucentArtworkPlaceholder(symbol: symbol, showsSymbol: image == nil)
                }
                if let image {
                    Image(lucentImage: image).resizable().aspectRatio(contentMode: fitsImage ? .fit : .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                }
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }.clipped().accessibilityHidden(true)
            .onChange(of: image) { _, loaded in
                if let loaded { onImage?(loaded) }
            }
            .task(id: "\(cacheKey)|\(maximumPixels)|\(request?.url?.absoluteString ?? "")") {
                loading = true
                defer { if !Task.isCancelled { loading = false } }
                let displayKey = resumeArtworkKey == nil ? cacheKey : "checked|" + cacheKey
                image = ArtworkImageDecoder.cachedImage(key: displayKey, maximumPixelSize: maximumPixels)
                if image != nil { return }
                if let request {
                    image = await load(request, key: cacheKey, displayKey: displayKey)
                    guard !Task.isCancelled, image == nil else { return }
                }
                for alternative in fallbackArtwork where alternative.url != request?.url {
                    guard !Task.isCancelled else { return }
                    let key = cacheKey + "|fallback|" + (alternative.url?.path ?? "")
                    if let loaded = await load(alternative, key: key, displayKey: key) {
                        guard !Task.isCancelled else { return }
                        image = loaded
                        return
                    }
                }
                guard let request else { return }
                guard let resumeArtworkKey, let url = request.url,
                      var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      var query = components.queryItems,
                      let index = query.firstIndex(where: { $0.name == "maxWidth" }) else { return }
                let width = query[index].value == "960" ? 1280 : 960
                query[index].value = String(width)
                components.queryItems = query
                var alternate = request
                alternate.url = components.url
                let key = width == 960 ? resumeArtworkKey : "\(resumeArtworkKey)|w\(width)"
                let replacement = await load(alternate, key: key, displayKey: displayKey)
                guard !Task.isCancelled else { return }
                image = replacement
            }
    }

    private func load(_ request: URLRequest, key: String, displayKey: String) async -> LucentPlatformImage? {
        guard let url = request.url else { return nil }
        let data: Data?
        if url.isFileURL {
            data = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
        } else {
            data = try? await LocalMediaCache.shared.imageData(key: key) {
                let (data, response) = try await TMDBRoutes.shared.data(for: request)
                guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                return data
            }
        }
        guard let data, !Task.isCancelled else { return nil }
        return await ArtworkImageDecoder.image(data: data, key: displayKey, maximumPixelSize: maximumPixels,
                                               checkResumeArtwork: resumeArtworkKey != nil)
    }
}

extension Color {
    func lucentDetailSecondary(_ opacity: Double) -> Color {
        #if os(macOS)
        .secondary
        #else
        self.opacity(opacity)
        #endif
    }
}

extension View {
    func lucentDetailSectionHeading(_ foreground: Color) -> some View {
        #if os(macOS)
        font(LucentUI.detailSectionTitleFont).foregroundStyle(.primary)
        #else
        font(LucentUI.detailSectionTitleFont).foregroundStyle(foreground)
        #endif
    }
}

#if os(macOS)
extension View {
    func macDetailGlassCapsule() -> some View {
        modifier(LucentGlass(shape: Capsule()))
            .clipShape(Capsule())
            .contentShape(Capsule())
    }
}
#endif

extension HorizontalAlignment {
    private enum DetailPlayCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions[HorizontalAlignment.center]
        }
    }

    static let detailPlayCenter = HorizontalAlignment(DetailPlayCenter.self)
}

struct LucentResumeProgress {
    let position: Double
    let fraction: Double

    init?(position: Double, duration: Double?) {
        guard position > 0, position < Double(Int.max) else { return nil }
        self.position = position
        if let duration, duration.isFinite, duration > 0 {
            fraction = min(position / duration, 1)
        } else {
            fraction = 0
        }
    }

    var time: String {
        let time = Int(position)
        if time >= 3600 { return String(format: "%d:%02d:%02d", time / 3600, time / 60 % 60, time % 60) }
        return String(format: "%02d:%02d", time / 60, time % 60)
    }
}

extension View {
    func lucentResumeFill(_ fraction: Double, focused: Bool = false) -> some View {
        overlay {
            if fraction > 0 {
                GeometryReader { bounds in
                    let width = bounds.size.width * min(fraction, 1)
                    if focused {
                        // tvOS draws its focus lift outside the layout bounds. Use the
                        // rendered button alpha instead of a second, unscaled capsule.
                        let bleed = bounds.size.height
                        Rectangle()
                            .fill(.black.opacity(0.24))
                            .frame(width: width + bleed, height: bounds.size.height + 2 * bleed)
                            .offset(x: -bleed, y: -bleed)
                            .blendMode(.sourceAtop)
                    } else {
                        Rectangle()
                            .fill(.primary.opacity(0.20))
                            .frame(width: width)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .clipShape(Capsule())
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

struct LucentPlayButton: View {
    var resume: LucentResumeProgress?
    private var resumeTime: String? { resume?.time }
    var episodeLabel: String? = nil
    var startingTitle: String? = nil
    var progressFocused = false
    var enabled = true
    var isLoading = false
    let action: () -> Void
    private var maximumWidth: CGFloat {
        #if os(macOS)
        250
        #else
        LucentUI.controlSize == 72 ? 560 : 330
        #endif
    }

    private var minimumHeight: CGFloat {
        #if os(macOS)
        46
        #else
        LucentUI.controlSize == 72 ? 88 : 54
        #endif
    }

    private var titleFont: Font {
        #if os(tvOS)
        .system(size: 30, weight: .semibold)
        #elseif os(macOS)
        .system(size: 15, weight: .semibold)
        #else
        .headline
        #endif
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "play.fill")
                ZStack {
                    // Reserve the same two-line height while centering the visible label.
                    VStack(spacing: 2) {
                        Text("开始播放").font(titleFont)
                        Text(" ").font(.caption)
                    }
                    .hidden().accessibilityHidden(true)
                    VStack(spacing: 2) {
                        Text(LocalizedStringKey(resumeTime == nil ? "开始播放" : "继续播放")).font(titleFont)
                        Group {
                            if let episodeLabel {
                                Text(resumeTime.map { "\(episodeLabel) \($0)" } ?? episodeLabel)
                                    .font(.caption).monospacedDigit()
                            } else if let resumeTime {
                                Text("上次播放到：\(resumeTime)").font(.caption)
                            } else if let startingTitle, !startingTitle.isEmpty {
                                Text(startingTitle).font(.caption).lineLimit(1)
                            }
                        }
                        #if os(macOS)
                        .foregroundStyle(.secondary)
                        #endif
                    }
                }
            }
            #if os(macOS)
            .frame(maxWidth: maximumWidth, minHeight: minimumHeight)
            .macDetailGlassCapsule()
            #endif
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #else
        .lucentNativeGlassButton(expands: true)
        #endif
            .lucentResumeFill(resume?.fraction ?? 0, focused: progressFocused)
            #if os(tvOS)
            // Keep sourceAtop isolated from the poster behind the button.
            .compositingGroup()
            #endif
            // Export the button center before the tvOS focus row expands to full width.
            .alignmentGuide(.detailPlayCenter) { $0[HorizontalAlignment.center] }
            .frame(maxWidth: maximumWidth, minHeight: minimumHeight)
            .disabled(!enabled || isLoading)
            .opacity(isLoading ? 0 : enabled ? 1 : 0.45)
            .accessibilityHidden(isLoading)
            .overlay {
                if isLoading {
                    LucentSkeleton(radius: minimumHeight / 2)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
    }
}

struct LucentEditorToolbar: ToolbarContent {
    let actionTitle: String
    var busy = false
    var canSave = true
    let close: () -> Void
    let save: () -> Void
    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(action: close) { Image(systemName: "chevron.left") }.accessibilityLabel("返回").disabled(busy)
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(LocalizedStringKey(actionTitle), action: save).disabled(busy || !canSave)
        }
    }
}

struct LucentSheetStyle: ViewModifier {
    enum Role { case reader, editor }
    let role: Role
    func body(content: Content) -> some View {
        #if os(tvOS)
        content
        #else
        content.presentationDetents(role == .reader ? [.medium, .large] : [.large])
            .presentationDragIndicator(.visible)
        #endif
    }
}

/// Shared geometry for media-library and favorites poster cards.
struct LucentCatalogPosterLayout<Artwork: View, Caption: View>: View {
    var spacing: CGFloat = 9
    @ViewBuilder var artwork: () -> Artwork
    @ViewBuilder var caption: () -> Caption
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            artwork()
            caption()
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct LucentPosterCaption: View {
    let title: String
    var subtitle: String? = nil
    var lines = 2
    var reservesSpace = true
    var titleFont: Font = LucentUI.posterCaptionTitleFont
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(titleFont.weight(.medium)).foregroundStyle(.primary)
                .lineLimit(lines, reservesSpace: reservesSpace).frame(maxWidth: .infinity, alignment: .leading)
            if let subtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

extension View {
    /// Semantic shorthand for video controls and drawers, with one glass implementation.
    func lucentVideoGlass(radius: CGFloat = 100, interactive: Bool = false) -> some View {
        modifier(LucentGlass(shape: RoundedRectangle(cornerRadius: radius, style: .continuous),
                             role: .videoOverlay, interactive: interactive))
    }
}

/// Collection titles and actions are owned by the system navigation bar.
private struct LucentCollectionChrome<Trailing: View>: ViewModifier {
    let title: String
    let televisionMorePage: Bool
    let trailing: Trailing
    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        content.lucentPageTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(false)
            .toolbar(.visible, for: .navigationBar)
            .toolbarRole(.navigationStack)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { trailing } }
        #elseif os(tvOS)
        if televisionMorePage {
            content
                .tvPinnedPageAction { trailing }
                .ignoresSafeArea(.container, edges: [.top, .horizontal])
                .background { TVAmbientBackground() }
                .toolbar(.hidden, for: .navigationBar)
                .toolbar(.hidden, for: .tabBar)
        } else {
            content.lucentPageTitle(title)
                .toolbar { ToolbarItem(placement: .primaryAction) { trailing } }
        }
        #else
        content.lucentPageTitle(title)
            .toolbar { ToolbarItem(placement: .primaryAction) { trailing } }
        #endif
    }
}

extension View {
    func lucentCollectionChrome<Trailing: View>(title: String, televisionMorePage: Bool = false,
        @ViewBuilder trailing: () -> Trailing) -> some View {
        modifier(LucentCollectionChrome(title: title, televisionMorePage: televisionMorePage, trailing: trailing()))
    }
}

/// Elapsed / total for both local and server-backed continue-watching cards.
struct LucentPlaybackTimeCaption: View {
    let position: Double
    let duration: Double?
    var onArtwork = false
    private var total: Double? { duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
    private var elapsed: String { clock(min(max(0, position.isFinite ? position : 0), total ?? .greatestFiniteMagnitude)) }
    var body: some View {
        Group {
            if let total { Text("\(elapsed) / \(clock(total))") }
            else { Text("已播放 \(elapsed)") }
        }
        .font(.caption2).monospacedDigit()
        .foregroundStyle(onArtwork ? Color.white : Color.secondary).lineLimit(1)
    }
    private func clock(_ value: Double) -> String {
        let seconds = Int(min(max(0, value), Double(Int.max / 2)))
        if seconds >= 3600 { return "\(seconds / 3600):" + String(format: "%02d:%02d", seconds / 60 % 60, seconds % 60) }
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}

struct LucentPlaybackProgressOverlay: View {
    let position: Double
    let duration: Double?
    var progress: Double? = nil
    var compact = false
    private var fraction: Double {
        if let progress, progress.isFinite { return min(1, max(0, progress)) }
        guard let duration, duration.isFinite, duration > 0, position.isFinite else { return 0 }
        return min(1, max(0, position / duration))
    }
    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            LucentPlaybackTimeCaption(position: position, duration: duration, onArtwork: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
            if compact {
                GeometryReader { geometry in
                    Capsule().fill(.white.opacity(0.32))
                        .overlay(alignment: .leading) {
                            Capsule().fill(.white)
                                .frame(width: geometry.size.width * fraction)
                        }
                }
                .frame(height: 3)
                .accessibilityHidden(true)
            } else {
                ProgressView(value: fraction).tint(.white)
            }
        }
        .padding(compact ? 8 : 10)
        .background(LinearGradient(colors: [.clear, .black.opacity(compact ? 0.58 : 0.65)], startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }
}

struct LucentCircularMenu<Content: View>: View {
    var role: LucentSurfaceRole = .standard
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var body: some View {
        if #available(iOS 26, macOS 26, tvOS 26, *) {
            nativeMenu
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.regular)
                .frame(width: LucentUI.controlSize, height: LucentUI.controlSize)
            } else {
            nativeMenu
                .buttonStyle(.plain)
                .frame(width: LucentUI.controlSize, height: LucentUI.controlSize)
                .modifier(LucentGlass(shape: Circle(), role: role))
        }
    }
    private var nativeMenu: some View {
        Menu(content: content) {
            Image(systemName: "ellipsis")
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 22, height: 22)
        }
        #if os(macOS)
        .menuIndicator(.hidden)
        #endif
        .accessibilityLabel("更多")
    }
}

/// Metadata updates stay within the visible card rather than invalidating the enclosing homepage.
struct LucentCatalogCaption: View {
    let title: String
    let yearText: String?
    var body: some View {
        LucentPosterCaption(title: title, subtitle: yearText ?? " ", lines: 1)
    }
}

enum DetailPosterPalette {
    static func lightColor(from image: LucentPlatformImage) -> Color {
        colors(from: image, darkFallback: .black).light
    }

    static func colors(from image: LucentPlatformImage, darkFallback: Color) -> (dark: Color, light: Color) {
        let fallback = (dark: darkFallback, light: Color(red: 0.94, green: 0.95, blue: 0.96))
        #if os(macOS)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return fallback }
        #else
        guard let cgImage = image.cgImage else { return fallback }
        #endif
        let width = 24, height = 24
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return fallback
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var bins = [Double](repeating: 0, count: 512)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[index]), g = Int(pixels[index + 1]), b = Int(pixels[index + 2])
            let high = max(r, g, b), low = min(r, g, b)
            guard high >= 28, low <= 225, pixels[index + 3] >= 128 else { continue }
            let bin = ((r >> 5) << 6) | ((g >> 5) << 3) | (b >> 5)
            bins[bin] += 0.2 + Double(high - low) / 255
        }
        guard let best = bins.indices.max(by: { bins[$0] < bins[$1] }), bins[best] > 0 else { return fallback }
        let values = [Double((best >> 6) & 7), Double((best >> 3) & 7), Double(best & 7)]
        let peak = max(values.max() ?? 0, 1)
        let light = values.map { (218 + $0 / peak * 24) / 255 }
        let dark = values.map { (8 + $0 / peak * 42) / 255 }
        return (Color(red: dark[0], green: dark[1], blue: dark[2]),
                Color(red: light[0], green: light[1], blue: light[2]))
    }
}

extension View {
    @ViewBuilder func lucentGlassScrollSurface() -> some View {
        if #available(iOS 26, macOS 26, tvOS 26, *) {
            self.scrollClipDisabled().scrollEdgeEffectHidden(true, for: .all)
        } else {
            self.scrollClipDisabled()
        }
    }
}

extension View {
    @ViewBuilder func lucentNativeGlassButton(circle: Bool = false, expands: Bool = false) -> some View {
        if #available(iOS 26, macOS 26, tvOS 26, *) {
            self.buttonStyle(.glass)
                .buttonBorderShape(circle ? .circle : .capsule)
                .controlSize(.small)
                .buttonSizing(expands ? .flexible : .fitted)
        } else if circle {
            self.buttonStyle(.plain).modifier(LucentGlass(shape: Circle(), interactive: true))
        } else {
            self.buttonStyle(.plain).modifier(LucentGlass(shape: Capsule(), interactive: true))
        }
    }
}

struct LucentArtworkSizing: ViewModifier {
    var stretches = false
    @ViewBuilder func body(content: Content) -> some View {
        if stretches { content } else { content.scaledToFill() }
    }
}

struct LucentSourceLabel: View {
    let title: String
    let asset: String?

    var body: some View {
        Label {
            Text(title)
        } icon: {
            if let asset {
                Image(asset).resizable().scaledToFit().frame(width: 20, height: 20)
            } else {
                Image(systemName: "rectangle.stack")
            }
        }
    }
}

#if os(macOS)
/// Shared layout for connection sheets with actions outside the scrolling form.
struct MacConnectionSheet<Fields: View, Action: View>: View {
    let title: LocalizedStringKey
    var cancelTitle: LocalizedStringKey = "取消"
    var cancelDisabled = false
    var height: CGFloat = 580
    let cancel: () -> Void
    @ViewBuilder let fields: () -> Fields
    @ViewBuilder let action: () -> Action

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 17)
            Divider()
            Form { fields() }
                .formStyle(.grouped)
                .frame(maxHeight: .infinity)
            Divider()
            HStack(spacing: 12) {
                Spacer()
                Button(cancelTitle, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(cancelDisabled)
                action().buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(width: 560, height: height)
        .fixedSize(horizontal: true, vertical: false)
    }
}
#endif

#if os(iOS)
extension View {
    @ViewBuilder func lucentSourceActionStyle() -> some View {
        let button = self.fontWeight(.semibold).tint(nil as Color?)
        if #available(iOS 26, *) {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}

struct EmptyAggregateHome: View {
    let addSource: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: LucentUI.aggregateLibrarySymbol)
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("暂无内容").font(.title3.weight(.semibold))
            Button("添加片源", action: addSource).lucentSourceActionStyle()
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LucentUI.page.ignoresSafeArea())
    }
}
#endif

#if os(macOS)
enum MacLibraryGrid {
    static let inset: CGFloat = 16

    static func columns(landscape: Bool) -> [GridItem] {
        [GridItem(.adaptive(minimum: landscape ? 190 : 128, maximum: landscape ? 258 : 174),
                  spacing: 18, alignment: .top)]
    }
}

extension EnvironmentValues {
    @Entry var usesMacWindowArtwork = false
}

struct MacWindowArtworkKey: PreferenceKey {
    static var defaultValue: NSImage? { nil }

    static func reduce(value: inout NSImage?, nextValue: () -> NSImage?) {
        if let next = nextValue() { value = next }
    }
}

struct MacSoftenedArtwork: View {
    @Environment(\.colorScheme) private var colorScheme
    let image: NSImage

    var body: some View {
        GeometryReader { geometry in
            Image(lucentImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: geometry.size.width + 160, height: geometry.size.height + 160)
                .clipped()
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .clipped()
        .overlay(LucentUI.page.opacity(colorScheme == .dark ? 0.67 : 0.48))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct MacDetailArtworkBackground: View {
    @Environment(\.usesMacWindowArtwork) private var usesWindowArtwork
    let image: LucentPlatformImage?

    var body: some View {
        if usesWindowArtwork {
            Color.clear.preference(key: MacWindowArtworkKey.self, value: image)
        } else {
            MacArtworkCanvas(image: image)
        }
    }
}

// Size and crop the blurred image once, independently of the split view columns.
struct MacArtworkCanvas: View {
    let image: LucentPlatformImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var softenedArtwork: NSImage?

    var body: some View {
        ZStack {
            LucentUI.page
            if let softenedArtwork {
                MacSoftenedArtwork(image: softenedArtwork)
                    .id(ObjectIdentifier(softenedArtwork))
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: image.map(ObjectIdentifier.init)) {
            guard let image else { softenedArtwork = nil; return }
            guard let softened = await ArtworkImageDecoder.softenedImage(image),
                  !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                softenedArtwork = softened
            }
        }
    }
}

struct MacMediaDetailHero<Title: View, Actions: View>: View {
    let summary: String
    let information: String
    let genres: [String]
    let officialRating: String?
    let rating: Double?
    let ink: Color
    let showSynopsis: () -> Void
    @ViewBuilder let title: () -> Title
    @ViewBuilder let actions: () -> Actions

    private let actionWidth: CGFloat = 260

    var body: some View {
        VStack(alignment: .detailPlayCenter, spacing: 12) {
            title()
                .frame(maxWidth: actionWidth)
            HStack(alignment: .bottom, spacing: 24) {
                actions().frame(width: actionWidth)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 9) {
                        if let rating, rating > 0 {
                            Label {
                                Text(rating.formatted(.number.precision(.fractionLength(1))))
                            } icon: { Image(systemName: "star.fill").foregroundStyle(.orange) }
                        }
                        if !genres.isEmpty { Text(genres.prefix(3).joined(separator: " · ")) }
                        ContentRatingBadge(rating: officialRating)
                    }.font(.callout.weight(.semibold))
                    if !information.isEmpty {
                        Text(information).font(.callout)
                    }
                    if !summary.isEmpty {
                        Button(action: showSynopsis) {
                            Text(summary).font(.callout).lineLimit(3)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("查看完整简介")
                    }
                }
                .foregroundStyle(ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, LucentUI.detailPageInset)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif

/// On Apple TV, the focused setting presents its explanation beside the form.
struct TVSettingsFormFooter: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        #if os(tvOS)
        EmptyView()
        #else
        Text(text)
        #endif
    }
}
