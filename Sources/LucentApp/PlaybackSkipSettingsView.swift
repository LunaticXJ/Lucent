import SwiftUI

// Menu dismissal isn't a commit. Keep edits with the player until saved or discarded.
private extension MobileSkipRule.Mode {
    var drawerTitle: Text {
        switch self {
        case .automatic: Text("自动")
        case .prompt: Text("手动")
        case .off: Text("关闭")
        }
    }
}

struct SkipModePicker: View {
    let title: LocalizedStringKey
    @Binding var selection: MobileSkipRule.Mode

    var body: some View {
        LucentSettingsPicker(title, selection: $selection, value: selection.drawerTitle) {
            Text("自动").tag(MobileSkipRule.Mode.automatic)
            Text("手动").tag(MobileSkipRule.Mode.prompt)
            Text("关闭").tag(MobileSkipRule.Mode.off)
        }.pickerStyle(.menu)
    }
}

struct PlaybackSkipDraft: Equatable {
    var intro: Int?
    var credits: Int?
    var applyToSeason = false
}

struct PlaybackSkipSettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    let item: MediaItem
    let duration: Double
    let currentTime: () -> Double
    @Binding var profile: MobileSkipProfile
    @Binding var draft: PlaybackSkipDraft
    @Binding var invalidTimes: Bool
    let onSave: (Double?, Double?) -> Void

    var body: some View {
        let saved = library.resolvedSkipItem(item)
        let savedTail = saved.skipCreditsDuration ?? saved.skipCreditsStart.flatMap { duration > $0 ? duration - $0 : nil }
        let intro = draft.intro ?? wholeSeconds(saved.skipIntroEnd ?? 0)
        let credits = draft.credits ?? wholeSeconds(savedTail ?? 0)
        Menu {
            Group {
                SkipModePicker(title: "片头跳过方式", selection: $profile.intro.mode)
                SkipModePicker(title: "片尾跳过方式", selection: $profile.credits.mode)
                Divider()
                timeMenu("片头时长", value: intro, edit: $draft.intro)
                Button("标记当前为片头") {
                    draft.intro = wholeSeconds(currentTime())
                }
                timeMenu("片尾时长", value: credits, edit: $draft.credits)
                Button("标记当前为片尾") {
                    let remaining = duration - currentTime()
                    if remaining > 0 { draft.credits = wholeSeconds(remaining) }
                }.disabled(duration <= 0)
                Divider()
                if item.identity?.seriesName != nil {
                    Toggle("应用到整季", isOn: $draft.applyToSeason)
                }
                Button("清除手动标记", role: .destructive) {
                    draft.intro = 0
                    draft.credits = 0
                }
            }
            #if !os(macOS)
            .menuActionDismissBehavior(.disabled)
            #endif
            if draft != PlaybackSkipDraft() {
                Button("放弃修改") { draft = PlaybackSkipDraft() }
            }
            Button("保存") {
                let intro = draft.intro ?? wholeSeconds(saved.skipIntroEnd ?? 0)
                let credits = draft.credits ?? wholeSeconds(savedTail ?? 0)
                guard duration <= 0 || Double(intro) + Double(credits) < duration else {
                    invalidTimes = true
                    return
                }
                let start = intro > 0 ? Double(intro) : nil
                let tail = credits > 0 ? Double(credits) : nil
                library.updateSkipTimes(id: item.id, introEnd: start, creditsDuration: tail,
                                        applyToSeason: draft.applyToSeason)
                onSave(start, tail)
                draft = PlaybackSkipDraft()
            }
        } label: {
            Text("片头片尾")

        }
    }

    private func timeMenu(_ title: LocalizedStringKey, value: Int, edit: Binding<Int?>) -> some View {
        let minutes = value / 60
        let seconds = value % 60
        let maximum = max(minutes, duration > 0 ? wholeSeconds(duration) / 60 : 60)
        return Menu {
            Picker("分钟", selection: Binding(get: { (edit.wrappedValue ?? value) / 60 }, set: {
                edit.wrappedValue = $0 * 60 + (edit.wrappedValue ?? value) % 60
            })) {
                ForEach(0...maximum, id: \.self) { Text("\($0) 分").tag($0) }
            }.pickerStyle(.menu)
            Picker("秒", selection: Binding(get: { (edit.wrappedValue ?? value) % 60 }, set: {
                edit.wrappedValue = (edit.wrappedValue ?? value) / 60 * 60 + $0
            })) {
                ForEach(0..<60, id: \.self) { Text("\($0) 秒").tag($0) }
            }.pickerStyle(.menu)
        } label: {
            Text(title)
            Text("\(minutes) 分 \(seconds) 秒")
        }
    }

    private func wholeSeconds(_ value: Double) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        return Int(value.rounded())
    }
}

#if os(tvOS)
private enum TVDrawerMetrics {
    static let outerMargin: CGFloat = 26
    static let rowInset: CGFloat = 34
    // The native segmented picker reserves a focus margin inside each List row.
    static let segmentInset: CGFloat = 30
    static let height: CGFloat = 56
    static let inset: CGFloat = 22
    static let spacing: CGFloat = 8
    static let font = Font.caption
    static let symbolWidth: CGFloat = 32
    static let valueWidth: CGFloat = 112
}

private struct TVDrawerLabel: View {
    let title: LocalizedStringKey
    let value: Text
    var symbol: String? = "chevron.up.chevron.down"

