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

    func testSavedPerDeviceRow() {
        let defaults = UserDefaults(suiteName: "StrapLoadReceiptTests")!
        defaults.removePersistentDomain(forName: "StrapLoadReceiptTests")
        let receipt = StrapLoadReceipt.adding(to: nil, newReadings: 7, through: 9, now: now)
        receipt.save(deviceId: "my-whoop", to: defaults)
        XCTAssertEqual(StrapLoadReceipt.load(deviceId: "my-whoop", from: defaults), receipt)
        // A second row pinned to the same Bluetooth id no longer shows the main strap's load.
        XCTAssertNil(StrapLoadReceipt.load(deviceId: "whoop-B49DAE33", from: defaults))
    }

    func testSameBluetoothIdIsAClash() {
        XCTAssertTrue(StrapPinClash.same("b49dae33-46fd", "B49DAE33-46FD"))
        XCTAssertFalse(StrapPinClash.same("B49DAE33", "83A38468"))
        XCTAssertFalse(StrapPinClash.same(nil, "B49DAE33"))
        XCTAssertFalse(StrapPinClash.same(nil, nil))
    }
}
