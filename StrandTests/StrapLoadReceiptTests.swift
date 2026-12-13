import XCTest
import WhoopStore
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

    private func whoop(_ id: String, _ nick: String, _ pin: String?, _ status: DeviceStatus) -> PairedDevice {
        PairedDevice(id: id, brand: "WHOOP", model: "4.0", nickname: nick, peripheralId: pin,
                     sourceKind: .liveBLE, capabilities: [], status: status, addedAt: 0, lastSeenAt: 0)
    }

    func testSharedPinRestoresArchivedOwnStrap() {
        let right = "B49DAE33-46FD-2AAC-CE39-6EF8D33A06E0", bicep = "83A38468-2B5A-27F6-2D5D-CBAB4628C4D5"
        let devices = [whoop("my-whoop", "Lively Whoop", right, .active),
                       whoop("whoop-4C2080887", "LIVELY WHOOP", bicep, .archived),
                       whoop("whoop-\(right)", "Right Wrist", right, .paired)]
        XCTAssertEqual(SourceCoordinator.sharedPinRepair(devices: devices),
                       .init(deviceId: "my-whoop", wrongPin: right, ownerId: "whoop-\(right)", restoredPin: bicep))
    }

    func testSharedPinLeftAloneWhenNotCertain() {
        let right = "B49DAE33-46FD-2AAC-CE39-6EF8D33A06E0"
        let noArchive = [whoop("my-whoop", "Lively Whoop", right, .active),
                         whoop("whoop-\(right)", "Right Wrist", right, .paired)]
        XCTAssertNil(SourceCoordinator.sharedPinRepair(devices: noArchive))
        let healthy = [whoop("my-whoop", "Lively Whoop", "AAA", .active),
                       whoop("whoop-\(right)", "Right Wrist", right, .paired)]
        XCTAssertNil(SourceCoordinator.sharedPinRepair(devices: healthy))
    }

    func testMisfiledMoveRunsWithoutTheSharedPinRepair() {
        // The 12.1.6 install as exported Dec 13: pins already separate, so the shared-pin repair returns nil.
        let right = "B49DAE33-46FD-2AAC-CE39-6EF8D33A06E0", bicep = "83A38468-2B5A-27F6-2D5D-CBAB4628C4D5"
        let devices = [whoop("my-whoop", "Lively Whoop", bicep, .active),
                       whoop("whoop-4C2080887", "LIVELY WHOOP", bicep, .archived),
                       whoop("whoop-\(right)", "Right Wrist", right, .paired)]
        XCTAssertNil(SourceCoordinator.sharedPinRepair(devices: devices))
        XCTAssertTrue(SourceCoordinator.misfiledMoveDue(devices: devices, alreadyDone: false))
        XCTAssertFalse(SourceCoordinator.misfiledMoveDue(devices: devices, alreadyDone: true))
    }

    func testMisfiledMoveSkipsWhenRowsMissingArchivedOrStillShared() {
        let right = "B49DAE33-46FD-2AAC-CE39-6EF8D33A06E0", bicep = "83A38468-2B5A-27F6-2D5D-CBAB4628C4D5"
        let noOwner = [whoop("my-whoop", "Lively Whoop", bicep, .active)]
        XCTAssertFalse(SourceCoordinator.misfiledMoveDue(devices: noOwner, alreadyDone: false))
        let archivedOwner = [whoop("my-whoop", "Lively Whoop", bicep, .active),
                             whoop("whoop-\(right)", "Right Wrist", right, .archived)]
        XCTAssertFalse(SourceCoordinator.misfiledMoveDue(devices: archivedOwner, alreadyDone: false))
        let stillShared = [whoop("my-whoop", "Lively Whoop", right, .active),
                           whoop("whoop-\(right)", "Right Wrist", right, .paired)]
        XCTAssertFalse(SourceCoordinator.misfiledMoveDue(devices: stillShared, alreadyDone: false))
    }
}
