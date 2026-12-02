@testable import CRTCore
import Foundation
import Testing

@Suite struct AutopilotTests {
    struct Hit: Equatable {
        let fx: PunchInFXKind
        let startBeat: Double
        let strength: Float
    }

    /// Runs autopilot at 16 steps per beat through `beats` beats. `section` gives the song
    /// section at each beat position. Returns each hit with the beat it started on, plus
    /// how long each one lasted.
    static func run(
        beats: Double,
        settings: AutopilotSettings = AutopilotSettings(enabled: true),
        pool: [PunchInFXKind] = PunchInFXKind.defaultPadLayout,
        energy: Float = 0.6,
        manualHitAt: Double? = nil,
        section: (Double) -> MusicalSection = { _ in .groove }
    ) -> (hits: [Hit], lengths: [Double]) {
        var autopilot = Autopilot(seed: 42)
        var beat = BeatSnapshot.initial
        var audio = AudioAnalysisSnapshot.zero
        audio.isSilent = false
        audio.energy = energy
        var hits: [Hit] = []
        var lengths: [Double] = []
        var current: (fx: PunchInFXKind, start: Double)?
        var manualDone = false
        let step = 1.0 / 16
        var position = 0.0
        while position < beats {
            beat.beatPosition = position
            beat.beatInBar = Int(position) % 4
            audio.section = section(position)
            if let at = manualHitAt, position >= at, !manualDone {
                autopilot.noteManualHit()
                manualDone = true
            }
            autopilot.step(beat: beat, audio: audio, settings: settings, pool: pool)
            let now = autopilot.active
            if now?.fx != current?.fx || (now != nil && current == nil) {
                if let c = current { lengths.append(position - c.start) }
                if let n = now {
                    hits.append(Hit(fx: n.fx, startBeat: position, strength: n.strength))
                    current = (n.fx, position)
                } else {
                    current = nil
                }
            }
            position += step
        }
        return (hits, lengths)
    }

    @Test func offDoesNothing() {
        let off = Self.run(beats: 64, settings: AutopilotSettings(enabled: false))
        #expect(off.hits.isEmpty)
    }

    @Test func grooveHitsLandOnBarLinesEveryFewBars() {
        let mid = Self.run(beats: 128).hits
        #expect(!mid.isEmpty)
        for hit in mid {
            #expect(hit.startBeat == hit.startBeat.rounded(), "starts on a beat")
            #expect(Int(hit.startBeat) % 16 == 0, "mid: on every 4th bar line, got beat \(hit.startBeat)")
            #expect(!AutopilotSettings.defaultExcluded.contains(hit.fx))
        }
        let low = Self.run(beats: 128, settings: AutopilotSettings(enabled: true, amount: .low)).hits
        let high = Self.run(beats: 128, settings: AutopilotSettings(enabled: true, amount: .high)).hits
        #expect(low.count < mid.count && mid.count < high.count)
        // Never the same effect twice in a row.
        for (a, b) in zip(high, high.dropFirst()) { #expect(a.fx != b.fx) }
    }

    @Test func dropLandsWithABigHitForABar() {
        // Groove until beat 33.5, then the drop.
        let result = Self.run(beats: 48) { $0 < 33.5 ? .groove : .drop }
        let drop = try? #require(result.hits.first { $0.startBeat == 34 })
        #expect(drop != nil)
        if let drop {
            #expect(Autopilot.bigHits.contains(drop.fx))
            #expect(drop.strength >= 0.85)
        }
    }

    @Test func buildupStuttersInTheLastBarOfThePhrase() {
        let hits = Self.run(beats: 16) { _ in .buildup }.hits
        // Bar 3 (beats 12-15): 1/8 on beats 12-13, 1/16 on 14-15; nothing earlier.
        #expect(hits.map(\.startBeat) == [12, 14])
        #expect(hits.map(\.fx) == [.beatStutterEighth, .beatStutterSixteenth])
    }

    @Test func breakdownStaysCalm() {
        let hits = Self.run(beats: 64) { _ in .breakdown }.hits
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { Autopilot.calmHits.contains($0.fx) && $0.strength <= 0.55 })
        let low = Self.run(beats: 64, settings: AutopilotSettings(enabled: true, amount: .low)) { _ in .breakdown }
        #expect(low.hits.isEmpty)
    }

    @Test func manualHitPausesForFourBars() {
        // Mid amount fires on beats 0, 16, 32, ... A manual hit at beat 10 pauses until 26,
        // so the hit at 16 is skipped and the next one is at 32.
        let hits = Self.run(beats: 40, manualHitAt: 10).hits
        #expect(hits.map(\.startBeat) == [0, 32])
    }

    @Test func respectsTheExcludedEffects() {
        let onlyExcluded = Self.run(beats: 128, pool: [.beatStrobe, .blackout])
        #expect(onlyExcluded.hits.isEmpty)
        var settings = AutopilotSettings(enabled: true, amount: .high)
        settings.excluded.insert(.crtOverdrive)
        let hits = Self.run(beats: 128, settings: settings).hits
        #expect(!hits.contains { $0.fx == .crtOverdrive || $0.fx == .beatStrobe || $0.fx == .blackout })
    }

    @Test func settingsDecodeFromOldPresets() throws {
        let preset = try JSONDecoder().decode(ShowPreset.self, from: Data(#"{"name":"old"}"#.utf8))
        #expect(preset.autopilot == AutopilotSettings())
        #expect(!preset.autopilot.enabled)
        var saved = ShowPreset()
        saved.autopilot = AutopilotSettings(enabled: true, amount: .high, excluded: [.code])
        let round = try JSONDecoder().decode(ShowPreset.self, from: JSONEncoder().encode(saved))
        #expect(round.autopilot == saved.autopilot)
    }
}
