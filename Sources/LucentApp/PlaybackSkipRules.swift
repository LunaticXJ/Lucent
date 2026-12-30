import Foundation

enum PlaybackSkipRules {
    static func parseTime(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        let numbers = parts.compactMap { Double($0) }
        guard numbers.count == parts.count, numbers.allSatisfy(\.isFinite),
              numbers.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        let seconds = numbers.reduce(0) { $0 * 60 + $1 }
        return seconds > 0 ? seconds : nil
    }
    static func resolved(server: [PlaybackSegment], introEnd: Double?, creditsStart: Double?,
                         creditsDuration: Double?, duration: Double) -> [PlaybackSegment] {
        var result = server
        if let introEnd, introEnd.isFinite, introEnd > 0 {
            result.removeAll { $0.kind == .intro }
            result.append(.init(kind: .intro, start: 0, end: introEnd))
        }
        if let creditsDuration, creditsDuration.isFinite, creditsDuration > 0, duration > creditsDuration {
            result.removeAll { $0.kind == .credits }
            result.append(.init(kind: .credits, start: duration - creditsDuration, end: duration))
        } else if let creditsStart, creditsStart.isFinite, creditsStart > 0, duration > creditsStart {
            result.removeAll { $0.kind == .credits }
            result.append(.init(kind: .credits, start: creditsStart, end: duration))
        }
        return result.filter {
            $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start &&
            (duration <= 0 || ($0.end <= duration && $0.end - $0.start < duration))
        }.sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
    }
    static func active(in segments: [PlaybackSegment], at time: Double) -> PlaybackSegment? {
        guard time.isFinite else { return nil }
        return segments.first { time >= max(0.5, $0.start) && time < $0.end - 0.5 }
    }
}

struct MobileSkipRule: Codable, Equatable {
    enum Mode: String, Codable { case automatic, prompt, off }
    var mode: Mode = .prompt
    static func defaultMode(_ key: String) -> Mode {
        if let raw = UserDefaults.standard.string(forKey: key), let mode = Mode(rawValue: raw) { return mode }
        return UserDefaults.standard.bool(forKey: "lucent.autoSkipSegments") ? .automatic : .prompt
    }
    var manual = false
    var start: Double = 0
    var end: Double?
    var fromEnd = false

    func absolute(_ duration: Double) -> Self {
        guard fromEnd else { return self }
        var copy = self
        copy.start = duration - start
        copy.end = end.map { duration - $0 }
        copy.fromEnd = false
        return copy
    }

    func valid(_ duration: Double) -> Bool {
        let stop = end ?? duration
        return start.isFinite && stop.isFinite && start >= 0 && start < stop &&
            stop <= duration && stop - start < duration
    }
}

struct MobileSkipProfile: Codable, Equatable {
    var intro = MobileSkipRule()
    var credits = MobileSkipRule()

    struct Season: Codable {
        let match: SeasonSkipRule
        let profile: MobileSkipProfile
    }

    static func load(_ item: MediaItem, legacy: MediaItem, automatic: Bool) -> Self {
        let defaults = UserDefaults.standard
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: "lucent.skip.item.\(item.id)"),
           let value = try? decoder.decode(Self.self, from: data) { return value }
        if let rule = seasons.last(where: { $0.match.matches(item) }) { return rule.profile }
        var result = Self()
        let fallback: MobileSkipRule.Mode = automatic ? .automatic : .prompt
        result.intro.mode = defaults.string(forKey: "lucent.skip.introMode").flatMap(MobileSkipRule.Mode.init(rawValue:)) ?? fallback
        result.credits.mode = defaults.string(forKey: "lucent.skip.creditsMode").flatMap(MobileSkipRule.Mode.init(rawValue:)) ?? fallback
        if let end = legacy.skipIntroEnd {
            result.intro.manual = true
            result.intro.end = end
        }
        if let tail = legacy.skipCreditsDuration {
            result.credits.manual = true
            result.credits.fromEnd = true
            result.credits.start = tail
        } else if let start = legacy.skipCreditsStart {
            result.credits.manual = true
            result.credits.start = start
        }
        return result
    }

    static var seasons: [Season] {
        guard let data = UserDefaults.standard.data(forKey: "lucent.skip.seasons") else { return [] }
        return (try? JSONDecoder().decode([Season].self, from: data)) ?? []
    }

    func store(_ item: MediaItem, season: Bool, duration: Double) -> Self {
        let defaults = UserDefaults.standard
        let key = "lucent.skip.item.\(item.id)"
        if season, let match = SeasonSkipRule(item, introEnd: nil, creditsDuration: nil) {
            var value = self
            if credits.manual && !credits.fromEnd {
                value.credits.fromEnd = true
                value.credits.start = duration - credits.start
                value.credits.end = credits.end.map { duration - $0 }
            }
            var rules = Self.seasons.filter { !$0.match.matches(item) }
            rules.append(Season(match: match, profile: value))
            defaults.set(try? JSONEncoder().encode(rules), forKey: "lucent.skip.seasons")
            defaults.removeObject(forKey: key)
            return value
        }
        defaults.set(try? JSONEncoder().encode(self), forKey: key)
        return self
    }
}

struct IntroDBResponse: Codable, Sendable {
    struct Range: Codable, Sendable {
        let start_ms: Double
        let end_ms: Double?
    }
    let intro: [Range]
    let credits: [Range]

    func segments(duration: Double) -> [PlaybackSegment] {
        guard duration.isFinite, duration > 0 else { return [] }
        return [(PlaybackSegment.Kind.intro, intro), (.credits, credits)].flatMap { kind, ranges in
            ranges.compactMap { range -> PlaybackSegment? in
                let start = range.start_ms / 1000
                let end = range.end_ms.map { $0 / 1000 } ?? (kind == .credits ? duration : 0)
                guard start >= 0, start < end, end <= duration, end - start < duration else { return nil }
                return PlaybackSegment(kind: kind, start: start, end: end)
            }
        }.sorted { $0.start < $1.start }
    }
}
