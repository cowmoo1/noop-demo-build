import XCTest
@testable import Strand

final class StrapLoadReceiptTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testChunksOfOneLoadAddUp() {
        let first = StrapLoadReceipt.adding(to: nil, newReadings: 100, through: 500, now: now)
        let second = StrapLoadReceipt.adding(to: first, newReadings: 0, through: 400, now: now.addingTimeInterval(5))
        XCTAssertEqual(second.pieces, 2)
        XCTAssertEqual(second.newReadings, 100)
        XCTAssertEqual(second.through, 500)
    }

    func testLaterLoadStartsOverButKeepsHowFarItGot() {
        let first = StrapLoadReceipt.adding(to: nil, newReadings: 100, through: 500, now: now)
        let later = StrapLoadReceipt.adding(to: first, newReadings: 0, through: nil,
                                            now: now.addingTimeInterval(StrapLoadReceipt.sameLoadGap))
        XCTAssertEqual(later.pieces, 1)
        XCTAssertEqual(later.newReadings, 0)
        XCTAssertEqual(later.through, 500)
    }

    func testSavedPerStrap() {
        let defaults = UserDefaults(suiteName: "StrapLoadReceiptTests")!
        defaults.removePersistentDomain(forName: "StrapLoadReceiptTests")
        let receipt = StrapLoadReceipt.adding(to: nil, newReadings: 7, through: 9, now: now)
        receipt.save(peripheralId: "abc", to: defaults)
        XCTAssertEqual(StrapLoadReceipt.load(peripheralId: "ABC", from: defaults), receipt)
        XCTAssertNil(StrapLoadReceipt.load(peripheralId: "other", from: defaults))
    }
}
