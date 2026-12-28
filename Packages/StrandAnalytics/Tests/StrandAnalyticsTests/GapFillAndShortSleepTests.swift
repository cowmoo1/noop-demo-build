import XCTest
@testable import StrandAnalytics

final class GapFillAndShortSleepTests: XCTestCase {
    func testSecondStrapOnlyFillsUncoveredMinutes() {
        let first = [0, 1, 2, 180]
        let second = [30, 65, 66, 181, 240]
        XCTAssertEqual(StreamGapFill.fill([first, second]) { $0 }, [0, 1, 2, 65, 66, 180, 240])
    }

    /// Beats fill whole five-minute windows, and beats sharing a second keep their order.
    func testBeatsAreFilledByWholeWindowInTheirOwnOrder() {
        let own = [(ts: 10, id: 1), (ts: 10, id: 2)]
        let other = [(ts: 20, id: 3), (ts: 290, id: 4), (ts: 300, id: 9), (ts: 300, id: 8), (ts: 300, id: 7)]
        let filled = StreamGapFill.fill([own, other], bucketSeconds: StreamGapFill.beatBucketSeconds) { $0.ts }
        XCTAssertEqual(filled.map(\.id), [1, 2, 9, 8, 7])
    }

    func testSingleStreamIsUnchanged() {
        XCTAssertEqual(StreamGapFill.fill([[5, 6], []]) { $0 }, [5, 6])
    }

    private let night = (start: 0, end: 7 * 3600, restingHR: Int?.some(48))

    private func implausible(afterHours: Int, minutes: Int, hr: Int?) -> Bool {
        let start = night.end + afterHours * 3600
        return SleepStager.isImplausibleShortBlock(start: start, end: start + minutes * 60,
                                                   restingHR: hr, references: [night])
    }

    func testEveningSittingIsNotSleep() {
        XCTAssertTrue(implausible(afterHours: 11, minutes: 160, hr: 68))
    }

    func testRealNapIsKept() {
        XCTAssertFalse(implausible(afterHours: 6, minutes: 90, hr: 52))
    }

    func testBackToSleepRightAfterTheNightIsKept() {
        XCTAssertFalse(implausible(afterHours: 0, minutes: 165, hr: 60))
    }

    func testNothingToCompareWithIsKept() {
        XCTAssertFalse(SleepStager.isImplausibleShortBlock(start: 0, end: 3600, restingHR: 90, references: []))
        XCTAssertFalse(implausible(afterHours: 11, minutes: 90, hr: nil))
    }
}
