import XCTest
@testable import WhoopStore

final class SleepFallbackFillTests: XCTestCase {
    private func s(_ start: Int, _ end: Int) -> CachedSleepSession {
        CachedSleepSession(startTs: start, endTs: end, efficiency: nil, restingHr: nil,
                           avgHrv: nil, stagesJSON: nil)
    }

    func testFallbackFillsOnlyEmptyNightsAndDropsItsOwnCopies() {
        let kept = [s(100, 500)]
        let garmin = [s(120, 480), s(1000, 1400), s(1001, 1390), s(1100, 1200)]
        let out = SleepMerge.fill(kept: kept, fallback: garmin)
        XCTAssertEqual(out.map { [$0.startTs, $0.endTs] }, [[100, 500], [1000, 1400]])
    }
}
