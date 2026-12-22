import XCTest
import WhoopStore
@testable import Strand

final class CoachCalendarTests: XCTestCase {
    private let today = "2026-12-22"

    private func session(_ day: String, _ title: String, minutes: Int = 45, start: Int = 420, done: Bool = false) -> PlannedWorkout {
        PlannedWorkout(day: day, title: title, minutes: minutes, startMinute: start, done: done)
    }

    private func row(_ start: Int, minutes: Int, source: String = "my-whoop") -> WorkoutRow {
        WorkoutRow(startTs: start, endTs: start + minutes * 60, sport: "Run", source: source,
                   durationS: Double(minutes * 60), energyKcal: nil, avgHr: nil, maxHr: nil, strain: nil,
                   distanceM: nil, zonesJSON: nil, notes: nil, steps: nil)
    }

    // MARK: Suggestions

    func testReadsAddMoveAndRemove() {
        let easy = session("2026-12-23", "Easy run"), lift = session("2026-12-24", "Upper body")
        let reply = """
        Here's what I'd change:
        - **MOVE:** 2026-12-23 | easy run | 2026-12-25 | 18:30
        REMOVE: 2026-12-24 | Upper body
        1. PLAN: 2026-12-26 | 08:00 | Tempo | 40 | steady
        """
        let got = CoachPlanSuggestion.parse(reply, plan: [easy, lift], today: today)
        XCTAssertEqual(got.count, 3)
        XCTAssertEqual(got[0].change, .move(session: easy, day: "2026-12-25", startMinute: 18 * 60 + 30))
        XCTAssertEqual(got[1].change, .remove(lift))
        XCTAssertEqual(got[2].day, "2026-12-26")
    }

    func testMoveWithoutATimeKeepsTheTime() {
        let s = session("2026-12-23", "Easy run", start: 600)
        let got = CoachPlanSuggestion.parse("MOVE: 2026-12-23 | Easy run | 2026-12-24", plan: [s], today: today)
        XCTAssertEqual(got.first?.change, .move(session: s, day: "2026-12-24", startMinute: 600))
    }

    func testIgnoresWhatCannotApply() {
        let done = session("2026-12-22", "Swim", done: true), planned = session("2026-12-24", "Bike")
        let reply = """
        MOVE: 2026-12-22 | Swim | 2026-12-25
        MOVE: 2026-12-24 | Yoga | 2026-12-25
        MOVE: 2026-12-24 | Bike | 2026-12-20
        MOVE: 2026-12-24 | Bike | 2026-12-24
        Remove: the late session if you're tired
        PLAN: 2026-12-20 | 07:00 | Late | 30
        PLAN: 2026-12-24 | 07:00 | bike | 30
        """
        XCTAssertEqual(CoachPlanSuggestion.parse(reply, plan: [done, planned], today: today), [])
    }

    func testAddIdIsTheSameOnEveryParse() {
        let line = "PLAN: 2026-12-26 | 08:00 | Tempo | 40"
        XCTAssertEqual(CoachPlanSuggestion.parse(line, plan: [], today: today).map(\.id),
                       CoachPlanSuggestion.parse(line, plan: [], today: today).map(\.id))
        XCTAssertNotEqual(CoachPlanSuggestion.parse(line, plan: [], today: today, source: "a").map(\.id),
                          CoachPlanSuggestion.parse(line, plan: [], today: today, source: "b").map(\.id))
    }

