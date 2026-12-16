import XCTest
@testable import Strand

/// 12.2.3: the Coach's schedule mode — reading `PLAN:` lines out of a reply and the plan store.
@MainActor
final class WorkoutPlanTests: XCTestCase {

    private func makeStore() -> WorkoutPlanStore {
        WorkoutPlanStore(defaults: UserDefaults(suiteName: "WorkoutPlanTests-\(UUID().uuidString)")!)
    }

    func testParsesPlanLinesWithAndWithoutTimeAndMarkdown() {
        let reply = """
        Here's your week:
        - **PLAN: 2026-12-18 | 06:30 | Easy run | 40 | Zone 2, flat route**
        2. PLAN: 2026-12-19 | Upper body | 50 min | 4x8 bench, rows
        PLAN: 2026-12-20 | 18:00 | Tempo run | 35
        PLAN: 2026-02-30 | 07:00 | Not a real day | 30
        PLAN: tomorrow | Vague | 30
        Some other line mentioning a plan.
        """
        let out = WorkoutPlanStore.parseCoachPlan(reply)
        XCTAssertEqual(out.map(\.day), ["2026-12-18", "2026-12-19", "2026-12-20"])
        XCTAssertEqual(out[0].startMinute, 6 * 60 + 30)
        XCTAssertEqual(out[0].minutes, 40)
        XCTAssertEqual(out[0].detail, "Zone 2, flat route")
        XCTAssertEqual(out[1].startMinute, 7 * 60, "No time → the 07:00 default")
        XCTAssertEqual(out[1].title, "Upper body")
        XCTAssertEqual(out[1].minutes, 50)
        XCTAssertEqual(out[2].detail, "")
        XCTAssertTrue(out.allSatisfy(\.fromCoach))
    }

    func testAddFromCoachSkipsDuplicatesAndPersists() {
        let defaults = UserDefaults(suiteName: "WorkoutPlanTests-\(UUID().uuidString)")!
        let store = WorkoutPlanStore(defaults: defaults)
        let proposed = WorkoutPlanStore.parseCoachPlan("PLAN: 2026-12-18 | Easy run | 40")
        XCTAssertEqual(store.addFromCoach(proposed), 1)
        XCTAssertEqual(store.addFromCoach(WorkoutPlanStore.parseCoachPlan("PLAN: 2026-12-18 | easy RUN | 30")), 0)
        let reloaded = WorkoutPlanStore(defaults: defaults)
        XCTAssertEqual(reloaded.sessions(on: "2026-12-18").map(\.title), ["Easy run"])
    }

    func testToggleDoneAndPlanBlock() {
        let store = makeStore()
        let s = PlannedWorkout(day: "2026-12-15", title: "Intervals", minutes: 45)
        store.upsert(s)
        store.toggleDone(s.id)
        store.upsert(PlannedWorkout(day: "2026-12-17", title: "Long ride", minutes: 90, detail: "steady"))
        let block = WorkoutPlanStore.planBlock(store.state, today: "2026-12-16")
        XCTAssertTrue(block.contains("2026-12-15 07:00 Intervals, 45 min — done"))
        XCTAssertTrue(block.contains("2026-12-17 07:00 Long ride, 90 min — planned (steady)"))
        XCTAssertEqual(WorkoutPlanStore.planBlock(WorkoutPlanState(), today: "2026-12-16"),
                       "WORKOUT PLAN: nothing planned yet.")
    }
}
