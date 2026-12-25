import SwiftUI
#if os(macOS)
import AppKit
typealias LucentPlatformImage = NSImage
#else
import UIKit
typealias LucentPlatformImage = UIImage
#endif

extension Image {
    init(lucentImage: LucentPlatformImage) {
        #if os(macOS)
        self.init(nsImage: lucentImage)
        #else
        self.init(uiImage: lucentImage)
        #endif
    }
}

enum LucentClipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = text
        #endif
    }
}

#if os(macOS)
private struct MacPageTitle: ViewModifier {
    let title: String
    @Environment(\.macSlidePage) private var sliding
    @Environment(\.macPageCovered) private var covered

    func body(content: Content) -> some View {
        content
            .navigationTitle(sliding || covered ? Text("") : Text(LocalizedStringKey(title)))
            .preference(key: MacSlideTitle.self, value: sliding && !covered ? title : nil)
    }
}
#endif

extension View {
    /// tvOS's large navigation title can inherit a low-contrast bar treatment
    /// over our content background. Keep the title in the native toolbar, with
    /// semantic text styling independent of interactive controls.
    @ViewBuilder func lucentPageTitle(_ title: String) -> some View {
        #if os(tvOS)
        navigationTitle(LocalizedStringKey(title))
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(LocalizedStringKey(title)).font(.title2.weight(.bold))
                        .foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        #elseif os(macOS)
        modifier(MacPageTitle(title: title))
        #else
        navigationTitle(LocalizedStringKey(title)).lucentNavigationTitleStyle()
        #endif
    }
    @ViewBuilder func lucentHideTopScrollEdge() -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) { scrollEdgeEffectHidden(true, for: .top) }
        else { self }
        #else
        self
        #endif
    }

    @ViewBuilder func lucentTabRoot() -> some View {
        #if os(iOS)
        toolbar(.visible, for: .tabBar)
        #else
        self
        #endif
    }
    /// Navigation destinations own tab visibility; roots explicitly restore visibility after popping.
    @ViewBuilder func lucentSecondaryPage() -> some View {
        #if os(iOS)
        toolbar(.hidden, for: .tabBar)
        #else
        self
        #endif
    }

    @ViewBuilder func lucentNavigationTitleStyle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
    @ViewBuilder func lucentStandaloneFormRow() -> some View {
        #if os(tvOS)
        self
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        #else
        self
        #endif
    }

    @ViewBuilder func lucentTextInput() -> some View {
        #if os(macOS)
        self
        #else
        textInputAutocapitalization(.never)
        #endif
    }
    @ViewBuilder func lucentURLInput() -> some View {
        #if os(iOS)
        keyboardType(.URL)
        #else
        self
        #endif
    }
    @ViewBuilder func lucentTimeInput() -> some View {
        #if os(iOS)
        keyboardType(.numbersAndPunctuation)
        #else
        self
        #endif
    }
    @ViewBuilder func lucentDirectoryListStyle() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        listStyle(.automatic)
        #endif
    }
    @ViewBuilder func lucentSelectableText() -> some View {
        #if os(tvOS)
        self
        #else
        textSelection(.enabled)
        #endif
    }
}

#if !os(iOS)
struct HomeMatchedSource: ViewModifier {
    let key: String
    let namespace: Namespace.ID
    func body(content: Content) -> some View { content }
}

#endif

@MainActor enum LucentDisplay {
    static var maximumArtworkPixels: Int {
        #if os(macOS)
        Int((NSScreen.main?.frame.width ?? 1440) * (NSScreen.main?.backingScaleFactor ?? 2))
        #else
        Int(UIScreen.main.bounds.width * UIScreen.main.scale)
        #endif
    }
}
#if !os(macOS)
extension UIImage {
    convenience init?(contentsOf url: URL) { self.init(contentsOfFile: url.path) }
}
#endif
extension View {
    @ViewBuilder func lucentContentButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.card)
        #else
        buttonStyle(.plain)
        #endif
    }
    @ViewBuilder func lucentFullScreen<Destination: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Destination) -> some View {
        #if os(macOS)
        sheet(isPresented: isPresented) { content().frame(minWidth: 800, minHeight: 600) }
        #else
        fullScreenCover(isPresented: isPresented, content: content)
        #endif
    }
    @ViewBuilder func lucentSeasonPicker<Destination: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Destination) -> some View {
        #if os(tvOS)
        sheet(isPresented: isPresented) {
            NavigationStack { content().toolbar { Button("完成") { isPresented.wrappedValue = false } } }
        }
        #else
        popover(isPresented: isPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .top) { content() }
        #endif
    }
}

