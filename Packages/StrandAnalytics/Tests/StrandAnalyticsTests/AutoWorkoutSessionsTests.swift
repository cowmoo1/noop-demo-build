import XCTest
@testable import StrandAnalytics

/// The rule behind the Today suggestion. Mirrored case for case by the Kotlin `AutoWorkoutSessionsTest`.
/// Resting 45, maximum 195: session gate 112.5 bpm, core gate 135 bpm.
final class AutoWorkoutSessionsTests: XCTestCase {

    private let t0 = 1_800_000   // on a minute boundary

    private func block(_ fromMin: Int, _ minutes: Int, _ bpm: Int) -> [(ts: Int, bpm: Int)] {
        (0..<minutes * 60).map { (ts: t0 + fromMin * 60 + $0, bpm: bpm) }
    }

    private func detect(_ hr: [(ts: Int, bpm: Int)], saved: [SavedWorkoutSpan] = [],
                        now: Int? = nil) -> [DetectedWorkout] {
        AutoWorkoutDetector.detectSessions(hr: hr, restingBpm: 45, maxHR: 195, savedSpans: saved, now: now)
    }

    /// The failure this replaced: a whole active day read as one workout.
    func testOrdinaryDaytimeHeartRateIsNotAWorkout() {
        let day = block(0, 600, 100)
        XCTAssertEqual(detect(day), [])
        XCTAssertEqual(AutoWorkoutDetector.detect(hr: day, restingBpm: 45).count, 1, "the old rule did")
    }

    func testAWorkoutInsideAnActiveDayIsFoundWithItsOwnEdges() {
        let found = detect(block(0, 120, 100) + block(120, 40, 150) + block(160, 120, 100))
        XCTAssertEqual(found, [DetectedWorkout(startSec: t0 + 120 * 60, endSec: t0 + 160 * 60 - 1,
                                               avgBpm: 150, peakBpm: 150, durationMin: 39)])
    }

    /// The other half of the failure: one logged session hid everything else that day.
    func testALoggedSessionDoesNotHideAnotherOne() {
        let hr = block(0, 30, 150) + block(30, 30, 120) + block(60, 30, 150)
        let saved = [SavedWorkoutSpan(startSec: t0, endSec: t0 + 30 * 60)]
        let found = detect(hr, saved: saved)
        XCTAssertEqual(found.map(\.startSec), [t0 + 55 * 60])
        XCTAssertEqual(detect(hr, saved: saved + [.init(startSec: t0 + 60 * 60, endSec: t0 + 90 * 60)]), [])
    }

    func testRestBetweenSetsIsBridged() {
        let sets = (0..<6).flatMap { block($0 * 7, 3, 145) + block($0 * 7 + 3, 4, 105) }
        XCTAssertEqual(detect(sets).count, 1)
    }

    func testLongRaisedTailIsTrimmed() {
        let found = detect(block(0, 30, 150) + block(30, 120, 115))
        XCTAssertEqual(found.first?.durationMin, 34, "five minutes of cool-down, not two hours")
    }

    func testTooFewCoreMinutesIsNotOffered() {
        XCTAssertEqual(detect(block(0, 20, 120) + block(20, 7, 150) + block(27, 20, 120)), [])
        XCTAssertEqual(detect(block(0, 20, 120) + block(20, 8, 150) + block(28, 20, 120)).count, 1)
    }

    func testASessionStillGoingWaits() {
        let hr = block(0, 30, 150)
        XCTAssertEqual(detect(hr, now: t0 + 31 * 60), [])
        XCTAssertEqual(detect(hr, now: t0 + 45 * 60).count, 1)
    }

    func testTraceReturnsWhatTheCardShowsAndSaysWhy() {
        let hr = block(0, 30, 150) + block(100, 5, 150)
        let (results, trace) = AutoWorkoutDetector.detectSessionsTrace(hr: hr, restingBpm: 45, maxHR: 195)
        XCTAssertEqual(results, detect(hr))
        XCTAssertTrue(trace.contains { $0.contains("dropped=tooFewCoreMinutes") })
        XCTAssertTrue(trace.contains { $0.hasSuffix("offered") })
    }

    func testLongestMissingHeartRate() {
        func minutes(_ a: Int, _ n: Int) -> [Int] { (a..<(a + n)).map { t0 + $0 * 60 } }
        func gap(_ m: [Int]) -> [Int]? {
            AutoWorkoutDetector.longestMissingHeartRate(minutes: m, from: t0, to: t0 + 600 * 60)
                .map { [($0.start - t0) / 60, ($0.end - t0) / 60] }
        }
        XCTAssertNil(gap(minutes(0, 600)))
        XCTAssertEqual(gap([]), [0, 600])
        XCTAssertEqual(gap(minutes(0, 200) + minutes(300, 300)), [200, 300])
        XCTAssertNil(gap(minutes(0, 200) + minutes(259, 341)))            // 59 minutes
        XCTAssertEqual(gap(minutes(0, 200) + minutes(260, 340)), [200, 260])
        // Eleven stray minutes cannot hold a session; twelve can.
        XCTAssertEqual(gap(minutes(0, 200) + minutes(240, 11) + minutes(300, 300)), [200, 300])
        XCTAssertNil(gap(minutes(0, 200) + minutes(240, 12) + minutes(300, 300)))
        XCTAssertEqual(gap(minutes(0, 500)), [500, 600])                  // still missing now
    }

    func testABadMaximumFallsBackAndEmptyInputIsEmpty() {
        let bad = AutoWorkoutDetector.sessionGates(restingBpm: 45, maxHR: 50)
        let none = AutoWorkoutDetector.sessionGates(restingBpm: 45, maxHR: nil)
        XCTAssertEqual(bad.core, none.core)
        XCTAssertEqual(detect([]), [])
    }
}