    var body: some View {
        HStack(spacing: TVDrawerMetrics.spacing) {
            Text(title)
            Spacer(minLength: 8)
            value.monospacedDigit()
            if let symbol {
                Image(systemName: symbol).imageScale(.small).frame(width: TVDrawerMetrics.symbolWidth)
            }
        }
    }
}

private struct TVDrawerSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                Spacer()
                Text(configuration.isOn ? "打开" : "关闭")
            }
        }
        .accessibilityValue(configuration.isOn ? Text("打开") : Text("关闭"))
    }
}

// List may recycle the presenting row before Menu is pressed. Keep the
// open selection with the drawer, independent of the currently visible cells.
@Observable final class TVDrawerNavigation {
    var expanded: UUID?
}

// Keep choices in the same List so the system supplies full-width row focus.
private struct TVDrawerChoices<Label: View, Options: View>: View {
    @ViewBuilder let options: (@escaping () -> Void) -> Options
    @ViewBuilder let label: () -> Label
    @Environment(TVDrawerNavigation.self) private var navigation
    @State private var rowID = UUID()
    private var expanded: Bool { navigation.expanded == rowID }
    @FocusState private var focused: Bool

    private func collapse() {
        focused = true
        withAnimation(.smooth(duration: 0.2)) { navigation.expanded = nil }
    }

    var body: some View {
        Button {
            if expanded { collapse() }
            else { withAnimation(.smooth(duration: 0.2)) { navigation.expanded = rowID } }
        } label: { label() }
        .focused($focused)
        .onChange(of: expanded) { wasOpen, isOpen in
            if wasOpen && !isOpen && navigation.expanded == nil { focused = true }
        }
        if expanded {
            options({ collapse() })
                .padding(.leading, TVDrawerMetrics.inset)
        }
    }
}

private struct TVDrawerPicker<Selection: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Selection
    let choices: [(LocalizedStringKey, Selection)]

    init(_ title: LocalizedStringKey, selection: Binding<Selection>, choices: [(LocalizedStringKey, Selection)]) {
        self.title = title
        _selection = selection
        self.choices = choices
    }

    var body: some View {
        let current = choices.first { $0.1 == selection }
        TVDrawerChoices { collapse in
            ForEach(choices, id: \.1) { name, option in
                Button { selection = option; collapse() } label: {
                    if selection == option { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }
            }
        } label: {
            TVDrawerLabel(title: title, value: Text(current?.0 ?? ""))
        }
    }
}

// List owns directional focus moves. Listen for physical left/right taps
// only while this row owns focus, leaving up/down and Select to the list.
private struct TVRowArrows: UIViewRepresentable {
    let change: (Int) -> Void
    func makeUIView(context: Context) -> Receiver { Receiver() }
    func updateUIView(_ view: Receiver, context: Context) { view.change = change }
    static func dismantleUIView(_ view: Receiver, coordinator: ()) { view.detach() }

    final class Receiver: UIView {
        var change: ((Int) -> Void)?
        private lazy var left = tap(.leftArrow)
        private lazy var right = tap(.rightArrow)

        private func tap(_ type: UIPress.PressType) -> UITapGestureRecognizer {
            let gesture = UITapGestureRecognizer(target: self, action: #selector(pressed(_:)))
            gesture.allowedPressTypes = [NSNumber(value: type.rawValue)]
            gesture.allowedTouchTypes = []
            return gesture
        }

        @objc private func pressed(_ gesture: UITapGestureRecognizer) {
            change?(gesture === left ? -1 : 1)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            window?.addGestureRecognizer(left)
            window?.addGestureRecognizer(right)
        }

        func detach() {
            left.view?.removeGestureRecognizer(left)
            right.view?.removeGestureRecognizer(right)
        }
    }
}

private struct TVAdjustmentInput: ViewModifier {
    @FocusState private var focused: Bool
    let increase: () -> Void
    let decrease: () -> Void

    func body(content: Content) -> some View {
        content.focused($focused)
            .background {
                if focused {
                    TVRowArrows { direction in
                        guard focused else { return }
                        if direction < 0 { decrease() } else { increase() }
                    }.frame(width: 0, height: 0)
                }
            }
    }
}

struct TVPlayerAdjustment: View {
    let title: LocalizedStringKey
    let value: Text
    let increase: () -> Void
    let decrease: () -> Void
    let reset: () -> Void

    var body: some View {
        Button(action: reset) {
            HStack(spacing: TVDrawerMetrics.spacing) {
                Text(title)
                Spacer(minLength: 8)
                Image(systemName: "minus").frame(width: TVDrawerMetrics.symbolWidth)
                value.monospacedDigit().frame(width: TVDrawerMetrics.valueWidth)
                Image(systemName: "plus").frame(width: TVDrawerMetrics.symbolWidth)
            }
        }
        .accessibilityHint("左右调整，按确认重置")
        .modifier(TVAdjustmentInput(increase: increase, decrease: decrease))
        .accessibilityAdjustableAction { direction in
            if direction == .increment { increase() } else { decrease() }
        }
    }
}
#else
struct PlayerValueStepper<Value: Strideable>: View where Value.Stride: SignedNumeric {
    let title: LocalizedStringKey
    @Binding var value: Value
    let range: ClosedRange<Value>
    let step: Value.Stride

