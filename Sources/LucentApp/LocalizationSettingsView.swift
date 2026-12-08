import SwiftUI

private struct ContentLocalizationKey: EnvironmentKey { static let defaultValue = LocalizationPreferences.current.contentID }
extension EnvironmentValues {
    var contentLocalizationID: String {
        get { self[ContentLocalizationKey.self] }
        set { self[ContentLocalizationKey.self] = newValue }
    }
}

struct LocalizationEnvironment: ViewModifier {
    @AppStorage("lucent.locale.interface") private var interface = "system"
    @AppStorage("lucent.locale.content") private var content = "auto"
    @State private var systemRevision = 0
    func body(content view: Content) -> some View {
        let _ = [interface, content, String(systemRevision)]
        let preferences = LocalizationPreferences.current
        var calendar = preferences.displayLocale.calendar
        calendar.timeZone = preferences.timeZone
        return view.environment(\.locale, preferences.displayLocale)
            .environment(\.calendar, calendar)
            .environment(\.timeZone, preferences.timeZone)
            .environment(\.contentLocalizationID, preferences.contentID)
            .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in systemRevision += 1 }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in systemRevision += 1 }
    }
}

struct LocalizationSettingsView: View {
    @AppStorage("lucent.locale.interface") private var interface = "system"
    @AppStorage("lucent.locale.content") private var content = "auto"
    @AppStorage("lucent.locale.subtitles") private var subtitles = "auto"
    @AppStorage("lucent.locale.audio") private var audio = "original"
    @EnvironmentObject private var library: LibraryStore
    private let languages: [(String, String)] = [("zh-CN", "简体中文"), ("zh-TW", "繁体中文"), ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("ja-JP", "日本語"), ("ko-KR", "한국어"), ("fr-FR", "Français"), ("de-DE", "Deutsch"), ("es-ES", "Español"), ("pt-BR", "Português (Brasil)"), ("it-IT", "Italiano"), ("ru-RU", "Русский"), ("ar-SA", "العربية"), ("hi-IN", "हिन्दी"), ("th-TH", "ไทย")]
    private func languageValue(_ id: String) -> Text {
        if id == "original" { return Text("保留片源默认") }
        if id == "auto" { return Text("自动") }
        return Text(verbatim: languages.first { $0.0 == id }?.1 ?? id)
    }

    var body: some View {
        Form {
            Section {
                LucentSettingsPicker("界面语言", selection: $interface, value: Text(LocalizedStringKey(interface == "zh-Hans" ? "简体中文" : interface == "zh-Hant" ? "繁体中文" : interface == "en" ? "English" : "跟随系统")), prefersInitialFocus: true) {
                    Text("跟随系统").tag("system")
                    Text("简体中文").tag("zh-Hans")
                    Text("繁体中文").tag("zh-Hant")
                    Text("English").tag("en")
                }
                .tvSettingHelp("界面语言", "设置应用界面使用的语言。")
                LucentSettingsPicker("海报与元数据", selection: $content, value: languageValue(content)) {
                    Text("自动").tag("auto")
                    languageOptions
                }
                .tvSettingHelp("海报与元数据", "自动使用界面或系统首选语言。")
                LucentSettingsPicker("字幕首选语言", selection: $subtitles, value: languageValue(subtitles)) {
                    Text("自动").tag("auto")
                    languageOptions
                }
                .tvSettingHelp("字幕首选语言", "此偏好在下次起播时使用，播放中手动选择优先。")
                LucentSettingsPicker("音轨首选语言", selection: $audio, value: languageValue(audio)) {
                    Text("保留片源默认").tag("original")
                    Text("自动").tag("auto")
                    languageOptions
                }
                .tvSettingHelp("音轨首选语言", "此偏好在下次起播时使用，播放中手动选择优先。")
            } header: { Text("语言") } footer: { TVSettingsFormFooter("自动使用界面或系统首选语言。字幕和音轨偏好在下次起播时使用；播放中手动选择优先。") }
            Section {
                Button("更新已有影片的本地化资料") { Task { await library.refreshLocalizedMetadata() } }
                    .disabled(library.enrichingMetadata)
                    .tvSettingHelp("更新已有影片的本地化资料", "按已匹配的 TMDB 编号更新资料。影视服务器资料由服务器提供。")
            } footer: { TVSettingsFormFooter("按已匹配的 TMDB 编号更新聚合媒体库，不重新识别文件。影视服务器资料由服务器提供。") }
        }
            .modifier(LucentSettingsPageStyle())
        .lucentPageTitle("语言与地区").lucentNavigationTitleStyle()
    }
    private var languageOptions: some View {
        ForEach(languages, id: \.0) { Text(LocalizedStringKey($0.1)).tag($0.0) }
    }
}
