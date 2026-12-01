@testable import CRTClock
import CRTCore
import XCTest

final class AbletonLinkClockSourceTests: XCTestCase {
    func testSnapshotDerivesPhasesFromLinkBeat() {
        let snap = AbletonLinkClockSource.makeSnapshot(bpm: 124, beatPosition: 9.25, peers: 2, hostTime: 5)
        XCTAssertEqual(snap.bpm, 124)
        XCTAssertEqual(snap.beatPhase, 0.25, accuracy: 1e-9)
        XCTAssertEqual(snap.barPhase, 1.25 / 4, accuracy: 1e-9)
        XCTAssertEqual(snap.beatInBar, 1)
        XCTAssertEqual(snap.peersConnected, 2)
        XCTAssertEqual(snap.source, .abletonLink)
    }

    func testNegativeBeatsWrapIntoRange() {
        // Link reports negative beats right after joining a session (before beat 0).
        let snap = AbletonLinkClockSource.makeSnapshot(bpm: 128, beatPosition: -0.5, peers: 1, hostTime: 0)
        XCTAssertEqual(snap.beatPhase, 0.5, accuracy: 1e-9)
        XCTAssertEqual(snap.beatInBar, 3)
        XCTAssertEqual(snap.barPhase, 3.5 / 4, accuracy: 1e-9)
    }

    func testWithoutPeersFallsBackToInternalClock() {
        let source = AbletonLinkClockSource()
        source.setManualBPM(100)
        let snap = source.snapshot(at: ProcessInfo.processInfo.systemUptime)
        XCTAssertEqual(snap.peersConnected, 0)
        XCTAssertEqual(snap.source, .abletonLink)
        XCTAssertEqual(snap.bpm, 100)
    }
}