    var body: some View {
        #if os(macOS)
        HStack(spacing: 0) {
            Button {
                value = max(range.lowerBound, value.advanced(by: -step))
            } label: {
                Image(systemName: "minus").frame(width: 28, height: 24)
            }
            .disabled(value <= range.lowerBound)
            .accessibilityLabel("减少")
            Divider().frame(height: 14)
            Button {
                value = min(range.upperBound, value.advanced(by: step))
            } label: {
                Image(systemName: "plus").frame(width: 28, height: 24)
            }
            .disabled(value >= range.upperBound)
            .accessibilityLabel("增加")
        }
        .buttonStyle(.plain)
        .background(.quaternary, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
        #else
        Stepper(title, value: $value, in: range, step: step).labelsHidden().fixedSize()
        #endif
    }
}
#endif

extension View {
    @ViewBuilder func playerDrawerFont(_ fallback: Font) -> some View {
        #if os(macOS)
        font(.system(size: NSFont.menuFont(ofSize: 0).pointSize))
        #else
        font(fallback)
        #endif
    }

    @ViewBuilder func playerDrawerHeading() -> some View {
        #if os(tvOS)
        font(TVDrawerMetrics.font.weight(.semibold)).accessibilityAddTraits(.isHeader)
        #else
        playerDrawerFont(.headline).fontWeight(.semibold)
        #endif
    }
}

#if os(tvOS)
private struct DrawerFirstRowFocus: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct DrawerInitialFocus: ViewModifier {
    @FocusState private var selected: Bool

    func body(content: Content) -> some View {
        content.focused($selected)
            .preference(key: DrawerFirstRowFocus.self, value: selected)
            .task {
                // Let the presenting Menu finish restoring its previous focus.
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                if !selected { selected = true }
            }
    }
}
#endif

extension View {
    @ViewBuilder func drawerInitialFocus(_ preferred: Bool = true) -> some View {
        #if os(tvOS)
        if preferred { modifier(DrawerInitialFocus()) } else { self }
        #else
        self
        #endif
    }
}

extension View {
    @ViewBuilder func playerDrawerHeaderInsets() -> some View {
        #if os(tvOS)
        padding(.horizontal, TVDrawerMetrics.outerMargin + TVDrawerMetrics.rowInset)
            .frame(minHeight: 78)
        #else
        padding(.horizontal, 16).frame(minHeight: 52)
        #endif
    }

    @ViewBuilder func playerDrawerRowSize() -> some View {
        #if os(tvOS)
        frame(height: TVDrawerMetrics.height)
        #elseif os(macOS)
        frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        #else
        frame(minHeight: 48)
        #endif
    }
}

struct PlayerSettingRows<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        #if os(tvOS)
        ScrollViewReader { proxy in
            List {
                content()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: TVDrawerMetrics.rowInset, bottom: 0, trailing: TVDrawerMetrics.rowInset))
            }
            .listStyle(.plain)
            .contentMargins(.vertical, 0, for: .scrollContent)
            .defaultScrollAnchor(.top)
            // Keep the system focus expansion inside the drawer, then crop the
            // scroll surface before it reaches the fixed header or bottom edge.
            .padding(.horizontal, TVDrawerMetrics.outerMargin)
            .clipped()
            .padding(.vertical, 14)
            .font(TVDrawerMetrics.font)
            .toggleStyle(TVDrawerSwitch())
            .scrollIndicators(.hidden)
            .onPreferenceChange(DrawerFirstRowFocus.self) { focused in
                if focused { proxy.scrollTo("drawerTop", anchor: .top) }
            }
        }
        #else
        ScrollView {
            VStack(alignment: .leading, spacing: 14, content: content)
                #if os(macOS)
                .frame(maxWidth: .infinity, alignment: .leading)
                #endif
                .padding(14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        #endif
    }
}

struct PlayerSettingDivider: View {
    var body: some View {
        #if os(tvOS)
        EmptyView()
        #else
        Divider()
        #endif
    }
}

struct PlayerSettingGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        #if os(tvOS)
        Group(content: content)
        #else
        VStack(spacing: 0, content: content)
            #if os(macOS)
            .frame(maxWidth: .infinity, alignment: .leading)
            #endif
            .padding(.horizontal, 12)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 18))
        #endif
    }
}

private struct PlayerDrawerSectionTitle: View {
    let title: LocalizedStringKey
    var body: some View {
        #if os(tvOS)
        Text(title).font(TVDrawerMetrics.font).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
        #elseif os(macOS)
        Text(title).playerDrawerFont(.body).foregroundStyle(.secondary).padding(.leading, 10)
        #else
        Text(title).font(.footnote).foregroundStyle(.secondary).padding(.leading, 10)
        #endif
    }
}