    @MainActor
    func testAcceptAndDecline() throws {
        let suite = "CoachCalendarTests"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        d.removePersistentDomain(forName: suite)
        defer { d.removePersistentDomain(forName: suite) }
        let store = WorkoutPlanStore(defaults: d)
        let s = session("2026-12-23", "Easy run")
        store.upsert(s)

        let move = CoachPlanSuggestion(change: .move(session: s, day: "2026-12-25", startMinute: 600))
        store.accept(move)
        XCTAssertEqual(store.sessions.map(\.day), ["2026-12-25"])
        XCTAssertEqual(store.sessions.first?.startMinute, 600)
        XCTAssertTrue(store.isHandled(move))

        let add = CoachPlanSuggestion(change: .add(session("2026-12-26", "Tempo")))
        store.decline(add)
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.declined, ["add Tempo on 2026-12-26, 45 min"])
        XCTAssertTrue(WorkoutPlanStore(defaults: d).isHandled(add), "a decline survives a relaunch")
    }

    // MARK: Projection

    func testProjectionAddsUpBlocksAndFlagsASteepOne() {
        var recorded: [String: Int] = [:]
        for back in 1...28 where back % 7 < 3 { recorded[TrainingProjection.day(today, plus: -back)!] = 40 }
        let plan = [session("2026-12-23", "A", minutes: 60), session("2026-12-25", "B", minutes: 60),
                    session("2026-12-30", "C", minutes: 200)]
        let p = TrainingProjection.make(recorded: recorded, plan: plan, today: today)
        XCTAssertEqual(p.weeks.map(\.minutes), [120, 120, 120, 120, 120, 200, 0, 0])
        XCTAssertEqual(p.usual, 120)
        XCTAssertEqual(p.ahead.map(\.step), [.steady, .steep, .light, .light])
        XCTAssertEqual(p.firstSteep?.start, "2026-12-29")
        XCTAssertTrue(p.coachBlock.contains("from 2026-12-29: 200 min planned, more than 30% above"))
    }

    func testNoVerdictWithoutEnoughHistory() {
        let p = TrainingProjection.make(recorded: [:], plan: [session("2026-12-23", "A", minutes: 300)], today: today)
        XCTAssertEqual(p.ahead.first?.step, .unknown)
        XCTAssertEqual(p.usual, 0)
    }

    func testTodayIsNotCountedTwice() {
        let p = TrainingProjection.make(recorded: [today: 50], plan: [session(today, "A", minutes: 45, done: true)], today: today)
        XCTAssertEqual(p.ahead.first?.minutes, 50)
    }

    func testTickedPastSessionCountsOnlyWhenNothingWasRecorded() {
        let plan = [session("2026-12-21", "A", done: true), session("2026-12-20", "B", done: true), session("2026-12-19", "C")]
        let p = TrainingProjection.make(recorded: ["2026-12-20": 30], plan: plan, today: today)
        XCTAssertEqual(p.past.last?.minutes, 45 + 30)
    }

    func testOverlappingSourcesCountOnce() {
        let rows = [row(1_000_000, minutes: 60), row(1_000_600, minutes: 60, source: "apple-health"),
                    row(1_000_900, minutes: 10, source: "manual")]
        XCTAssertEqual(TrainingProjection.recordedMinutes(rows) { _ in "d" }, ["d": 70])
    }

    func testDayArithmeticCrossesAClockChange() {
        XCTAssertEqual(TrainingProjection.day("2026-10-31", plus: 2), "2026-11-02")
        XCTAssertEqual(TrainingProjection.day("2026-12-31", plus: 1), "2027-01-01")
    }

    func testRecordedMatchNeedsTimeAndLength() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let s = session("1970-01-02", "Run", minutes: 60, start: 8 * 60)
        XCTAssertNotNil(TrainingProjection.recordedMatch(for: s, in: [row(86_400 + 9 * 3600, minutes: 40)], calendar: utc))
        XCTAssertNil(TrainingProjection.recordedMatch(for: s, in: [row(86_400 + 9 * 3600, minutes: 20)], calendar: utc))
        XCTAssertNil(TrainingProjection.recordedMatch(for: s, in: [row(86_400 + 15 * 3600, minutes: 60)], calendar: utc))
    }

    // MARK: Journal block

    func testJournalBlockSharesAnswersButNeverNotes() {
        let entries = [
            JournalEntry(day: "2026-12-21", question: "Alcohol", answeredYes: false, notes: "private words", numericValue: nil),
            JournalEntry(day: "2026-12-21", question: "Caffeine", answeredYes: true, notes: nil, numericValue: 2),
            JournalEntry(day: "2026-12-22", question: "Stretching", answeredYes: true, notes: nil, numericValue: nil),
        ]
        let block = AICoachEngine.journalBlock(entries)
        XCTAssertFalse(block.contains("private words"))
        XCTAssertTrue(block.contains("2026-12-21 Alcohol: no; Caffeine: 2"))
        XCTAssertLessThan(block.range(of: "2026-12-22")!.lowerBound, block.range(of: "2026-12-21")!.lowerBound)
        XCTAssertEqual(AICoachEngine.journalBlock([]), "")
    }
}