#if os(tvOS)
extension EnvironmentValues {
    @Entry var dismissTelevisionPlayback: (() -> Void)?
}
#endif

extension View {
    @ViewBuilder func lucentPlaybackPresentation<Destination: View>(isPresented: Binding<Bool>,
        onDismiss: @escaping () -> Void, @ViewBuilder content: @escaping () -> Destination) -> some View {
        #if os(macOS)
        sheet(isPresented: isPresented, onDismiss: onDismiss) { content().frame(minWidth: 1000, minHeight: 600) }
        #elseif os(tvOS)
        // Keep the system modal presenter out of the remote Back responder chain.
        disabled(isPresented.wrappedValue)
            .accessibilityHidden(isPresented.wrappedValue)
            .overlay {
                if isPresented.wrappedValue {
                    content()
                        .environment(\.dismissTelevisionPlayback, { isPresented.wrappedValue = false })
                        .ignoresSafeArea()
                }
            }
            .toolbar(isPresented.wrappedValue ? .hidden : .automatic, for: .tabBar)
            .onChange(of: isPresented.wrappedValue) { wasPresented, presented in
                if wasPresented && !presented { onDismiss() }
            }
        #else
        fullScreenCover(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #endif
    }
}

extension View {
    @ViewBuilder func lucentScrollBackgroundHidden() -> some View {
        #if os(tvOS)
        self
        #else
        scrollContentBackground(.hidden)
        #endif
    }
}

struct LucentDisclosure<Content: View, Label: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label
    @State private var expanded = false
    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 16) {
            Button { expanded.toggle() } label: {
                HStack { label(); Spacer(); Image(systemName: expanded ? "chevron.up" : "chevron.down") }
            }
            if expanded { content() }
        }
        #else
        DisclosureGroup(content: content, label: label)
        #endif
    }
}

#if !os(iOS)
/// Scope sleep prevention to active playback and release it when the player leaves.
@MainActor final class NativePlaybackActivity: ObservableObject {
    #if os(macOS)
    private var activity: NSObjectProtocol?
    #else
    private var previousIdleTimer: Bool?
    #endif
    func update(playing: Bool) {
        #if os(macOS)
        if playing, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Lucent 正在播放影片")
        } else if !playing, let activity {
            ProcessInfo.processInfo.endActivity(activity); self.activity = nil
        }
        #else
        if playing {
            if previousIdleTimer == nil { previousIdleTimer = UIApplication.shared.isIdleTimerDisabled }
            UIApplication.shared.isIdleTimerDisabled = true
        } else if let previousIdleTimer {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimer; self.previousIdleTimer = nil
        }
        #endif
    }
}
#endif

/// Capture the initial midpoint once, then move with the title content.
struct LucentPosterLoadingIndicator: View {
    #if os(iOS)
    @State private var safeTop: CGFloat?
    #else
    private let safeTop: CGFloat? = 0
    #endif
    @State private var initialTitleTop: CGFloat?
    @State private var initialOffset: CGFloat?
    var body: some View {
        GeometryReader { title in
            ProgressView()
                .accessibilityLabel("正在加载海报")
                .position(x: title.size.width / 2, y: initialOffset ?? 0)
                .opacity(initialOffset == nil ? 0 : 1)
                .onAppear {
                    if initialTitleTop == nil { initialTitleTop = title.frame(in: .global).minY }
                    resolveInitialOffset()
                }
                .onChange(of: safeTop) { _, _ in resolveInitialOffset() }
        }
        .allowsHitTesting(false)
        #if os(iOS)
        .background(PosterSafeAreaAnchor { safeTop = $0 }.frame(width: 0, height: 0))
        #endif
    }
    private func resolveInitialOffset() {
        guard initialOffset == nil, let initialTitleTop, let safeTop else { return }
        initialOffset = (safeTop - initialTitleTop) / 2
    }
}