#if os(iOS)
struct PlayerSettingsDrawer<Content: View>: View {
    let dismiss: () -> Void
    @ViewBuilder let content: (@escaping () -> Void) -> Content
    @State private var visible = false
    @State private var closing = false
    @State private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func close() {
        guard !closing else { return }
        closing = true
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.24)) {
            visible = false
        } completion: {
            dismiss()
        }
    }

    var body: some View {
        GeometryReader { geo in
            let width = min(380, max(0, geo.size.width - 24))
            ZStack(alignment: .trailing) {
                Color.black.opacity(visible ? 0.16 * max(0, 1 - drag / max(width, 1)) : 0)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)
                surface
                    .toggleStyle(SwitchToggleStyle(tint: LucentUI.switchTint))
                    .frame(width: width)
                    .padding(12)
                    .offset(x: visible ? drag : (reduceMotion ? 0 : width + 24 + geo.safeAreaInsets.trailing))
                    .opacity(reduceMotion && !visible ? 0 : 1)
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 14, coordinateSpace: .global)
                            .onChanged { value in
                                let d = value.translation
                                guard abs(d.width) > abs(d.height) * 1.4 || drag > 0 else { return }
                                drag = max(0, d.width)
                            }
                            .onEnded { value in
                                if drag > width * 0.35 || (drag > 24 && value.predictedEndTranslation.width > width * 0.55) {
                                    close()
                                } else {
                                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { drag = 0 }
                                }
                            }
                    )
            }
        }
        .onAppear {
            withAnimation(reduceMotion ? .easeIn(duration: 0.12) : .smooth(duration: 0.28)) { visible = true }
        }
        .allowsHitTesting(!closing)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
    }

    @ViewBuilder private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        if #available(iOS 26, *), !reduceTransparency {
            content(close).glassEffect(.regular, in: shape)
        } else {
            content(close).modifier(LucentGlass(shape: shape))
        }
    }
}

#else
#if os(macOS)
private struct MacDrawerSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 8)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(SwitchToggleStyle(tint: LucentUI.switchTint))
        }
    }
}
#endif

struct PlayerSettingsDrawer<Content: View>: View {
    let dismiss: () -> Void
    @ViewBuilder let content: (@escaping () -> Void) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .trailing) {
                Color.black.opacity(presented ? 0.16 : 0).ignoresSafeArea()
                    .contentShape(Rectangle()).onTapGesture(perform: dismiss)
                    .accessibilityHidden(true)
                if presented {
                    content(dismiss)
                        #if os(tvOS)
                        .frame(width: min(620, max(0, geometry.size.width - 120)))
                        .frame(maxHeight: max(0, geometry.size.height - 120))
                        .font(TVDrawerMetrics.font)
                        .lucentVideoGlass(radius: 22)
                        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.15)).allowsHitTesting(false) }
                        .padding(.trailing, PlayerControlStyle.outerInset)
                        .focusSection()
                        #else
                        #if os(macOS)
                        .frame(width: min(340, max(0, geometry.size.width - 32)))
                        .buttonStyle(.plain)
                        .controlSize(.regular)
                        .toggleStyle(MacDrawerSwitch())
                        .playerDrawerFont(.body)
                        #else
                        .frame(width: min(420, max(0, geometry.size.width - 24)))
                        .toggleStyle(SwitchToggleStyle(tint: LucentUI.switchTint))
                        #endif
                        .modifier(LucentGlass(shape: RoundedRectangle(cornerRadius: 30, style: .continuous)))
                        .padding(16)
                        #endif
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                }
            }
        }
        .onAppear { withAnimation(.smooth(duration: 0.22)) { presented = true } }
        #if os(macOS)
        .onExitCommand(perform: dismiss)
        #endif
        .accessibilityAddTraits(.isModal)
    }
}
#endif

#if !os(tvOS)
struct PlayerApplyButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("应用").playerDrawerFont(.subheadline)
        }
        .controlSize(.regular)
        .lucentNativeGlassButton()
    }
}
#endif

struct MobileSkipPanel: View {
    @ObservedObject var session: PlaybackSession
    let item: MediaItem
    let dismiss: () -> Void
    @State private var profile: MobileSkipProfile
    @State private var season = false
    @State private var manualEdits = Set<PlaybackSegment.Kind>()
    @State private var error: String?
    init(session: PlaybackSession, item: MediaItem, close: @escaping () -> Void) {
        self.session = session
        self.item = item
        self.dismiss = close
        var value = session.mobileSkip
        value.credits = value.credits.absolute(session.duration)
        _profile = State(initialValue: value)
    }

    var body: some View {
        PlayerSettingsDrawer(dismiss: dismiss) { close in
            content(close)
        }
        .onAppear {
            if profile.intro.manual { manualEdits.insert(.intro) }
            if profile.credits.manual { manualEdits.insert(.credits) }
            season = MobileSkipProfile.seasons.contains { $0.match.matches(item) }
                && UserDefaults.standard.data(forKey: "lucent.skip.item.\(item.id)") == nil
        }
        .onChange(of: session.duration > 0) { _, ready in
            if ready && session.mobileSkip.credits.fromEnd {
                profile.credits = session.mobileSkip.credits.absolute(session.duration)
            }
        }
        .onChange(of: profile) { _, _ in error = nil }
    }

