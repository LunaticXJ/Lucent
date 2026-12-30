import Foundation

/// Separate persistent resume state from the live transport/handover clock.
struct PlaybackProgressPolicy: Sendable {
    static let minimumKey = "lucent.player.minimumResumePercent"
    static let completionKey = "lucent.player.completedPercent"
    var minimumPercent: Double
    var completedPercent: Double
    init(minimumPercent: Double = 5, completedPercent: Double = 90) {
        self.completedPercent = completedPercent.isFinite ? min(99, max(50, completedPercent)) : 90
        self.minimumPercent = minimumPercent.isFinite ? min(self.completedPercent - 1, max(0, minimumPercent)) : 5
    }
    static var current: Self {
        Self(minimumPercent: UserDefaults.standard.object(forKey: minimumKey) as? Double ?? 5,
             completedPercent: UserDefaults.standard.object(forKey: completionKey) as? Double ?? 90)
    }
    // An undated checkpoint may fill a blank record, but must never undo a local reset.
    static func usesServerProgress(localDate: Date?, localPosition: Double, localWatched: Bool,
                                   remoteDate: Date?, ticks: Int64?, played: Bool?) -> Bool {
        guard ticks != nil || played == true else { return false }
        if let localDate { return remoteDate.map { $0 > localDate } ?? false }
        if remoteDate != nil { return true }
        return !localWatched && localPosition == 0 && (played == true || (ticks ?? 0) > 0)
    }

    enum State: Equatable { case unavailable, beginning, resumable(Double), completed }
    func state(position: Double, duration: Double?) -> State {
        guard position.isFinite, position >= 0, let duration, duration.isFinite, duration > 0 else { return .unavailable }
        let position = min(position, duration)
        let percentage = position / duration * 100
        if percentage >= completedPercent { return .completed }
        if position > 0, percentage >= minimumPercent { return .resumable(position) }
        return .beginning
    }
    func resumePosition(position: Double, duration: Double?, watched: Bool) -> Double {
        guard !watched else { return 0 }
        switch state(position: position, duration: duration) {
        case .resumable(let seconds): return seconds
        case .unavailable: return position.isFinite ? max(0, position) : 0 // Existing checkpoint; do not discard on failed duration probe.
        case .beginning, .completed: return 0
        }
    }
    func isCompleted(position: Double, duration: Double?) -> Bool { state(position: position, duration: duration) == .completed }
}

enum NextEpisodePolicy {
    static let remainingKey = "lucent.player.nextEpisodeRemainingPercent"
    static let defaultRemaining = 5

    static func shouldPrompt(position: Double, duration: Double, credits: [Range<Double>], remaining: Int) -> Bool {
        if !credits.isEmpty {
            return credits.contains { $0.contains(position) }
        }
        return shouldPrompt(position: position, duration: duration, inCredits: false, remaining: remaining)
    }

    static func shouldPrompt(position: Double, duration: Double, inCredits: Bool, remaining: Int) -> Bool {
        guard position.isFinite, position > 0 else { return false }
        if inCredits { return true }
        guard duration.isFinite, duration > 0, position < duration else { return false }
        return position >= duration * Double(100 - min(20, max(1, remaining))) / 100
    }

    static func nextIndex(in order: [(Int, Int)], after current: (Int, Int)) -> Int? {
        order.firstIndex { $0 > current && $0.1 > 0 }
    }
}

import SwiftUI
struct PlaybackProgressSettings: View {
    @AppStorage(PlaybackProgressPolicy.minimumKey) private var minimum = 5.0
    @AppStorage(PlaybackProgressPolicy.completionKey) private var completed = 90.0
    @AppStorage("lucent.player.continuousPlayback") private var continuous = true
    @AppStorage("lucent.player.nextEpisodePrompt") private var nextPrompt = true
    @AppStorage(NextEpisodePolicy.remainingKey) private var remaining = NextEpisodePolicy.defaultRemaining
    var body: some View {
        Form {
            Section {
                LucentSettingsPicker("开始记忆进度", selection: $minimum, value: Text("\(Int(minimum))%"), prefersInitialFocus: true) {
                    ForEach([0.0, 1, 2, 3, 5, 10], id: \.self) { Text("\(Int($0))%").tag($0) }
                }
                .tvSettingHelp("开始记忆进度", "低于开始比例时不保存续播点。")
                LucentSettingsPicker("视为播放完成", selection: $completed, value: Text("\(Int(completed))%")) {
                    ForEach([80.0, 85, 90, 95, 98], id: \.self) { Text("\(Int($0))%").tag($0) }
                }
                .tvSettingHelp("视为播放完成", "达到完成比例后标记为已看完，下次从头播放。")
            } footer: { TVSettingsFormFooter("低于开始比例时不保存续播点；达到完成比例后标记已看完，下次从头播放。") }
            Section {
                Toggle("连续播放下一集", isOn: $continuous)
                Toggle("片尾提示下一集", isOn: $nextPrompt)
                if nextPrompt {
                    LucentSettingsPicker("未识别片尾时的剩余比例", selection: $remaining, value: Text("\(remaining)%")) {
                        ForEach([1, 2, 3, 5, 10, 15, 20], id: \.self) { Text("\($0)%").tag($0) }
                    }
                }
            } footer: { TVSettingsFormFooter("优先按片尾开始时间提示。没有片尾标记时使用剩余比例。") }
        }
            .modifier(LucentSettingsPageStyle())
        .navigationTitle("进度记忆")
        .lucentNavigationTitleStyle()
    }
}
