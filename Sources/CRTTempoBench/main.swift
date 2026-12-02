import AVFoundation
import CRTAudio
import CRTClock
import CRTCore
import Foundation

// Offline bench for the audio-detected beat clock.
//
//   swift run -c release CRTTempoBench            # synthetic scenarios with known tempo
//   swift run -c release CRTTempoBench track.wav  # print the detected tempo over a real file
//
// Audio runs through the real `AudioAnalyzerDSP` → `OnsetHistory` → `AudioBeatClockSource`
// path, with simulated time (stream seconds stand in for `systemUptime`).

let sampleRate = 48_000.0
let blockSize = 512

// MARK: - Synthetic audio

struct Section {
    var seconds: Double
    var startBPM: Double
    var endBPM: Double
    var kicks = true
    /// Beats in the bar (0-based) that carry a kick; nil means every beat (four-on-the-floor).
    var kickBeats: Set<Int>? = nil
    var snareBeats: Set<Int> = []
    var offbeatHats = true
    /// A bass note on beat 1 of each bar (house / techno bassline accent).
    var bassOnOne = false
}

struct Scenario {
    var name: String
    var sections: [Section]
    /// Seconds in which a non-locked or wrong reading is expected (e.g. right after a tempo cut).
    var settleWindows: [ClosedRange<Double>] = []
    /// The pattern starts on this beat of the bar, so beat 1 lands at a different point of the
    /// clock's bar each time.
    var startBeatInBar = 0
    /// Check that the clock finds beat 1 of the bar (from `downbeatCheckFrom` seconds on).
    var downbeatCheckFrom: Double? = nil
}

/// Renders a scenario and returns samples plus the true beat times and tempo at each beat.
func render(_ scenario: Scenario) -> (samples: [Float], beats: [(time: Double, bpm: Double, audible: Bool, beatInBar: Int)]) {
    let total = scenario.sections.reduce(0) { $0 + $1.seconds }
    var out = [Float](repeating: 0, count: Int(total * sampleRate))
    var beats: [(Double, Double, Bool, Int)] = []
    var rng = SystemRandomNumberGenerator()

    func addKick(at t: Double) {
        let start = Int(t * sampleRate)
        var phase = 0.0
        for i in 0..<Int(0.18 * sampleRate) where start + i < out.count {
            let tt = Double(i) / sampleRate
            let freq = 50 + 110 * exp(-tt * 30)
            phase += 2 * .pi * freq / sampleRate
            out[start + i] += Float(sin(phase) * exp(-tt * 18) * 0.9)
        }
    }
    func addNoise(at t: Double, seconds: Double, decay: Double, gain: Float, highpass: Bool) {
        let start = Int(t * sampleRate)
        var prev: Float = 0
        for i in 0..<Int(seconds * sampleRate) where start + i < out.count {
            let n = Float.random(in: -1...1, using: &rng)
            let v = highpass ? n - prev : n
            prev = n
            out[start + i] += v * gain * Float(exp(-Double(i) / sampleRate * decay))
        }
    }

    func addBass(at t: Double, seconds: Double) {
        let start = Int(t * sampleRate)
        for i in 0..<Int(seconds * sampleRate) where start + i < out.count {
            let tt = Double(i) / sampleRate
            let env = min(1, tt * 200) * exp(-tt * 1.5)
            out[start + i] += Float(sin(2 * .pi * 55 * tt) * env * 0.45)
        }
    }

    var t0 = 0.0
    var beatIndex = scenario.startBeatInBar
    for section in scenario.sections {
        // Integrate the (linearly changing) tempo beat by beat.
        var t = t0
        if let last = beats.last { t = last.0 + 60.0 / last.1 }
        while t < t0 + section.seconds {
            let progress = (t - t0) / section.seconds
            let bpm = section.startBPM + (section.endBPM - section.startBPM) * progress
            let beatInBar = beatIndex % 4
            let kickHere = section.kicks && (section.kickBeats?.contains(beatInBar) ?? true)
            if kickHere { addKick(at: t) }
            if section.snareBeats.contains(beatInBar) {
                addNoise(at: t, seconds: 0.15, decay: 25, gain: 0.35, highpass: false)
            }
            if section.offbeatHats {
                addNoise(at: t + 30.0 / bpm, seconds: 0.05, decay: 80, gain: 0.25, highpass: true)
            }
            if section.bassOnOne && beatInBar == 0 { addBass(at: t, seconds: 60.0 / bpm) }
            beats.append((t, bpm, kickHere || section.offbeatHats, beatInBar))
            beatIndex += 1
            t += 60.0 / bpm
        }
        t0 += section.seconds
    }
    // Quiet pad underneath everything, so "silence" is never digital zero.
    for i in out.indices {
        let tt = Double(i) / sampleRate
        out[i] += Float(0.05 * sin(2 * .pi * 220 * tt) + 0.03 * sin(2 * .pi * 277 * tt))
    }
    return (out, beats)
}