#if os(iOS)
private struct PosterSafeAreaAnchor: UIViewRepresentable {
    let changed: (CGFloat) -> Void
    func makeUIView(context: Context) -> Anchor { Anchor(changed: changed) }
    func updateUIView(_ view: Anchor, context: Context) { view.changed = changed; view.report() }
    final class Anchor: UIView {
        var changed: (CGFloat) -> Void
        private var last: CGFloat?
        init(changed: @escaping (CGFloat) -> Void) { self.changed = changed; super.init(frame: .zero); isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() { super.didMoveToWindow(); report() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); report() }
        override func layoutSubviews() { super.layoutSubviews(); report() }
        func report() {
            guard let window else { return }
            let top = window.safeAreaInsets.top
            guard last != top else { return }
            last = top
            DispatchQueue.main.async { [weak self] in self?.changed(top) }
        }
    }
}
#endif

extension View {
    @ViewBuilder func lucentPlayerButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.bordered)
        #else
        buttonStyle(.plain)
        #endif
    }
}

extension View {
    /// Allows the remote focus engine to scroll informational shelves without fake buttons.
    @ViewBuilder func lucentReadableFocus() -> some View {
        #if os(tvOS)
        focusable().accessibilityElement(children: .combine)
        #else
        self
        #endif
    }
}

extension View {
    @ViewBuilder func lucentPlaybackHorizontalPadding() -> some View {
        #if os(tvOS)
        padding(.horizontal, LucentUI.pageInset)
        #else
        padding(.horizontal)
        #endif
    }
}

extension View {
    @ViewBuilder func lucentFormActionStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.automatic)
        #else
        buttonStyle(.plain)
        #endif
    }
    @ViewBuilder func lucentHierarchicalPresentation<Destination: View>(isPresented: Binding<Bool>,
        onDismiss: @escaping () -> Void, @ViewBuilder destination: @escaping () -> Destination) -> some View {
        #if os(tvOS)
        navigationDestination(isPresented: isPresented, destination: destination)
            .onChange(of: isPresented.wrappedValue) { wasPresented, presented in
                if wasPresented && !presented { onDismiss() }
            }
        #else
        sheet(isPresented: isPresented, onDismiss: onDismiss, content: destination)
        #endif
    }
}

struct LucentSelectionButton<ID: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var editing: Bool
    @Binding var selection: Set<ID>

    var body: some View {
        if editing {
            Button("完成") {
                editing = false
                selection.removeAll()
            }
        } else {
            #if os(macOS)
            Button(title, systemImage: "checkmark.circle") { editing = true }
                .labelStyle(.iconOnly)
            #else
            Button(title, systemImage: "ellipsis") { editing = true }
            #endif
        }
    }
}

struct LucentSelectionBar<ID: Hashable, Actions: View>: View {
    let ids: Set<ID>
    @Binding var selection: Set<ID>
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        let selected = selection.intersection(ids)
        let all = !ids.isEmpty && selected == ids
        HStack(spacing: 10) {
            Button(all ? "取消全选" : "全选") { selection = all ? [] : ids }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 18).frame(height: 48)
                .modifier(LucentGlass(shape: Capsule()))
                .disabled(ids.isEmpty)
            Spacer(minLength: 0)
            Text("已选择 \(selected.count) 项")
                .font(.subheadline)
                .monospacedDigit()
                .padding(.horizontal, 16).frame(height: 48)
                .modifier(LucentGlass(shape: Capsule()))
            Spacer(minLength: 0)
            Menu {
                actions()
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .frame(width: 48, height: 48)
                    .modifier(LucentGlass(shape: Circle()))
            }
            #if os(macOS)
            .menuIndicator(.hidden)
            #endif
            .accessibilityLabel("更多操作")
            .disabled(selected.isEmpty)
        }
        .lucentContentButtonStyle()
        .padding(.horizontal, 26)
        .padding(.bottom, 12)
    }
}
