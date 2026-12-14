import XCTest
import WhoopStore
@testable import Strand

/// 12.2.2 clinician heart summary: the numbers on the page and the cutoffs that raise a question.
final class HeartSummaryTests: XCTestCase {

    private func day(_ d: String, rhr: Int? = nil, hrv: Double? = nil, resp: Double? = nil,
                     spo2: Double? = nil) -> DailyMetric {
        DailyMetric(day: d, totalSleepMin: nil, efficiency: nil, deepMin: nil, remMin: nil,
                    lightMin: nil, disturbances: nil, restingHr: rhr, avgHrv: hrv, recovery: nil,
                    strain: nil, exerciseCount: nil, spo2Pct: spo2, respRateBpm: resp)
    }

    private func workout(_ d: String, min: Double = 40, avg: Int? = 140, max: Int? = 170,
                         hrr1: Int? = nil) -> HeartSummaryWorkout {
        HeartSummaryWorkout(day: d, durationMin: min, sport: "running", avgHr: avg, maxHr: max, hrr1: hrr1)
    }

    /// 90 days ending 2026-12-14, one value per day from `f(index)`.
    private func series(_ f: (Int) -> DailyMetric?) -> [DailyMetric] {
        (0..<90).compactMap { i in f(i) }
    }
    private let start = "2026-09-16", end = "2026-12-14"
    private func d(_ i: Int) -> String { HeartSummaryEngine.addDays("2026-09-16", i) }

    private func build(_ days: [DailyMetric], _ w: [HeartSummaryWorkout] = [], hrMax: Int? = 190) -> HeartSummary {
        HeartSummaryEngine.build(days: days, workouts: w, start: start, end: end, hrMax: hrMax, hrMaxMeasured: false)
    }

    func testWindowAndComparisonLength() {
        let s = build([])
        XCTAssertEqual(s.totalDays, 90)
        XCTAssertEqual(s.compareDays, 30)
        XCTAssertTrue(s.isEmpty)
        XCTAssertTrue(s.questions.isEmpty)
    }

    func testMeanLowHighAndEarlyLate() {
        // First 30 days at 50, middle at 55, last 30 at 60.
        let s = build(series { i in self.day(self.d(i), rhr: i < 30 ? 50 : (i < 60 ? 55 : 60)) })
        let rhr = s.vitals.first { $0.vital == .restingHr }!
        XCTAssertEqual(rhr.nights, 90)
        XCTAssertEqual(rhr.mean, 55, accuracy: 1e-9)
        XCTAssertEqual(rhr.low.value, 50); XCTAssertEqual(rhr.low.day, start)
        XCTAssertEqual(rhr.high.value, 60); XCTAssertEqual(rhr.high.day, d(60))
        XCTAssertEqual(rhr.early, 50); XCTAssertEqual(rhr.late, 60); XCTAssertEqual(rhr.change, 10)
        XCTAssertEqual(s.questions.count, 1)
        XCTAssertTrue(s.questions[0].contains("60 bpm"))
    }

    func testImplausibleReadingsDropped() {
        let s = build([day(d(0), rhr: 0, hrv: 900, resp: 2, spo2: 40), day(d(1), rhr: 52, spo2: 97)])
        let rhr = s.vitals.first { $0.vital == .restingHr }!
        XCTAssertEqual(rhr.nights, 1)
        XCTAssertNil(s.vitals.first { $0.vital == .hrv })
        XCTAssertNil(s.vitals.first { $0.vital == .respRate })
        XCTAssertEqual(s.vitals.first { $0.vital == .spo2 }?.nights, 1)
    }

    func testDuplicateDayLastRowWinsAndOutOfRangeIgnored() {
        let s = build([day(d(5), rhr: 70), day(d(5), rhr: 50), day("2026-09-01", rhr: 99)])
        let rhr = s.vitals.first { $0.vital == .restingHr }!
        XCTAssertEqual(rhr.nights, 1)
        XCTAssertEqual(rhr.mean, 50)
    }