// MARK: - Simulation

struct Reading {
    var time: Double
    var bpm: Double
    var state: ClockSyncState
}

/// Feeds samples through the analyzer and clock, calling `update` every 0.25 s of stream time.
func simulate(samples: [Float], onReading: (Reading, AudioBeatClockSource) -> Void) -> AudioBeatClockSource {
    let history = OnsetHistory()
    let features = BeatFeatureHistory()
    let dsp = AudioAnalyzerDSP()
    dsp.onsetHistory = history
    dsp.beatFeatures = features
    let clock = AudioBeatClockSource(history: history, features: features)
    var nextUpdate = AudioBeatClockSource.updateInterval
    var pos = 0
    samples.withUnsafeBufferPointer { buf in
        while pos < buf.count {
            let n = min(blockSize, buf.count - pos)
            let blockEnd = Double(pos + n - 1) / sampleRate
            dsp.process(samples: buf.baseAddress! + pos, count: n, sampleRate: sampleRate, timestamp: blockEnd, blockEndUptime: blockEnd)
            pos += n
            let now = Double(pos) / sampleRate
            while now >= nextUpdate {
                clock.update(now: nextUpdate)
                let snap = clock.snapshot(at: nextUpdate)
                onReading(Reading(time: nextUpdate, bpm: snap.bpm, state: snap.syncState), clock)
                nextUpdate += AudioBeatClockSource.updateInterval
            }
        }
    }
    return clock
}

func runScenario(_ scenario: Scenario) -> Bool {
    let (samples, beats) = render(scenario)
    var readings: [Reading] = []
    // Phase error per true beat, measured against the clock's position at that moment.
    var phaseErrors: [(time: Double, ms: Double)] = []
    var beatCursor = 0
    /// Clock's beat-in-bar at each true beat 1.
    var barAtOne: [(time: Double, beatInBar: Int)] = []

    _ = simulate(samples: samples) { reading, clock in
        readings.append(reading)
        // Evaluate beats that happened during the last update interval.
        while beatCursor < beats.count, beats[beatCursor].time <= reading.time {
            let beat = beats[beatCursor]
            let pos = clock.snapshot(at: beat.time).beatPosition
            let err = pos - pos.rounded()
            phaseErrors.append((beat.time, err * 60.0 / beat.bpm * 1000))
            if beat.beatInBar == 0 {
                barAtOne.append((beat.time, clock.snapshot(at: beat.time + 0.03).beatInBar))
            }
            beatCursor += 1
        }
    }

    func trueBPM(at t: Double) -> Double {
        beats.last { $0.time <= t }?.bpm ?? beats.first!.bpm
    }
    func inSettle(_ t: Double) -> Bool { scenario.settleWindows.contains { $0.contains(t) } }

    let lockTime = readings.first {
        $0.state == .locked && abs($0.bpm - trueBPM(at: $0.time)) < 0.5
    }?.time

    let afterLock = readings.filter { lockTime != nil && $0.time > lockTime! + 1 && !inSettle($0.time) }
    let bpmErrors = afterLock.map { abs($0.bpm - trueBPM(at: $0.time)) }
    let maxBPMError = bpmErrors.max() ?? .infinity
    let phaseAfter = phaseErrors.filter { lockTime != nil && $0.time > lockTime! + 2 && !inSettle($0.time) }
    let meanPhase = phaseAfter.isEmpty ? .nan : phaseAfter.map(\.ms).reduce(0, +) / Double(phaseAfter.count)
    let maxAbsPhase = phaseAfter.map { abs($0.ms) }.max() ?? .nan

    var pass = lockTime != nil && lockTime! <= 6 && maxBPMError < 1.0 && maxAbsPhase < 40
    var downbeatText = ""
    if let from = scenario.downbeatCheckFrom {
        let checked = barAtOne.filter { $0.time >= from }
        let right = checked.filter { $0.beatInBar == 0 }.count
        // When beat 1 was first right and stayed right.
        let foundAt = barAtOne.indices.first { i in barAtOne[i...].allSatisfy { $0.beatInBar == 0 } }.map { barAtOne[$0].time }
        downbeatText = String(format: "  beat 1: %d/%d bars right, found %@", right, checked.count,
                              foundAt.map { String(format: "at %.1fs", $0) } ?? "never")
        pass = pass && !checked.isEmpty && right == checked.count
    }
    let lockText = lockTime.map { String(format: "%.2fs", $0) } ?? "never"
    print(String(format: "%@ %-34@ lock %@  max|Δbpm| %.2f  phase mean %+.1fms  max|phase| %.1fms%@",
                 pass ? "PASS" : "FAIL", scenario.name as NSString, lockText as NSString,
                 maxBPMError, meanPhase, maxAbsPhase, downbeatText as NSString))
    if !pass || CommandLine.arguments.contains("-v") {
        var lastLine = ""
        for r in readings where Int(r.time * 4) % 4 == 0 {
            let window = phaseErrors.filter { $0.time > r.time - 1 && $0.time <= r.time }.map(\.ms)
            let worst = window.max { abs($0) < abs($1) } ?? .nan
            let line = String(format: "    t=%5.1fs  true %6.2f  clock %6.2f  %-8@ phase %+6.1fms",
                              r.time, trueBPM(at: r.time), r.bpm, r.state.rawValue as NSString, worst)
            if line != lastLine { print(line) }
            lastLine = line
        }
    }
    return pass
}

