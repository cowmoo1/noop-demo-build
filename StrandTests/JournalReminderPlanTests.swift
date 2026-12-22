import XCTest
@testable import Strand

final class JournalReminderPlanTests: XCTestCase {

    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Edmonton")!
        return c
    }()

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func key(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    // MARK: Morning

    func testMorningRunsFromTheChosenTimeToNoon() {
        XCTAssertFalse(JournalReminderPlan.isMorning(now: at(10, 3, 59), from: 240, calendar: calendar))
        XCTAssertTrue(JournalReminderPlan.isMorning(now: at(10, 4), from: 240, calendar: calendar))
        XCTAssertTrue(JournalReminderPlan.isMorning(now: at(10, 11, 59), from: 240, calendar: calendar))
        XCTAssertFalse(JournalReminderPlan.isMorning(now: at(10, 12), from: 240, calendar: calendar))
    }

    func testALateStartStillGetsThreeHours() {
        XCTAssertTrue(JournalReminderPlan.isMorning(now: at(10, 13, 59), from: 11 * 60, calendar: calendar))
        XCTAssertFalse(JournalReminderPlan.isMorning(now: at(10, 14), from: 11 * 60, calendar: calendar))
    }

    func testMorningOffersYesterdayThenTodayThenNothing() {
        func day(_ logged: Set<String>) -> String? {
            JournalReminderPlan.morningDay(now: at(10, 7), logged: logged, calendar: calendar, key: key)
        }
        XCTAssertEqual(day([]), "2026-12-09")
        XCTAssertEqual(day(["2026-12-10"]), "2026-12-09")
        XCTAssertEqual(day(["2026-12-09"]), "2026-12-10")
        XCTAssertNil(day(["2026-12-09", "2026-12-10"]))
    }

    // MARK: Evening

    private func evenings(now: Date, last: (day: String, at: Date)? = nil, minute: Int)
        -> [JournalReminderPlan.Evening] {
        JournalReminderPlan.evenings(now: now, lastAnswer: last, calendar: calendar, key: key, offset: { _ in
            JournalReminderPlan.eveningOffset(custom: minute, nextWake: 0, sleepNeed: 0, lead: 0)
        })
    }

    func testAutomaticTimeFollowsTheWindDown() {
        // Wake 07:00, 8 h of sleep, 30 min lead: wind-down 22:30, journal 22:45.
        XCTAssertEqual(JournalReminderPlan.eveningOffset(custom: nil, nextWake: 420, sleepNeed: 480, lead: 30),
                       22 * 60 + 45)
        // Wake 10:00: 01:45 the next morning, still this day's evening.
        XCTAssertEqual(JournalReminderPlan.eveningOffset(custom: nil, nextWake: 600, sleepNeed: 480, lead: 30),
                       1440 + 105)
    }

    func testBooksEveryEveningAheadStartingTonight() {
        let e = evenings(now: at(10, 9), minute: 21 * 60)
        XCTAssertEqual(e.count, JournalReminderPlan.eveningsAhead)
        XCTAssertEqual(e.first, .init(day: "2026-12-10", fire: at(10, 21)))
        XCTAssertEqual(e.last?.day, "2026-12-23")
    }

    func testAPassedTimeStartsTomorrow() {
        XCTAssertEqual(evenings(now: at(10, 21), minute: 21 * 60).first?.day, "2026-12-11")
    }

    func testTonightIsSkippedOnlyWhenJustFilledIn() {
        let evening = evenings(now: at(10, 19), last: ("2026-12-10", at(10, 19)), minute: 21 * 60)
        XCTAssertEqual(evening.first?.day, "2026-12-11")
        let morning = evenings(now: at(10, 9), last: ("2026-12-10", at(10, 9)), minute: 21 * 60)
        XCTAssertEqual(morning.first?.day, "2026-12-10")
        // Filling in yesterday tonight says nothing about today.
        let other = evenings(now: at(10, 19), last: ("2026-12-09", at(10, 19)), minute: 21 * 60)
        XCTAssertEqual(other.first?.day, "2026-12-10")
    }

    func testATimeAfterMidnightBelongsToTheEveningBefore() {
        let e = evenings(now: at(10, 0, 20), minute: 45)
        XCTAssertEqual(e.first, .init(day: "2026-12-09", fire: at(10, 0, 45)))
        XCTAssertEqual(e[1], .init(day: "2026-12-10", fire: at(11, 0, 45)))
    }

    func testAClockChangeKeepsTheTimeOnTheWall() {
        // Edmonton falls back on 1 November 2026.
        let e = evenings(now: at(31, 9, month: 10), minute: 21 * 60 + 30)
        XCTAssertEqual(e[1].fire, at(1, 21, 30, month: 11))
    }

    func testDaysBackForTheDayPicker() {
        func back(_ day: String) -> Int? {
            JournalReminderPlan.daysBack(day: day, now: at(10, 8), calendar: calendar, key: key)
        }
        XCTAssertEqual(back("2026-12-10"), 0)
        XCTAssertEqual(back("2026-12-09"), 1)
        XCTAssertNil(back("2026-11-30"))
    }
}