    func testTooFewNightsGivesNoComparison() {
        let s = build((0..<4).map { day(d($0), rhr: 50) } + (86..<90).map { day(d($0), rhr: 70) })
        let rhr = s.vitals.first { $0.vital == .restingHr }!
        XCTAssertNil(rhr.early); XCTAssertNil(rhr.late); XCTAssertNil(rhr.change)
        XCTAssertTrue(s.questions.isEmpty)
    }

    func testHrvDropQuestion() {
        let s = build(series { i in self.day(self.d(i), hrv: i < 30 ? 80 : (i >= 60 ? 60 : 70)) })
        XCTAssertEqual(s.questions.count, 1)
        XCTAssertTrue(s.questions[0].contains("25%"))
        // A 10% drop stays under the cutoff.
        let quiet = build(series { i in self.day(self.d(i), hrv: i < 30 ? 80 : (i >= 60 ? 72 : 76)) })
        XCTAssertTrue(quiet.questions.isEmpty)
    }

    func testRespAndSpo2Questions() {
        let s = build(series { i in self.day(self.d(i), resp: i < 30 ? 14 : (i >= 60 ? 16 : 15),
                                              spo2: i == 45 ? 88 : 96) })
        XCTAssertEqual(s.questions.count, 2)
        XCTAssertTrue(s.questions[0].contains("16.0"))
        XCTAssertTrue(s.questions[1].contains(d(45)))
    }

    func testExerciseStats() {
        let w = [workout(d(1), max: 165, hrr1: 30), workout(d(2), avg: 120, max: 150, hrr1: 10),
                 workout(d(70), max: 180, hrr1: 11), workout(d(80), min: 5, max: 199),
                 workout(d(85), avg: nil, max: nil)]
        let s = build([], w)
        let e = s.exercise
        XCTAssertEqual(e.sessions, 4)                 // the 5-minute session is left out
        XCTAssertEqual(e.totalMinutes, 160)
        XCTAssertEqual(e.perWeek, 4.0 / (90.0 / 7.0), accuracy: 1e-9)
        XCTAssertEqual(e.avgWorkoutHr!, (140 + 120 + 140) / 3.0, accuracy: 1e-9)
        XCTAssertEqual(e.peak?.value, 180); XCTAssertEqual(e.peak?.day, d(70))
        XCTAssertEqual(e.sessionsAt85, 2)             // 85% of 190 = 162
        XCTAssertEqual(e.hrr1Count, 3)
        XCTAssertEqual(e.hrr1Median, 11)
        XCTAssertEqual(e.lowHrr1.map(\.day), [d(2), d(70)])
        XCTAssertEqual(e.earlySessions, 2); XCTAssertEqual(e.lateSessions, 2)
        XCTAssertEqual(s.questions.count, 1)
        XCTAssertTrue(s.questions[0].contains("2 hard sessions"))
    }

    func testNoMaxHrMeansNo85Count() {
        XCTAssertNil(build([], [workout(d(1))], hrMax: nil).exercise.sessionsAt85)
    }

    func testTrainingDropQuestion() {
        let w = (0..<6).map { workout(d($0)) } + [workout(d(80))]
        let s = build([], w)
        XCTAssertEqual(s.exercise.earlySessions, 6)
        XCTAssertEqual(s.exercise.lateSessions, 1)
        XCTAssertEqual(s.questions.count, 1)
        XCTAssertTrue(s.questions[0].contains("from 6 sessions"))
    }

    func testShortWindowComparesAThird() {
        let s = HeartSummaryEngine.build(days: [], workouts: [], start: "2026-12-01", end: "2026-12-30",
                                         hrMax: nil, hrMaxMeasured: false)
        XCTAssertEqual(s.totalDays, 30)
        XCTAssertEqual(s.compareDays, 10)
    }
}