    private func content(_ close: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("片头片尾").playerDrawerHeading()
                Spacer()
                #if !os(tvOS)
                PlayerApplyButton { save(close) }.disabled(session.duration <= 0)
                #endif
            }
            .playerDrawerHeaderInsets()
            Divider()
            if let error {
                Text(error).playerDrawerFont(.footnote).foregroundStyle(.red).padding(.horizontal).padding(.top, 6)
            }
            PlayerSettingRows {
                section("片头", kind: .intro, rule: $profile.intro)
                section("片尾", kind: .credits, rule: $profile.credits)
                if item.identity?.seriesName != nil {
                    Toggle("应用到整季", isOn: $season)
                        #if !os(tvOS)
                        .padding(.horizontal, 12).frame(minHeight: 46)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                        #endif
                }
                Button("重置为默认设置", systemImage: "arrow.counterclockwise") {
                    profile = MobileSkipProfile()
                    manualEdits.removeAll()
                    season = false
                }.frame(maxWidth: .infinity, minHeight: 40)
                #if os(tvOS)
                Button("保存") { save(close) }
                    .frame(maxWidth: .infinity, minHeight: TVDrawerMetrics.height)
                    .disabled(session.duration <= 0)
                #endif
            }
        }
        .playerDrawerFont(.subheadline)
        #if os(macOS)
        .frame(maxHeight: .infinity, alignment: .top)
        #endif
        .frame(maxHeight: PlayerControlStyle.scaled(710))
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, kind: PlaybackSegment.Kind,
                         rule: Binding<MobileSkipRule>) -> some View {
        let ranges = session.automaticRanges(kind)
        let server = !session.serverRanges(kind).isEmpty
        let source = Binding(get: { rule.wrappedValue.manual }, set: { manual in
            if manual {
                if !manualEdits.contains(kind), let first = ranges.first {
                    rule.wrappedValue.start = first.start.rounded()
                    rule.wrappedValue.end = first.end == session.duration && kind == .credits ? nil : first.end.rounded()
                } else if kind == .intro && rule.wrappedValue.end == nil {
                    rule.wrappedValue.end = 0
                }
                manualEdits.insert(kind)
            } else if ranges.isEmpty { session.refreshIntroDB(force: true) }
            rule.wrappedValue.manual = manual
        })
        PlayerDrawerSectionTitle(title: title).id(kind == .intro ? "drawerTop" : "creditsHeader")
        PlayerSettingGroup {
            #if os(tvOS)
            TVDrawerPicker("跳过方式", selection: rule.mode, choices: [
                ("自动", MobileSkipRule.Mode.automatic), ("手动", MobileSkipRule.Mode.prompt), ("关闭", MobileSkipRule.Mode.off)
            ]).drawerInitialFocus(kind == .intro)
            #else
            HStack {
                Text("跳过方式")
                Spacer()
                Picker("跳过方式", selection: rule.mode) {
                    Text("自动").tag(MobileSkipRule.Mode.automatic)
                    Text("手动").tag(MobileSkipRule.Mode.prompt)
                    Text("关闭").tag(MobileSkipRule.Mode.off)
                }.labelsHidden().pickerStyle(.segmented)
                #if os(macOS)
                .playerDrawerFont(.body)
                #else
                .frame(maxWidth: PlayerControlStyle.scaled(204))
                #endif
            }.frame(minHeight: 46)
            #endif
            if rule.wrappedValue.mode != .off {
                PlayerSettingDivider()
                #if os(tvOS)
                TVDrawerPicker("时间来源", selection: source, choices: [
                    ("自动获取", false), ("手动设置", true)
                ])
                #else
                HStack {
                    Text("时间来源")
                    Spacer()
                    Picker("时间来源", selection: source) {
                        Text("自动获取").tag(false)
                        Text("手动设置").tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                    #if os(macOS)
                    .playerDrawerFont(.body)
                    #else
                    .frame(maxWidth: PlayerControlStyle.scaled(204))
                    #endif
                }.frame(minHeight: 46)
                #endif
                if rule.wrappedValue.manual {
                    PlayerSettingDivider()
                    timeRow("开始时间", value: Binding(get: { rule.wrappedValue.start },
                                                  set: { rule.wrappedValue.start = $0 ?? 0 }))
                    PlayerSettingDivider()
                    timeRow("结束时间", value: rule.end, allowEnd: kind == .credits)
                } else {
                    ForEach(ranges) { range in
                        PlayerSettingDivider()
                        #if os(tvOS)
                        TVDrawerLabel(title: "开始时间", value: Text(verbatim: stamp(range.start)), symbol: nil)
                            .padding(.horizontal, TVDrawerMetrics.inset).frame(height: TVDrawerMetrics.height)
                        TVDrawerLabel(title: "结束时间", value: Text(verbatim: range.end == session.duration ? "视频结束".lucentLocalized : stamp(range.end)), symbol: nil)
                            .padding(.horizontal, TVDrawerMetrics.inset).frame(height: TVDrawerMetrics.height)
                        #else
                        HStack {
                            Text("开始时间")
                            Spacer()
                            Text(verbatim: stamp(range.start)).monospacedDigit()
                        }.frame(minHeight: 38)
                        PlayerSettingDivider()
                        HStack {
                            Text("结束时间")
                            Spacer()
                            Text(verbatim: range.end == session.duration ? "视频结束".lucentLocalized : stamp(range.end))
                                .monospacedDigit()
                        }.frame(minHeight: 38)
                        #endif
                    }
                    PlayerSettingDivider()
                    #if os(tvOS)
                    if server {
                        Text("媒体服务器").padding(.horizontal, TVDrawerMetrics.inset).frame(height: TVDrawerMetrics.height)
                    } else {
                        Button { session.refreshIntroDB(force: true) } label: {
                            TVDrawerLabel(title: "TheIntroDB", value: Text(session.introStatus.isEmpty && ranges.isEmpty ? "暂无时间数据" : session.introStatus), symbol: "arrow.clockwise")
                        }
                        .disabled(session.introStatus == "获取中…")
                    }
                    #else
                    HStack {
                        Text(server ? "媒体服务器" : "TheIntroDB")
                        Spacer()
                        if !server {
                            Text(session.introStatus.isEmpty && ranges.isEmpty ? "暂无时间数据" : session.introStatus)
                            Button("刷新", systemImage: "arrow.clockwise") { session.refreshIntroDB(force: true) }
                                .labelStyle(.iconOnly).frame(width: 40, height: 40)
                                .disabled(session.introStatus == "获取中…")
                        }
                    }.playerDrawerFont(.footnote).foregroundStyle(.secondary).frame(minHeight: 40)
                    #endif
                }
            }
        }
    }

    private func stamp(_ value: Double) -> String {
        let n = Int(max(0, value).rounded())
        return n < 3600 ? String(format: "%02d:%02d", n / 60, n % 60)
            : String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
    }

    private func timeRow(_ title: LocalizedStringKey, value: Binding<Double?>, allowEnd: Bool = false) -> some View {
        let limit = session.duration.isFinite ? Int(max(0, min(session.duration, 86400))) : 0
        let current = Binding<Int>(get: { Int(value.wrappedValue ?? Double(limit)) },
                                   set: { value.wrappedValue = Double(min(limit, max(0, $0))) })
        #if os(tvOS)
        return Menu {
            Button("标记当前位置") { current.wrappedValue = Int(session.currentTime.rounded()) }
            if allowEnd { Button("视频结束") { value.wrappedValue = nil } }
            if limit >= 3600 { component("小时", unit: 3600, maxValue: limit / 3600, time: current) }
            component("分钟", unit: 60, maxValue: min(59, limit / 60), time: current)
            component("秒", unit: 1, maxValue: 59, time: current)
        } label: {
            TVDrawerLabel(title: title, value: Text(verbatim: value.wrappedValue.map(stamp) ?? "视频结束".lucentLocalized))
        }
        .menuStyle(.button)
        .modifier(TVAdjustmentInput(increase: { current.wrappedValue += 1 },
                                    decrease: { current.wrappedValue -= 1 }))
        #else
        return HStack(spacing: 4) {
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
            Menu {
                if allowEnd { Button("视频结束") { value.wrappedValue = nil } }
                if limit >= 3600 { component("小时", unit: 3600, maxValue: limit / 3600, time: current) }
                component("分钟", unit: 60, maxValue: min(59, limit / 60), time: current)
                component("秒", unit: 1, maxValue: 59, time: current)
            } label: {
                Text(value.wrappedValue.map(stamp) ?? "视频结束".lucentLocalized)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).frame(minHeight: 44)
            }
            #if !os(macOS)
            .menuActionDismissBehavior(.disabled)
            #endif
            Button("标记当前位置", systemImage: "scope") {
                current.wrappedValue = Int(session.currentTime.rounded())
            }.labelStyle(.iconOnly).frame(width: 40, height: 44)
            PlayerValueStepper(title: title, value: current, range: 0...limit, step: 1)
        }
        #endif
    }

    private func component(_ title: LocalizedStringKey, unit: Int, maxValue: Int, time: Binding<Int>) -> some View {
        Picker(title, selection: Binding(get: { time.wrappedValue / unit % 60 }, set: {
            let previous = time.wrappedValue / unit % 60
            time.wrappedValue += ($0 - previous) * unit
        })) {
            ForEach(0...maxValue, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
        }.pickerStyle(.menu)
    }

    private func save(_ close: () -> Void) {
        for rule in [profile.intro, profile.credits] where rule.manual && rule.mode != .off {
            guard rule.valid(session.duration) else { error = "请检查起止时间，结束时间须晚于开始时间且不超过视频时长。"; return }
        }
        if profile.intro.mode != .off && profile.credits.mode != .off {
            let end = profile.intro.manual ? profile.intro.end : session.automaticRanges(.intro).last?.end
            let start = profile.credits.manual ? profile.credits.start : session.automaticRanges(.credits).first?.start
            if let end, let start, end >= start { error = "片头与片尾不能重叠。"; return }
        }
        session.saveMobileSkip(profile, season: season)
        close()
    }
}
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct CaptionSettings: Codable, Equatable {
    struct Style: Codable, Equatable {
        var bold = false
        var italic = false
        var foreground = "FFFFFFFF"
        var background = "00000000"
        var outline = "000000FF"
        var outlineWidth = 1.0
        var shadow = "000000FF"
        var shadowSize = 0.0
    }
    var vertical = 0.0
    var opacity = 1.0
    var conversion = 0
    var correctPGS = true
    var custom = false
    var primary = Style()
    var secondary = Style()

    static let key = "lucent.subtitle.display.v1"
    static func saved() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    static func color(_ hex: String) -> Color {
        let rgba = UInt32(hex, radix: 16) ?? 0
        return Color(.sRGB, red: Double(rgba >> 24) / 255, green: Double((rgba >> 16) & 255) / 255,
                     blue: Double((rgba >> 8) & 255) / 255, opacity: Double(rgba & 255) / 255)
    }

    func bitmapFrame(_ rect: CGRect, viewport: CGSize, canvas: CGSize, scale: Double) -> CGRect {
        let width = viewport.width
        let height = correctPGS && canvas.width > 0 && canvas.height > 0
            ? width * canvas.height / canvas.width : viewport.height
        let w = rect.width * width * scale, h = rect.height * height * scale
        return CGRect(x: rect.midX * width - w / 2, y: viewport.height / 2 + (rect.midY - 0.5) * height - h / 2,
                      width: w, height: h)
    }
}

