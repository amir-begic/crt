@testable import CRTClock
import CRTCore
import Foundation
import Testing

@Suite struct AbletonLinkClockSourceTests {
    @Test func snapshotDerivesPhasesFromLinkBeat() {
        let snap = AbletonLinkClockSource.makeSnapshot(bpm: 124, beatPosition: 9.25, peers: 2, hostTime: 5)
        #expect(snap.bpm == 124)
        #expect(abs(snap.beatPhase - 0.25) < 1e-9)
        #expect(abs(snap.barPhase - 1.25 / 4) < 1e-9)
        #expect(snap.beatInBar == 1)
        #expect(snap.peersConnected == 2)
        #expect(snap.source == .abletonLink)
    }

    @Test func negativeBeatsWrapIntoRange() {
        // Link reports negative beats right after joining a session (before beat 0).
        let snap = AbletonLinkClockSource.makeSnapshot(bpm: 128, beatPosition: -0.5, peers: 1, hostTime: 0)
        #expect(abs(snap.beatPhase - 0.5) < 1e-9)
        #expect(snap.beatInBar == 3)
        #expect(abs(snap.barPhase - 3.5 / 4) < 1e-9)
    }

    @Test func withoutPeersFallsBackToInternalClock() {
        let source = AbletonLinkClockSource()
        source.setManualBPM(100)
        let snap = source.snapshot(at: ProcessInfo.processInfo.systemUptime)
        #expect(snap.peersConnected == 0)
        #expect(snap.source == .abletonLink)
        #expect(snap.bpm == 100)
    }
}
