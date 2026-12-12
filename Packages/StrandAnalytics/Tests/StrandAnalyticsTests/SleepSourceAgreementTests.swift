import Foundation
import XCTest
@testable import StrandAnalytics

final class SleepSourceAgreementTests: XCTestCase {
    private let base: TimeInterval = 1_700_000_000
    private var hour: TimeInterval { 3600 }

    private func window(_ startHours: Double, _ endHours: Double) -> SleepSourceAgreement.Window {
        SleepSourceAgreement.Window(start: base + startHours * hour, end: base + endHours * hour)!
    }

    func testIdenticalWindowsAgreeExactly() {
        let primary = window(0, 8)
        let r = SleepSourceAgreement.evaluate(primary: primary, other: primary)
        XCTAssertEqual(r.onsetDiffMinutes, 0, accuracy: 1e-12)
        XCTAssertEqual(r.wakeDiffMinutes, 0, accuracy: 1e-12)
        XCTAssertEqual(r.durationDiffMinutes, 0, accuracy: 1e-12)
        XCTAssertEqual(r.overlapMinutes, 480, accuracy: 1e-12)
        XCTAssertEqual(r.unionMinutes, 480, accuracy: 1e-12)
        XCTAssertEqual(r.overlapFractionOfUnion, 1, accuracy: 1e-12)
        XCTAssertEqual(r.overlapFractionOfPrimary, 1, accuracy: 1e-12)
        XCTAssertEqual(r.overlapFractionOfOther, 1, accuracy: 1e-12)
    }

    func testLaterShorterOtherWindow() {
        // Primary 8h; other starts 30 min later and ends 30 min earlier (7h).
        let primary = window(0, 8)
        let other = window(0.5, 7.5)
        let r = SleepSourceAgreement.evaluate(primary: primary, other: other)
        XCTAssertEqual(r.onsetDiffMinutes, 30, accuracy: 1e-12)
        XCTAssertEqual(r.wakeDiffMinutes, -30, accuracy: 1e-12)
        XCTAssertEqual(r.durationDiffMinutes, -60, accuracy: 1e-12)
        XCTAssertEqual(r.overlapMinutes, 420, accuracy: 1e-12)
        XCTAssertEqual(r.unionMinutes, 480, accuracy: 1e-12)
        XCTAssertEqual(r.overlapFractionOfUnion, 0.875, accuracy: 1e-12)
        XCTAssertEqual(r.overlapFractionOfPrimary, 0.875, accuracy: 1e-12)
        XCTAssertEqual(r.overlapFractionOfOther, 1, accuracy: 1e-12)
    }

    func testNonOverlappingWindows() {
        let primary = window(0, 8)
        let other = window(9, 17)
        let r = SleepSourceAgreement.evaluate(primary: primary, other: other)
        XCTAssertEqual(r.overlapMinutes, 0, accuracy: 1e-12)
        XCTAssertEqual(r.unionMinutes, 1020, accuracy: 1e-12)
        XCTAssertEqual(r.overlapFractionOfUnion, 0, accuracy: 1e-12)
        XCTAssertEqual(r.overlapFractionOfPrimary, 0, accuracy: 1e-12)
        XCTAssertEqual(r.overlapFractionOfOther, 0, accuracy: 1e-12)
    }

    func testInvalidWindowsCannotBeBuilt() {
        XCTAssertNil(SleepSourceAgreement.Window(start: base, end: base))
        XCTAssertNil(SleepSourceAgreement.Window(start: base + hour, end: base))
    }

    func testBestMatchPicksGreatestOverlap() {
        let primary = window(0, 8)
        let far = window(20, 28)
        let near = window(1, 7)
        let match = SleepSourceAgreement.bestMatch(for: primary, in: [far, near])
        let m = try! XCTUnwrap(match)
        XCTAssertEqual(m.window, near)
        XCTAssertEqual(m.result.overlapMinutes, 360, accuracy: 1e-12)
        XCTAssertNil(SleepSourceAgreement.bestMatch(for: primary, in: []))
    }
}
