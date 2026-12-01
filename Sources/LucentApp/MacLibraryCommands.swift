#if os(macOS)
import SwiftUI

struct MacLibraryActions {
    let navigate: (NativeAppPage) -> Void
    let search: () -> Void
    let importFiles: () -> Void
    let importFolder: () -> Void
    let refresh: () -> Void
}
private struct MacLibraryActionsKey: FocusedValueKey { typealias Value = MacLibraryActions }
extension FocusedValues {
    var lucentLibraryActions: MacLibraryActions? {
        get { self[MacLibraryActionsKey.self] }
        set { self[MacLibraryActionsKey.self] = newValue }
    }
}
struct MacLibraryCommands: Commands {
    @FocusedValue(\.lucentLibraryActions) private var actions
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("导入影片…", systemImage: "doc.badge.plus") { actions?.importFiles() }
                .keyboardShortcut("o").disabled(actions == nil)
            Button("添加本地文件夹…", systemImage: "folder.badge.plus") { actions?.importFolder() }
                .keyboardShortcut("o", modifiers: [.command, .shift]).disabled(actions == nil)
        }
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { actions?.navigate(.settings) }
                .keyboardShortcut(",").disabled(actions == nil)
        }
        CommandMenu("导航") {
            Button("首页") { actions?.navigate(.home) }.keyboardShortcut("1").disabled(actions == nil)
            Button("片源") { actions?.navigate(.sources) }.keyboardShortcut("2").disabled(actions == nil)
            Button("搜索") { actions?.search() }.keyboardShortcut("f").disabled(actions == nil)
            Button("刷新首页") { actions?.refresh() }.keyboardShortcut("r").disabled(actions == nil)
        }
    }
}
#endif