// MARK: - Real files

func runFile(_ path: String) throws {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: file.fileFormat.sampleRate, channels: file.fileFormat.channelCount, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    let channels = Int(format.channelCount)
    var mono = [Float](repeating: 0, count: Int(buffer.frameLength))
    for c in 0..<channels {
        let data = buffer.floatChannelData![c]
        for i in mono.indices { mono[i] += data[i] / Float(channels) }
    }
    print("\(path) (\(Int(format.sampleRate)) Hz, \(String(format: "%.0f", Double(mono.count) / format.sampleRate))s)")
    if CommandLine.arguments.contains("--sections") {
        printSections(samples: mono, fileRate: format.sampleRate)
    } else {
        _ = simulateFile(samples: mono, fileRate: format.sampleRate)
    }
}

/// `--trace=START-END` (seconds) with `--sections`: analyzer values every 50 ms in that range.
let traceRange: ClosedRange<Double>? = {
    guard let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--trace=") }) else { return nil }
    let parts = arg.dropFirst("--trace=".count).split(separator: "-").compactMap { Double($0) }
    return parts.count == 2 ? parts[0]...parts[1] : nil
}()

/// `--sections`: prints each musical-section change (held ≥ 0.5 s, to skip flicker) and every
/// drop the analyzer fires, for checking drop detection on real tracks.
func printSections(samples: [Float], fileRate: Double) {
    let dsp = AudioAnalyzerDSP()
    var pos = 0
    var lastDropImpulse: Float = 0
    var drops: [Double] = []
    var shown: MusicalSection?
    var candidate: MusicalSection?
    var candidateSince = 0.0
    var changes = 0
    var lastRaw: MusicalSection?
    var timeIn: [MusicalSection: Double] = [:]
    samples.withUnsafeBufferPointer { buf in
        while pos < buf.count {
            let n = min(blockSize, buf.count - pos)
            dsp.process(samples: buf.baseAddress! + pos, count: n, sampleRate: fileRate, timestamp: 0, blockEndUptime: 0)
            pos += n
            let t = Double(pos) / fileRate
            let snap = dsp.latestSnapshot
            // Rising edge: the impulse is set to 1 on a hop and decays by 0.94 per hop after, so it
            // can already be below 1 by the end of the block it fired in.
            if snap.dropImpulse > 0.8 && snap.dropImpulse > lastDropImpulse + 0.2 {
                drops.append(t)
                print(String(format: "  %6.1fs  DROP", t))
            }
            lastDropImpulse = snap.dropImpulse
            if let prev = lastRaw, prev != snap.section { changes += 1 }
            lastRaw = snap.section
            timeIn[snap.section, default: 0] += Double(n) / fileRate
            if let range = traceRange, range.contains(t), Int(t * 20) != Int((t - Double(n) / fileRate) * 20) {
                let d = dsp.dropDebug
                print(String(format: "    t=%6.2f %-9@ bass %.2f short %.2f long %.2f kick %.2f | quiet %.1fs b1 %.2f b30 %.2f %@ drop %.2f",
                             t, "\(snap.section)" as NSString, d.bassEnergy, d.shortBass, d.longBass, d.kickEnv,
                             d.quietSeconds, d.bass1s, d.bass30s, d.armed ? "ARMED" : "-", snap.dropImpulse))
            }
            if snap.section != candidate {
                candidate = snap.section
                candidateSince = t
            } else if snap.section != shown, t - candidateSince >= 0.5 {
                shown = snap.section
                print(String(format: "  %6.1fs  %@", candidateSince, "\(snap.section)" as NSString))
            }
        }
    }
    let minutes = Double(samples.count) / fileRate / 60
    print(String(format: "  drops: %d   section changes: %d (%.1f/min)", drops.count, changes, Double(changes) / minutes))
    print("  time in section: " + MusicalSection.allCases.map {
        String(format: "%@ %.0f%%", "\($0)" as NSString, 100 * (timeIn[$0] ?? 0) / (Double(samples.count) / fileRate))
    }.joined(separator: ", "))
}

