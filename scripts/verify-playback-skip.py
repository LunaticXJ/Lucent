#!/usr/bin/env python3
"""Exercise production marker parsing/resolution without playback or network."""
from pathlib import Path
import subprocess, tempfile
root = Path(__file__).resolve().parents[1]
rules = (root / 'Sources/LucentApp/PlaybackSkipRules.swift').read_text()
segments = (root / 'Sources/LucentApp/PlaybackSegments.swift').read_text()
checks = r'''
struct PlaybackChapter { let index: Int; let title: String; let start: Double; var end: Double? = nil }
let windows = PlaybackSegmentClient.fromChapters([
    .init(index: 0, title: "片头", start: 15, end: 141),
    .init(index: 1, title: "片尾", start: 1146, end: 1235)
], duration: 1262)
precondition(windows.map { $0.end } == [141, 1235])
func check(_ condition: @autoclosure () -> Bool, _ name: String) { precondition(condition(), name) }
check(PlaybackSkipRules.parseTime("01:30") == 90, "minute clock")
check(PlaybackSkipRules.parseTime("1:02:03") == 3723, "hour clock")
check(PlaybackSkipRules.parseTime("90") == 90, "seconds")
for invalid in ["1:99", "1::2", "-3", "nan", "", "00:00"] { check(PlaybackSkipRules.parseTime(invalid) == nil, "reject invalid time") }
let markers = [PlaybackSegment(kind: .intro, start: 10, end: 90), PlaybackSegment(kind: .credits, start: 1600, end: 1800)]
let resolved = PlaybackSkipRules.resolved(server: markers, introEnd: 60, creditsStart: nil, creditsDuration: 120, duration: 1800)
check(resolved.count == 2 && resolved[0].start == 0 && resolved[0].end == 60, "manual intro overrides server")
check(resolved[1].start == 1680 && resolved[1].end == 1800, "tail duration is relative")
let next = PlaybackSkipRules.resolved(server: [], introEnd: 60, creditsStart: nil, creditsDuration: 120, duration: 2000)
check(next.last?.start == 1880, "different episode duration")
check(PlaybackSkipRules.active(in: resolved, at: 0) == nil, "avoid cold-open skip")
check(PlaybackSkipRules.active(in: resolved, at: 1)?.kind == .intro, "intro window")
check(PlaybackSkipRules.active(in: resolved, at: 59.9) == nil, "hide before boundary")
check(PlaybackSkipRules.resolved(server: [], introEnd: 1800, creditsStart: nil, creditsDuration: nil, duration: 1800).isEmpty, "do not skip entire film")
let emby: [[String: Any]] = [
    ["StartPositionTicks": 100_000_000, "Name": "Chapter 1", "MarkerType": "IntroStart"],
    ["StartPositionTicks": 900_000_000, "Name": "Chapter 2", "MarkerType": "IntroEnd"],
    ["StartPositionTicks": 16_800_000_000, "Name": "Chapter 3", "MarkerType": "CreditsStart"]]
let parsed = PlaybackSegmentClient.fromEmbyChapters(emby, duration: 1800)
check(parsed.contains { $0.kind == .intro && $0.start == 10 && $0.end == 90 }, "explicit Emby markers without named chapters")
check(parsed.contains { $0.kind == .credits && $0.start == 1680 }, "explicit Emby credits")
let adjacent = PlaybackSegmentClient.fromEmbyChapters([
    ["StartPositionTicks": 0, "Name": "片头"],
    ["StartPositionTicks": 9000000000, "Name": "片尾", "MarkerType": "CreditsStart"]
], duration: 1020)
check(adjacent.count == 1 && adjacent.first?.kind == .credits, "avoid skipping the story between two markers")
let chapter = PlaybackSegmentClient.fromChapters([.init(index: 1, title: "Main", start: 90), .init(index: 0, title: "Opening", start: 0)], duration: 1800)
check(chapter.count == 1 && chapter[0].end == 90, "sort chapters before deriving boundaries")
print("PASS: time parsing, manual/server precedence, per-episode credits and safe skip windows")
'''
with tempfile.TemporaryDirectory(prefix='lucent-skip-') as directory:
    path = Path(directory)/'main.swift'; path.write_text(rules.split('struct MobileSkipRule:')[0]+'\n'+segments+'\n'+checks)
    subprocess.run(['swift', '-module-cache-path', '/tmp/lucent-swift-module-cache', str(path)], check=True)

# Exercise the iOS-only rules without launching the player or changing app defaults.
mobile = rules[rules.index('struct MobileSkipRule:'):]
mobile = mobile.replace('UserDefaults.standard', 'testDefaults')
fixtures = r'''
let suite = "lucent-skip-test-\(UUID())"
let testDefaults = UserDefaults(suiteName: suite)!
defer { testDefaults.removePersistentDomain(forName: suite) }
struct MediaItem {
    let id = UUID()
    var season: Int
    var skipIntroEnd: Double?
    var skipCreditsStart: Double?
    var skipCreditsDuration: Double?
}
struct SeasonSkipRule: Codable {
    let season: Int
    init?(_ item: MediaItem, introEnd: Double?, creditsDuration: Double?) { season = item.season }
    func matches(_ item: MediaItem) -> Bool { season == item.season }
}
let first = MediaItem(season: 1)
let nextEpisode = MediaItem(season: 1)
let other = MediaItem(season: 2)
var profile = MobileSkipProfile()
profile.intro = .init(mode: .automatic, manual: true, start: 42, end: 132)
profile.credits = .init(mode: .prompt, manual: true, start: 2550, end: 2670)
_ = profile.store(first, season: true, duration: 2700)
let inherited = MobileSkipProfile.load(nextEpisode, legacy: nextEpisode, automatic: false)
check(inherited.intro == profile.intro, "intro stays absolute")
let tail = inherited.credits.absolute(3000)
check(tail.start == 2850 && tail.end == 2970, "preserve post-credits scene")
check(!inherited.credits.absolute(60).valid(60), "reject negative start")
check(MobileSkipProfile.load(other, legacy: other, automatic: false) == MobileSkipProfile(), "season isolation")
profile.credits.mode = .off
_ = profile.store(nextEpisode, season: false, duration: 2700)
check(MobileSkipProfile.load(nextEpisode, legacy: nextEpisode, automatic: false).credits.mode == .off, "episode override")
let raw = #"{"intro":[{"start_ms":228643,"end_ms":246648}],"credits":[{"start_ms":3433060,"end_ms":null}]}"#
let response = try JSONDecoder().decode(IntroDBResponse.self, from: Data(raw.utf8))
let ranges = response.segments(duration: 3600)
check(ranges.count == 2 && ranges[0].start == 228.643 && ranges[1].end == 3600, "v4 time units and open end")
check(response.segments(duration: 200).isEmpty, "reject ranges outside the cut")
print("PASS: iOS skip profile inheritance, overrides, time validation and TheIntroDB ranges")
'''
with tempfile.TemporaryDirectory(prefix='lucent-mobile-skip-') as directory:
    path = Path(directory)/'main.swift'
    path.write_text(segments.split('enum PlaybackSegmentClient')[0] + '\n' + mobile
                    + '\nfunc check(_ value: Bool, _ label: String) { precondition(value, label) }\n' + fixtures)
    subprocess.run(['swift', '-module-cache-path', '/tmp/lucent-swift-module-cache', str(path)], check=True)
