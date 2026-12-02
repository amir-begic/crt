@testable import CRTCore
import Foundation
import Testing

@Suite struct LookAutopilotTests {
    struct Change: Equatable {
        let action: LookAutopilotAction
        let bar: Double
    }

    /// Runs clip/scene autopilot at 16 steps per beat through `bars` bars. `section` gives the
    /// song section at each bar position. The current clip follows autopilot's clip switches.
    static func run(
        bars: Double,
        settings: AutopilotSettings = AutopilotSettings(enabled: true),
        clipPads: [Int] = [0, 1, 2, 3],
        scenePads: [Int] = [0, 1, 2],
        manualChangeAtBar: Double? = nil,
        section: (Double) -> MusicalSection = { _ in .groove }
    ) -> [Change] {
        var autopilot = LookAutopilot(seed: 7)
        var beat = BeatSnapshot.initial
        beat.isPlaying = true
        var audio = AudioAnalysisSnapshot.zero
        audio.isSilent = false
        var changes: [Change] = []
        var currentClip: Int? = clipPads.first
        var manualDone = false
        let step = 1.0 / 16
        var position = 0.0
        while position < bars * 4 {
            beat.beatPosition = position
            beat.beatInBar = Int(position) % 4
            audio.section = section(position / 4)
            if let at = manualChangeAtBar, position / 4 >= at, !manualDone {
                autopilot.noteManualChange()
                manualDone = true
            }
            if let action = autopilot.step(beat: beat, audio: audio, settings: settings, clipPads: clipPads,
                                           scenePads: scenePads, currentClip: currentClip) {
                changes.append(Change(action: action, bar: position / 4))
                if case .switchClip(let pad) = action { currentClip = pad }
            }
            position += step
        }
        return changes
    }

    static func clips(_ changes: [Change]) -> [Int] {
        changes.compactMap { if case .switchClip(let p) = $0.action { return p } else { return nil } }
    }

    static func scenes(_ changes: [Change]) -> [Change] {
        changes.filter { if case .recallScene = $0.action { return true } else { return false } }
    }

    @Test func offDoesNothing() {
        #expect(Self.run(bars: 128, settings: AutopilotSettings(enabled: false)).isEmpty)
        let switchesOff = AutopilotSettings(enabled: true, clips: false, scenes: false)
        #expect(Self.run(bars: 128, settings: switchesOff).isEmpty)
    }

    @Test func clipsChangeOnPhraseBoundaries() {
        let changes = Self.run(bars: 129)
        #expect(changes.map(\.bar) == [16, 32, 48, 64, 80, 96, 112, 128])
        #expect(changes.allSatisfy { $0.bar == $0.bar.rounded() })   // beat 1 of the bar
    }

    @Test func phraseLengthIsASetting() {
        var settings = AutopilotSettings(enabled: true)
        settings.clipEveryBars = 32
        #expect(Self.run(bars: 129, settings: settings).map(\.bar) == [32, 64, 96, 128])
    }

    @Test func everyClipIsUsedBeforeAnyRepeats() {
        let clips = Self.clips(Self.run(bars: 16 * 12 + 1, clipPads: [0, 1, 2, 3, 4]))
        #expect(clips.count == 12)
        // Never the same clip twice in a row.
        #expect(zip(clips, clips.dropFirst()).allSatisfy { $0 != $1 })
        // Shared out evenly: each clip used 2 or 3 times in 12 changes.
        let counts = Dictionary(grouping: clips, by: { $0 }).mapValues(\.count)
        #expect(counts.count == 5)
        #expect(counts.values.allSatisfy { (2...3).contains($0) })
    }

    @Test func noClipChangeDuringABuildup() {
        // Buildup over bars 12-20 covers the boundary at bar 16; the change waits for bar 20.
        let changes = Self.run(bars: 40) { bar in (12..<20).contains(bar) ? .buildup : .groove }
        #expect(changes.map(\.bar) == [20, 36])
    }