func simulateFile(samples: [Float], fileRate: Double) -> AudioBeatClockSource {
    let history = OnsetHistory()
    let features = BeatFeatureHistory()
    let dsp = AudioAnalyzerDSP()
    dsp.onsetHistory = history
    dsp.beatFeatures = features
    let clock = AudioBeatClockSource(history: history, features: features)
    var nextUpdate = 1.0
    var pos = 0
    samples.withUnsafeBufferPointer { buf in
        while pos < buf.count {
            let n = min(blockSize, buf.count - pos)
            let blockEnd = Double(pos + n - 1) / fileRate
            dsp.process(samples: buf.baseAddress! + pos, count: n, sampleRate: fileRate, timestamp: blockEnd, blockEndUptime: blockEnd)
            pos += n
            let now = Double(pos) / fileRate
            while now >= nextUpdate {
                for _ in 0..<4 { clock.update(now: nextUpdate) }
                let snap = clock.snapshot(at: nextUpdate)
                let est = clock.lastEstimate
                let db = clock.lastDownbeat
                print(String(format: "  t=%6.1fs  clock %6.2f bpm  %-8@  raw %6.2f  conf %.2f  beat %d  downbeat %@",
                             nextUpdate, snap.bpm, snap.syncState.rawValue as NSString,
                             est?.bpm ?? 0, est?.confidence ?? 0, snap.beatInBar + 1,
                             (db.map { String(format: "shift %d conf %.2f", $0.shift, $0.confidence) } ?? "-") as NSString))
                nextUpdate += 1.0
            }
        }
    }
    return clock
}

// MARK: - Main

let fileArgs = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
if !fileArgs.isEmpty {
    for path in fileArgs { try runFile(path) }
    exit(0)
}

let scenarios: [Scenario] = [
    Scenario(name: "128 four-on-the-floor", sections: [Section(seconds: 20, startBPM: 128, endBPM: 128)]),
    Scenario(name: "150 four-on-the-floor", sections: [Section(seconds: 20, startBPM: 150, endBPM: 150)]),
    Scenario(name: "122 kick + snare 2/4", sections: [Section(seconds: 20, startBPM: 122, endBPM: 122, snareBeats: [1, 3])]),
    Scenario(name: "140 half-time (kick 1, snare 3)", sections: [
        Section(seconds: 20, startBPM: 140, endBPM: 140, kickBeats: [0], snareBeats: [2], offbeatHats: true),
    ]),
    Scenario(name: "85 hip-hop (kick 1+3, snare 2+4)", sections: [
        Section(seconds: 20, startBPM: 85, endBPM: 85, kickBeats: [0, 2], snareBeats: [1, 3], offbeatHats: true),
    ]),
    Scenario(name: "cut 128 → 85", sections: [
        Section(seconds: 15, startBPM: 128, endBPM: 128),
        Section(seconds: 15, startBPM: 85, endBPM: 85, kickBeats: [0, 2], snareBeats: [1, 3]),
    ], settleWindows: [15...21]),
    Scenario(name: "cut 128 → 150", sections: [
        Section(seconds: 15, startBPM: 128, endBPM: 128),
        Section(seconds: 15, startBPM: 150, endBPM: 150),
    ], settleWindows: [15...21]),
    Scenario(name: "breakdown (8s no kick/hats) at 126", sections: [
        Section(seconds: 12, startBPM: 126, endBPM: 126),
        Section(seconds: 8, startBPM: 126, endBPM: 126, kicks: false, offbeatHats: false),
        Section(seconds: 10, startBPM: 126, endBPM: 126),
    ], settleWindows: [12...22]),
    Scenario(name: "pitch drift 126 → 129 over 30s", sections: [Section(seconds: 30, startBPM: 126, endBPM: 129)]),
] + (0..<4).map { start in
    // House: kick on every beat, clap on 2 and 4, bass note on 1. Beat 1 must be found from any
    // starting point of the bar.
    Scenario(name: "beat 1: house, starts on beat \(start + 1)",
             sections: [Section(seconds: 30, startBPM: 124, endBPM: 124, snareBeats: [1, 3], bassOnOne: true)],
             startBeatInBar: start, downbeatCheckFrom: 20)
} + [
    // Techno without a clap: only the bass accent on 1.
    Scenario(name: "beat 1: techno, bass on 1 only",
             sections: [Section(seconds: 30, startBPM: 132, endBPM: 132, bassOnOne: true)],
             startBeatInBar: 2, downbeatCheckFrom: 20),
]

var failures = 0
for s in scenarios where !runScenario(s) { failures += 1 }
print(failures == 0 ? "all scenarios passed" : "\(failures) scenario(s) failed")
exit(failures == 0 ? 0 : 1)
