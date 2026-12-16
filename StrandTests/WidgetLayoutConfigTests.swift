import XCTest
@testable import Strand

final class WidgetLayoutConfigTests: XCTestCase {
    func testEveryTemplateHasOneDefaultPerSlot() {
        for t in WidgetLayoutTemplate.allCases {
            XCTAssertEqual(t.defaultSlots.count, t.slotNames.count, t.rawValue)
            XCTAssertEqual(WidgetLayoutConfig.standard.metrics(for: t).count, t.slotNames.count)
        }
    }

    func testShortOrLongSavesAreFittedToTheSlotCount() {
        var config = WidgetLayoutConfig.standard
        config.slots[.grid] = [.battery]
        let grid = config.metrics(for: .grid)
        XCTAssertEqual(grid.count, 9)
        XCTAssertEqual(grid[0], .battery)
        XCTAssertEqual(grid[1], WidgetLayoutTemplate.grid.defaultSlots[1])
        config.slots[.focus] = Array(repeating: .hrv, count: 20)
        XCTAssertEqual(config.metrics(for: .focus).count, 7)
    }

    func testSettingASlotOnlyChangesThatTemplate() {
        var config = WidgetLayoutConfig.standard
        config.set(.none, slot: 2, in: .trend)
        XCTAssertEqual(config.metrics(for: .trend)[2], WidgetMetric.none)
        XCTAssertEqual(config.metrics(for: .rings), WidgetLayoutTemplate.rings.defaultSlots)
        config.set(.hrv, slot: 99, in: .trend)  // out of range is ignored
        XCTAssertEqual(config.metrics(for: .trend).count, 8)
    }

    func testReadingsAreHonestWhenThereIsNoData() {
        let snap = WidgetSnapshot.unavailable
        for m in WidgetMetric.allCases where m != .updated {
            XCTAssertNil(m.reading(snap).value, m.rawValue)
        }
    }
}