    /// Buildup, then a drop that starts at `dropBar` and (like the analyzer's) lasts a moment.
    static func dropAt(_ dropBar: Double) -> (Double) -> MusicalSection {
        { bar in
            if bar < 8 { return .groove }
            if bar < dropBar { return .buildup }
            if bar < dropBar + 0.05 { return .drop }
            return .groove
        }
    }

    @Test func sceneOnTheFirstBarOfADrop() {
        let scenes = Self.scenes(Self.run(bars: 40, section: Self.dropAt(10)))
        #expect(scenes.map(\.bar) == [10])
    }

    @Test func dropDetectedJustAfterBeatOneStillGetsItsScene() {
        // The detector fires a moment after the downbeat: the scene follows at once.
        let scenes = Self.scenes(Self.run(bars: 40, section: Self.dropAt(10.1)))
        #expect(scenes.count == 1)
        #expect(scenes.first.map { (10.1..<10.25).contains($0.bar) } == true)   // still in beat 1
    }

    @Test func dropLaterInTheBarWaitsForTheNextBar() {
        let scenes = Self.scenes(Self.run(bars: 40, section: Self.dropAt(10.5)))
        #expect(scenes.map(\.bar) == [11])
    }

    @Test func sceneAfterALongBreakdownButNotAShortDip() {
        let long = Self.run(bars: 30) { bar in (8..<16).contains(bar) ? .breakdown : .groove }
        #expect(Self.scenes(long).map(\.bar) == [16])
        let dip = Self.run(bars: 30) { bar in (8..<9).contains(bar) ? .breakdown : .groove }
        #expect(Self.scenes(dip).isEmpty)
    }

    @Test func scenesAreSpacedOut() {
        // A drop every 4 bars (a flickering section display): at most one scene per 16 bars.
        let changes = Self.run(bars: 64) { bar in bar.truncatingRemainder(dividingBy: 4) < 0.1 ? .drop : .groove }
        let bars = Self.scenes(changes).map(\.bar)
        #expect(!bars.isEmpty)
        #expect(zip(bars, bars.dropFirst()).allSatisfy { $1 - $0 >= Double(LookAutopilot.minSceneGapBars) })
    }

    @Test func aSceneRestartsTheClipPhrase() {
        // Drop at bar 10 → scene at bar 10 → next clip change 16 bars later, at 26.
        let changes = Self.run(bars: 30) { bar in (10..<10.05).contains(bar) ? .drop : .groove }
        #expect(changes.map(\.bar) == [10, 26])
    }

    @Test func noScenesSavedMeansClipsOnly() {
        let changes = Self.run(bars: 40, scenePads: []) { bar in (10..<10.05).contains(bar) ? .drop : .groove }
        #expect(Self.scenes(changes).isEmpty)
        #expect(changes.map(\.bar) == [16, 32])
    }

    @Test func manualChangePausesForAPhrase() {
        // Hand change at bar 14: no autopilot change until a full phrase later, at 30.
        let changes = Self.run(bars: 40, manualChangeAtBar: 14)
        #expect(changes.map(\.bar) == [30])
    }

    @Test func oneClipLoadedNeverSwitches() {
        #expect(Self.clips(Self.run(bars: 64, clipPads: [0])).isEmpty)
    }

    @Test func oldPresetsLoadWithEverythingOn() throws {
        let old = #"{"enabled":true,"amount":"high","excluded":["beatStrobe"]}"#
        let settings = try JSONDecoder().decode(AutopilotSettings.self, from: Data(old.utf8))
        #expect(settings.amount == .high)
        #expect(settings.punchIns && settings.clips && settings.scenes)
        #expect(settings.clipEveryBars == 16)
    }

    @Test func settingsRoundTrip() throws {
        let saved = AutopilotSettings(enabled: true, punchIns: false, clips: true, scenes: false, clipEveryBars: 32)
        let loaded = try JSONDecoder().decode(AutopilotSettings.self, from: JSONEncoder().encode(saved))
        #expect(loaded == saved)
    }
}
