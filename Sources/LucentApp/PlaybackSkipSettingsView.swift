import SwiftUI

struct PlaybackSkipSettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    let item: MediaItem
    let duration: Double
    let currentTime: Double
    let onSave: (Double?, Double?) -> Void
    @State private var intro = 0
    @State private var credits = 0
    @State private var applyToSeason = false
    @State private var error: String?
    #if os(tvOS)
    private let rowSpacing: CGFloat = 0
    #else
    private let rowSpacing: CGFloat = 12
    #endif
    private var isEpisode: Bool { item.identity?.seriesName != nil }
    var body: some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            timePicker("片头时长", seconds: $intro)
            PlayerSettingAction("标记当前为片头") { intro = wholeSeconds(currentTime) }

            timePicker("片尾时长", seconds: $credits)
            PlayerSettingAction("标记当前为片尾") { credits = wholeSeconds(duration - currentTime) }
                .disabled(duration <= currentTime)
            #if os(tvOS)
            Divider()
            #endif
            if isEpisode { Toggle("应用到整季", isOn: $applyToSeason).playerSettingRow() }
            if let error { Text(LocalizedStringKey(error)).foregroundStyle(.red) }
            PlayerSettingAction("清除手动标记", role: .destructive) { intro = 0; credits = 0; error = nil }
            PlayerSettingAction("保存") { save() }
        }
        .font(.system(size: PlayerControlStyle.scaled(14)))
        .onAppear {
            let current = library.resolvedSkipItem(item)
            intro = current.skipIntroEnd.map(wholeSeconds) ?? 0
            credits = (current.skipCreditsDuration ?? current.skipCreditsStart.flatMap { duration > $0 ? duration - $0 : nil }).map(wholeSeconds) ?? 0
        }
    }
    private func timePicker(_ title: LocalizedStringKey, seconds: Binding<Int>) -> some View {
        let minutes = Binding(
            get: { seconds.wrappedValue / 60 },
            set: { seconds.wrappedValue = $0 * 60 + seconds.wrappedValue % 60 }
        )
        let remainder = Binding(
            get: { seconds.wrappedValue % 60 },
            set: { seconds.wrappedValue = seconds.wrappedValue / 60 * 60 + $0 }
        )
        let maximumMinute = max(minutes.wrappedValue, duration > 0 ? wholeSeconds(duration) / 60 : 60)
        #if os(tvOS)
        return HStack(spacing: 12) {
            Text(title).lineLimit(1).padding(.leading, 22)
            Spacer()
            timeMenu("分钟", value: minutes, range: 0...maximumMinute, unit: "分")
            timeMenu("秒", value: remainder, range: 0...59, unit: "秒")
        }
        .focusSection()
        #else
        let selectors = HStack {
            Picker("分钟", selection: minutes) {
                ForEach(0...maximumMinute, id: \.self) { Text("\($0) 分").tag($0) }
            }
            Picker("秒", selection: remainder) {
                ForEach(0..<60, id: \.self) { Text("\($0) 秒").tag($0) }
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        return LabeledContent(title) { selectors }
        #endif
    }

    #if os(tvOS)
    private func timeMenu(_ title: LocalizedStringKey, value: Binding<Int>,
                          range: ClosedRange<Int>, unit: LocalizedStringKey) -> some View {
        TelevisionTimeMenu(title: title, unit: unit, range: range, current: value.wrappedValue,
                           selection: value).equatable()
    }

    // Playback time changes continuously, but a presented picker must keep its
    // native menu until its own selected component or range changes.
    private struct TelevisionTimeMenu: View, Equatable {
        let title: LocalizedStringKey
        let unit: LocalizedStringKey
        let range: ClosedRange<Int>
        let current: Int
        @Binding var selection: Int

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.range == rhs.range && lhs.current == rhs.current && lhs.title == rhs.title
        }

        var body: some View {
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(range, id: \.self) { number in
                        HStack { Text(number.formatted()); Text(unit) }.tag(number)
                    }
                }.pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    Text(current.formatted()).monospacedDigit()
                    Text(unit)
                    televisionPickerIndicator
                }
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 100)
            }
            .menuStyle(.button)
            .playerSettingRow(expands: false)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(current.formatted()))
        }
    }
    #endif

    private func wholeSeconds(_ value: Double) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        return Int(value.rounded())
    }

    private func save() {
        let introEnd = intro > 0 ? Double(intro) : nil
        let tail = credits > 0 ? Double(credits) : nil
        guard duration <= 0 || (introEnd ?? 0) + (tail ?? 0) < duration else {
            error = "请输入有效时间，片头与片尾不能覆盖整部影片。"; return
        }
        library.updateSkipTimes(id: item.id, introEnd: introEnd, creditsDuration: tail, applyToSeason: applyToSeason)
        onSave(introEnd, tail)
        error = nil
    }
}
