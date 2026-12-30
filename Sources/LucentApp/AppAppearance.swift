import SwiftUI
#if os(macOS)
import AppKit

private struct MacThemeWindow: NSViewRepresentable {
    let theme: AppTheme

    final class Anchor: NSView {
        var theme = AppTheme.system
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window else { return }
            switch theme {
            case .system: window.appearance = nil
            case .light: window.appearance = NSAppearance(named: .aqua)
            case .dark: window.appearance = NSAppearance(named: .darkAqua)
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.theme = theme
        view.apply()
    }
}
#endif
#if os(iOS) || os(tvOS)
import UIKit
#endif

enum AppTheme: String {
    case system, dark, light
    var colorScheme: ColorScheme? {
        switch self { case .system: nil; case .dark: .dark; case .light: .light }
    }
    #if os(iOS) || os(tvOS)
    var interfaceStyle: UIUserInterfaceStyle {
        switch self { case .system: .unspecified; case .dark: .dark; case .light: .light }
    }
    #endif
    func isDark(system: ColorScheme) -> Bool { colorScheme.map { $0 == .dark } ?? (system == .dark) }
}
private struct AppThemeKey: EnvironmentKey { static let defaultValue = AppTheme.system }
extension EnvironmentValues {
    var appTheme: AppTheme {
        get { self[AppThemeKey.self] }
        set { self[AppThemeKey.self] = newValue }
    }
}

/// Apply the saved preference once, above tabs/navigation and before async loading.
struct AppAppearance: ViewModifier {
    #if !os(tvOS)
    @AppStorage("lucent.appearance.theme") private var rawTheme = "system"
    #endif

    func body(content: Content) -> some View {
        #if os(tvOS)
        let theme = AppTheme.dark
        #else
        let theme = AppTheme(rawValue: rawTheme) ?? .system
        #endif
        content
            .scrollIndicators(.hidden)
            .environment(\.appTheme, theme)
            .background(Color("AppBackground").ignoresSafeArea())
            #if os(iOS) || os(tvOS)
            .background(AppearanceWindowAnchor(style: theme.interfaceStyle).allowsHitTesting(false))
            #elseif os(macOS)
            .background(MacThemeWindow(theme: theme).allowsHitTesting(false))
            #endif
            #if !os(macOS)
            .preferredColorScheme(theme.colorScheme)
            #endif
    }
}

/// UIKit's window must have the same preference before its first display pass.
/// Scope this to the attached scene; never change other windows or global UIKit appearance.
#if os(iOS) || os(tvOS)
private struct AppearanceWindowAnchor: UIViewRepresentable {
    let style: UIUserInterfaceStyle
    func makeUIView(context: Context) -> Anchor { Anchor(style: style) }
    func updateUIView(_ view: Anchor, context: Context) { view.style = style; view.apply() }
    final class Anchor: UIView {
        var style: UIUserInterfaceStyle
        init(style: UIUserInterfaceStyle) {
            self.style = style
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() { super.didMoveToWindow(); apply() }
        func apply() {
            guard let window else { return }
            if window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
            window.backgroundColor = UIColor(named: "AppBackground")
        }
    }
}
#endif