struct CaptionLines: View {
    let text: String
    let settings: CaptionSettings
    let size: CGFloat
    let background: Double
    let white: Color
    let gain: CGFloat

    private var converted: String {
        guard settings.conversion != 0 else { return text }
        let value = NSMutableString(string: text)
        CFStringTransform(value, nil, "Simplified-Traditional" as CFString, settings.conversion == 1)
        return value as String
    }

    var body: some View {
        let lines = converted.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
        VStack(spacing: 2) {
            if settings.custom {
                if let first = lines.first { styled(String(first), settings.primary) }
                if lines.count > 1 { styled(String(lines[1]), settings.secondary) }
            } else {
                Text(verbatim: converted)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(white)
                    .shadow(color: .black, radius: 5)
                    .padding(12)
                    .background(.black.opacity(background), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .multilineTextAlignment(.center)
        .allowedDynamicRange(gain > 1 ? .high : .standard)
        .padding(.bottom, 32)
    }

    private func styled(_ value: String, _ style: CaptionSettings.Style) -> some View {
        let face = Font.system(size: size)
        let label = Text(verbatim: value).font(face).bold(style.bold).italic(style.italic)
        let color = CaptionSettings.color(style.foreground)
        return label
            .foregroundStyle(style.foreground == "FFFFFFFF" ? white : color)
            .background {
                if style.outlineWidth > 0 {
                    Canvas { context, bounds in
                        guard let glyphs = context.resolveSymbol(id: 0) else { return }
                        for i in 0..<12 {
                            let angle = Double(i) * .pi / 6
                            context.draw(glyphs, at: CGPoint(x: bounds.width / 2 + cos(angle) * style.outlineWidth,
                                                             y: bounds.height / 2 + sin(angle) * style.outlineWidth))
                        }
                    } symbols: {
                        label.foregroundStyle(CaptionSettings.color(style.outline)).tag(0)
                    }
                    .allowsHitTesting(false)
                }
            }
            .shadow(color: style.shadowSize > 0 ? CaptionSettings.color(style.shadow) : .clear,
                    radius: style.shadowSize, y: style.shadowSize)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(CaptionSettings.color(style.background), in: RoundedRectangle(cornerRadius: 5))
    }
}

struct SubtitleDisplayPanel: View {
    @ObservedObject var session: PlaybackSession
    @Binding var settings: CaptionSettings
    @Binding var scale: Double
    @Binding var background: Double
    @Binding var brightness: Double
    @State private var secondary = false
    private var subtitleSelection: Binding<Bool> {
        #if os(tvOS)
        $secondary.animation(.smooth(duration: 0.22))
        #else
        $secondary
        #endif
    }
    private var style: Binding<CaptionSettings.Style> { secondary ? $settings.secondary : $settings.primary }

    var body: some View {
        VStack(spacing: 0) {
            Text("字幕显示设置").playerDrawerHeading()
                .frame(maxWidth: .infinity, alignment: .leading).playerDrawerHeaderInsets()
            Divider()
            PlayerSettingRows() {
                PlayerDrawerSectionTitle(title: "播放调整").id("drawerTop")
                PlayerSettingGroup {
                    row("延迟显示", Binding(get: { session.subtitleDelay }, set: {
                        session.adjustSubtitleDelay(by: $0 - session.subtitleDelay)
                    }), -10...10, 0.1, 0, " s")
                    .drawerInitialFocus()
                    PlayerSettingDivider()
                    row("垂直偏移", $settings.vertical, -160...240, 2, 0)
                    PlayerSettingDivider()
                    row("大小缩放", $scale, 0.5...3, 0.05, 1, "%")
                    PlayerSettingDivider()
                    row("HDR 亮度", $brightness, 1...3, 0.5, PlaybackHDRBrightness.defaultValue, "×")
                    PlayerSettingDivider()
                    row("不透明度", $settings.opacity, 0...1, 0.05, 1, "%")
                    PlayerSettingDivider()
                    #if os(tvOS)
                    TVDrawerPicker("简繁中文转换", selection: $settings.conversion, choices: [
                        ("禁用", 0), ("转为简体", 1), ("转为繁体", 2)
                    ])
                    #else
                    HStack {
                        Text("简繁中文转换").fixedSize()
                        Spacer(minLength: 6)
                        Picker("简繁中文转换", selection: $settings.conversion) {
                            Text("禁用").tag(0)
                            Text("转为简体").tag(1)
                            Text("转为繁体").tag(2)
                        }.pickerStyle(.menu).labelsHidden()
                        #if os(iOS)
                        .controlSize(.small)
                        #endif
                        #if os(macOS)
                        .menuIndicator(.visible)
                        #endif
                        .playerDrawerFont(.footnote).lineLimit(1)
                    }.frame(minHeight: 48)
                    #endif
                    PlayerSettingDivider()
                    Toggle("PGS 字幕比例修正", isOn: $settings.correctPGS).playerDrawerRowSize()
                    if !settings.custom {
                        PlayerSettingDivider()
                        row("底色不透明度", $background, 0...1, 0.05, 0, "%")
                    }
                }
                PlayerDrawerSectionTitle(title: "自定义样式")
                PlayerSettingGroup {
                    Toggle("使用自定义样式", isOn: $settings.custom).playerDrawerRowSize()
                    if settings.custom {
                        PlayerSettingDivider()
                        Picker("字幕样式", selection: subtitleSelection) {
                            Text("主字幕").tag(false)
                            Text("副字幕").tag(true)
                        }
                        #if os(tvOS)
                        .labelsHidden().pickerStyle(.segmented)
                        .frame(maxWidth: .infinity).frame(height: TVDrawerMetrics.height)
                        .padding(.horizontal, -TVDrawerMetrics.segmentInset)
                        .animation(.smooth(duration: 0.22), value: secondary)
                        #else
                        #if os(macOS)
                        .labelsHidden()
                        #endif
                        .pickerStyle(.segmented).padding(.vertical, 10)
                        #endif
                        Toggle("加粗", isOn: style.bold).playerDrawerRowSize()
                        PlayerSettingDivider()
                        Toggle("斜体", isOn: style.italic).playerDrawerRowSize()
                        PlayerSettingDivider()
                        colorRow("字体颜色", style.foreground)
                        PlayerSettingDivider()
                        colorRow("背景颜色", style.background)
                        PlayerSettingDivider()
                        colorRow("描边颜色", style.outline)
                        PlayerSettingDivider()
                        row("描边大小", style.outlineWidth, 0...5, 0.5, 1)
                        PlayerSettingDivider()
                        colorRow("阴影颜色", style.shadow)
                        PlayerSettingDivider()
                        row("阴影大小", style.shadowSize, 0...10, 0.5, 0)
                        PlayerSettingDivider()
                    }
                }
                if settings.custom {
                    Button("重置为默认样式", systemImage: "arrow.counterclockwise") {
                        style.wrappedValue = .init()
                    }.frame(maxWidth: .infinity, minHeight: 40)
                }
            }
        }.playerDrawerFont(.subheadline).frame(maxHeight: PlayerControlStyle.scaled(710))
    }

    private func colorRow(_ title: LocalizedStringKey, _ value: Binding<String>) -> some View {
        #if os(tvOS)
        TVDrawerChoices { collapse in
            ForEach(["FFFFFFFF", "000000FF", "FFFF00FF", "00FFFFFF", "00FF00FF", "FF4040FF", "FFB000FF",
                     "4080FFFF", "FF80FFFF", "00000099", "00000000"], id: \.self) { code in
                Button {
                    value.wrappedValue = code
                    collapse()
                } label: {
                    HStack {
                        Circle().fill(CaptionSettings.color(code)).frame(width: 30, height: 30)
                        Text(verbatim: "#" + code)
                        if value.wrappedValue == code { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            HStack {
                Text(title)
                Spacer()
                Circle().fill(CaptionSettings.color(value.wrappedValue)).frame(width: TVDrawerMetrics.symbolWidth, height: TVDrawerMetrics.symbolWidth)
                    .overlay(Circle().strokeBorder(.secondary))
            }.frame(maxWidth: .infinity)
        }
        #else
        HStack {
            #if os(macOS)
            Text(title)
            Spacer(minLength: 8)
            #endif
            ColorPicker(title, selection: Binding(get: { CaptionSettings.color(value.wrappedValue) }, set: { color in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            #if os(macOS)
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            rgb.getRed(&r, green: &g, blue: &b, alpha: &a)
            #else
            guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
            #endif
            value.wrappedValue = [r,g,b,a].map { String(format: "%02X", Int((max(0, min(1, $0)) * 255).rounded())) }.joined()
            }), supportsOpacity: true)
            #if os(macOS)
            .labelsHidden()
            .simultaneousGesture(TapGesture().onEnded {
                let point = NSEvent.mouseLocation
                DispatchQueue.main.async {
                    let panel = NSColorPanel.shared
                    guard panel.isVisible, let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
                    let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
                    let x = point.x - panel.frame.width - 24
                    panel.setFrameTopLeftPoint(NSPoint(x: max(bounds.minX, min(x, bounds.maxX - panel.frame.width)),
                        y: min(bounds.maxY, max(bounds.minY + panel.frame.height, point.y + 32))))
                }
            })
            #endif
        }.playerDrawerRowSize()
        #endif
    }

    private func row(_ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                     _ step: Double, _ reset: Double, _ unit: String = "") -> some View {
        let n = value.wrappedValue * (unit == "%" ? 100 : 1)
        #if os(tvOS)
        return TVPlayerAdjustment(title: title, value: Text(verbatim: n.formatted(.number.precision(.fractionLength(0...2))) + unit),
            increase: { value.wrappedValue = min(range.upperBound, value.wrappedValue + step) },
            decrease: { value.wrappedValue = max(range.lowerBound, value.wrappedValue - step) },
            reset: { value.wrappedValue = reset })
        #else
        return HStack(spacing: 6) {
            Text(title).lineLimit(1).minimumScaleFactor(0.72)
            Spacer(minLength: 0)
            Text(verbatim: n.formatted(.number.precision(.fractionLength(0...2))) + unit)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            PlayerValueStepper(title: title, value: value, range: range, step: step)
            Button { value.wrappedValue = reset } label: { Image(systemName: "arrow.counterclockwise") }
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
