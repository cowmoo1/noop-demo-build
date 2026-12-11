import XCTest
@testable import Strand

final class SecondStrapPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

    func testNeverCollectedStrapIsDue() {
        XCTAssertEqual(SecondStrapPolicy.due(ids: ["b"], now: now, collected: [:], attempted: [:]), "b")
    }

    func testRecentlyCollectedStrapWaits() {
        XCTAssertNil(SecondStrapPolicy.due(ids: ["b"], now: now, collected: ["b": ago(3600)], attempted: [:]))
        XCTAssertEqual(SecondStrapPolicy.due(ids: ["b"], now: now,
                                             collected: ["b": ago(SecondStrapPolicy.interval)],
                                             attempted: [:]), "b")
    }

    func testFailedAttemptBacksOff() {
        XCTAssertNil(SecondStrapPolicy.due(ids: ["b"], now: now, collected: [:], attempted: ["b": ago(60)]))
        XCTAssertEqual(SecondStrapPolicy.due(ids: ["b"], now: now, collected: [:],
                                             attempted: ["b": ago(SecondStrapPolicy.retry)]), "b")
    }

    func testLongestWaitingStrapGoesFirst() {
        XCTAssertEqual(SecondStrapPolicy.due(ids: ["b", "c"], now: now,
                                             collected: ["b": ago(20_000), "c": ago(90_000)],
                                             attempted: [:]), "c")
    }

    func testNoOtherStraps() {
        XCTAssertNil(SecondStrapPolicy.due(ids: [], now: now, collected: [:], attempted: [:]))
    }
}
