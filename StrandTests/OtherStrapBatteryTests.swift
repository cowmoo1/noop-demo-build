import XCTest
@testable import Strand

/// 12.2.12: a strap that is not the active one gets its own low-battery warning.
final class OtherStrapBatteryTests: XCTestCase {
    private typealias Policy = BatteryNotifier.OtherStrapPolicy
    private let start = 1_800_000_000

    /// Feed readings (hours, percent), then hours of silence. Returns when each warning came.
    private func run(_ readings: [(h: Int, pct: Int)], silentUntil end: Int) -> [(h: Int, warning: Policy.Warning)] {
        var gate = Policy.Gate(), out: [(h: Int, warning: Policy.Warning)] = []
        for h in 0...end {
            guard let last = readings.last(where: { $0.h <= h }) else { continue }
            let (warning, next) = Policy.evaluate(pct: last.pct, ts: start + last.h * 3_600, charging: false,
                                                  now: start + h * 3_600, gate: gate)
            gate = next
            if let warning { out.append((h: h, warning: warning)) }
        }
        return out
    }

    /// 15% to empty in a day, then nothing for days: low, critical, and one more word after the silence.
    func testADrainingStrapWarnsThreeTimesAndNoMore() {
        let warnings = run([(0, 18), (3, 15), (6, 14), (9, 12), (12, 10), (18, 7), (24, 3), (27, 0)], silentUntil: 120)
        XCTAssertEqual(warnings.count, 3)
        XCTAssertEqual(warnings.first?.h, 3)
        XCTAssertEqual(warnings.last?.h, 39)
        XCTAssertEqual(warnings.last?.warning, .notSeen(ageSeconds: 12 * 3_600))
    }

    func testAChargedStrapOutOfRangeSaysNothing() {
        XCTAssertTrue(run([(0, 80)], silentUntil: 200).isEmpty)
    }

    func testChargingSaysNothingAndChargingUpRearms() {
        var (warning, gate) = Policy.evaluate(pct: 12, ts: start, charging: true, now: start, gate: .init())
        XCTAssertNil(warning)
        (warning, gate) = Policy.evaluate(pct: 60, ts: start, charging: false, now: start,
                                          gate: .init(low: true, critical: true, staleTs: nil))
        XCTAssertNil(warning)
        XCTAssertEqual(gate, .init())
    }

    func testAStrapPutAwayLongAgoIsLeftAlone() {
        let (warning, _) = Policy.evaluate(pct: 0, ts: start, charging: nil, now: start + 30 * 86_400, gate: .init())
        XCTAssertNil(warning)
    }
}
