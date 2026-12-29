import XCTest
@testable import Strand

/// 12.2.11: what used to repeat all day in the background, and what must still happen at once.
@MainActor
final class BatterySpacingTests: XCTestCase {

    // MARK: - Queued re-scores

    func testOnlyABackgroundedOffloadQueueWaits() {
        XCTAssertTrue(RescoreBackgroundPolicy.holdsQueuedPass(isBackground: true, queuedByOffloadsOnly: true))
        XCTAssertFalse(RescoreBackgroundPolicy.holdsQueuedPass(isBackground: false, queuedByOffloadsOnly: true),
                       "someone is looking at the screen")
        XCTAssertFalse(RescoreBackgroundPolicy.holdsQueuedPass(isBackground: true, queuedByOffloadsOnly: false),
                       "an edit or import changes scores without new readings")
    }

    /// Held, not dropped: the debt is what the next offload, background task or launch finds.
    func testAHeldPassLeavesADebtThatSettles() {
        let keys = [RescoreBackgroundScheduler.owedKey, RescoreBackgroundScheduler.owedTokenKey,
                    RescoreBackgroundScheduler.owedAfterCompletedPassKey]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { UserDefaults.standard.set(v, forKey: k) } }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }

        var lines: [String] = []
        RescoreBackgroundScheduler.holdQueuedPass { lines.append($0) }
        XCTAssertTrue(RescoreBackgroundScheduler.isRescoreOwed)
        XCTAssertTrue(RescoreBackgroundScheduler.isOwedAfterCompletedPass)
        XCTAssertEqual(lines.count, 1)
        RescoreBackgroundScheduler.settleIfNothingChanged()
        XCTAssertFalse(RescoreBackgroundScheduler.isRescoreOwed)

        // A pass that was killed never proved anything: "nothing changed" must not write its debt off.
        RescoreBackgroundScheduler.markRescoreOwed(passStarting: false)
        RescoreBackgroundScheduler.settleIfNothingChanged()
        XCTAssertTrue(RescoreBackgroundScheduler.isRescoreOwed)
    }

    // MARK: - After a sync

    func testBackgroundSyncsShareOneRefresh() {
        func refreshes(_ background: Bool, _ since: Double?) -> Bool {
            RescoreBackgroundPolicy.refreshesAfterSync(isBackground: background, secondsSinceRefresh: since)
        }
        XCTAssertTrue(refreshes(false, 1), "someone is looking at the screen")
        XCTAssertTrue(refreshes(true, nil))
        XCTAssertFalse(refreshes(true, 90))
        XCTAssertTrue(refreshes(true, 600))
        XCTAssertTrue(refreshes(true, -5), "a clock set back must not stop them")
    }

    // MARK: - Workout card

    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    func testOpeningScansAndTheSyncItStartsScansToo() {
        var gate = AutoWorkoutScanGate()
        XCTAssertTrue(gate.shouldScan(.opened, onScreen: true, now: start))
        XCTAssertTrue(gate.shouldScan(.newData, onScreen: true, now: start + 20), "the sync brought the workout")
    }

    func testAStormOfSyncsScansOncePerTenMinutes() {
        var gate = AutoWorkoutScanGate()
        _ = gate.shouldScan(.opened, onScreen: true, now: start)
        let scans = stride(from: 0.0, to: 3600, by: 120).filter {
            gate.shouldScan(.newData, onScreen: true, now: start + $0)
        }
        XCTAssertEqual(scans.count, 6)
    }

    func testNothingIsScannedInTheBackgroundAndItIsMadeUpOnReturn() {
        var gate = AutoWorkoutScanGate()
        _ = gate.shouldScan(.opened, onScreen: true, now: start)
        for minute in 1...300 {
            XCTAssertFalse(gate.shouldScan(.newData, onScreen: false, now: start + Double(minute) * 60))
        }
        XCTAssertTrue(gate.owed)
        XCTAssertTrue(gate.shouldScan(.returned, onScreen: true, now: start + 18_001))
        XCTAssertFalse(gate.owed)
    }

    func testAQuickSwitchAwayAndBackDoesNotScanUnlessSomethingArrived() {
        var gate = AutoWorkoutScanGate()
        _ = gate.shouldScan(.opened, onScreen: true, now: start)
        XCTAssertFalse(gate.shouldScan(.returned, onScreen: true, now: start + 30))
        XCTAssertFalse(gate.shouldScan(.newData, onScreen: false, now: start + 40))
        XCTAssertTrue(gate.shouldScan(.returned, onScreen: true, now: start + 50))
    }

    func testAClockSetBackDoesNotStopTheScans() {
        var gate = AutoWorkoutScanGate()
        XCTAssertTrue(gate.shouldScan(.newData, onScreen: true, now: start))
        XCTAssertTrue(gate.shouldScan(.newData, onScreen: true, now: start - 86_400))
    }

    // MARK: - Step calibration

    func testOldDaysAreCheckedForNewMotionAFewTimesADayAndRecentOnesAlways() {
        let recent = StepsMotionRecheck.recentDays - 1, old = StepsMotionRecheck.recentDays
        XCTAssertFalse(StepsMotionRecheck.canSkip(daysAgo: recent, checkedAt: start, now: start + 60))
        XCTAssertFalse(StepsMotionRecheck.canSkip(daysAgo: old, checkedAt: nil, now: start), "never checked")
        XCTAssertTrue(StepsMotionRecheck.canSkip(daysAgo: old, checkedAt: start, now: start + 60))
        XCTAssertFalse(StepsMotionRecheck.canSkip(daysAgo: old, checkedAt: start,
                                                  now: start + StepsMotionRecheck.interval))
        XCTAssertFalse(StepsMotionRecheck.canSkip(daysAgo: old, checkedAt: start, now: start - 60))
    }

    // MARK: - Strap log

    func testAnUnchangedNightPrintsOnceADayAndAChangedOneAtOnce() {
        var memo = DayLogMemo()
        XCTAssertTrue(memo.shouldPrint("hrv day=1 avgHrv=90", today: "a"))
        XCTAssertFalse(memo.shouldPrint("hrv day=1 avgHrv=90", today: "a"))
        XCTAssertTrue(memo.shouldPrint("hrv day=1 avgHrv=91", today: "a"))
        XCTAssertEqual(memo.takeHeld(), 1)
        XCTAssertEqual(memo.takeHeld(), 0)
        XCTAssertTrue(memo.shouldPrint("hrv day=1 avgHrv=91", today: "b"))
    }

    // MARK: - Shrinking

    func testShrinkingIsTriedAFixedNumberOfTimes() throws {
        let suite = "shrink-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(StorageShrink.claimAttempt(defaults), "never without being asked")
        defaults.set(true, forKey: StorageShrink.requestedKey)
        let claimed = (0..<6).filter { _ in StorageShrink.claimAttempt(defaults) }
        XCTAssertEqual(claimed.count, StorageShrink.maxAttempts)
    }
}
