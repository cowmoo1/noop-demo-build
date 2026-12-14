import XCTest
@testable import Strand

/// 12.2.0: the supplements log — the daily check-off math, the history helpers and the CSV table.
@MainActor
final class SupplementLogTests: XCTestCase {

    private func makeStore() -> SupplementStore {
        SupplementStore(defaults: UserDefaults(suiteName: "SupplementLogTests-\(UUID().uuidString)")!)
    }

    func testToggleCountsTowardsThePlanAndUndoes() {
        let store = makeStore()
        let d = Supplement(name: "Vitamin D", dose: "2000 IU", timesPerDay: 2)
        store.upsert(d)
        let day = Repository.dayString(Date())

        store.toggle(d)
        XCTAssertEqual(store.dosesTaken(d, day: day), 1)
        XCTAssertFalse(store.isComplete(d, day: day))

        store.toggle(d)
        XCTAssertEqual(store.dosesTaken(d, day: day), 2)
        XCTAssertTrue(store.isComplete(d, day: day))

        // A tap on a complete row undoes one rather than over-ticking.
        store.toggle(d)
        XCTAssertEqual(store.dosesTaken(d, day: day), 1)

        store.undo(d); store.undo(d); store.undo(d)
        XCTAssertEqual(store.dosesTaken(d, day: day), 0)
    }

    func testUpsertEditsInPlaceAndRemoveCleansHistory() {
        let store = makeStore()
        let d = Supplement(name: "Magnesium", dose: "400 mg", timesPerDay: 1)
        store.upsert(d)
        let day = Repository.dayString(Date())
        store.toggle(d)

        var edited = d
        edited.name = "Magnesium glycinate"
        edited.timesPerDay = 3
        store.upsert(edited)
        XCTAssertEqual(store.supplements.count, 1)
        XCTAssertEqual(store.supplements[0].name, "Magnesium glycinate")
        // The taken count survives the edit: same id.
        XCTAssertEqual(store.dosesTaken(edited, day: day), 1)

        store.remove(edited.id)
        XCTAssertTrue(store.supplements.isEmpty)
        XCTAssertTrue(store.state.taken.isEmpty, "a deleted supplement must not leave orphan counts")
    }

    func testTimesPerDayIsClamped() {
        XCTAssertEqual(Supplement(name: "X", timesPerDay: 0).timesPerDay, 1)
        XCTAssertEqual(Supplement(name: "X", timesPerDay: 9).timesPerDay, 6)
    }

    func testRecentDaysIsNewestFirstAndTodayFirst() {
        let store = makeStore()
        let days = store.recentDays(3)
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days[0], Repository.dayString(Date()))
        XCTAssertNotEqual(days[0], days[1])
    }

    func testCSVRoundsTripsTheCounts() {
        let store = makeStore()
        let d = Supplement(name: "Omega 3", dose: "1 g", timesPerDay: 2)
        store.upsert(d)
        let day = Repository.dayString(Date())
        store.toggle(d)

        let csv = SupplementStore.csv(store.state)
        XCTAssertTrue(csv.hasPrefix("date,supplement,dose,planned,taken,status\n"))
        XCTAssertTrue(csv.contains("\"\(day)\",\"Omega 3\",\"1 g\",2,1,partial"))

        store.toggle(d)
        XCTAssertTrue(SupplementStore.csv(store.state).contains("\"Omega 3\",\"1 g\",2,2,complete"))
    }

    func testStateCodableRoundTrip() throws {
        var state = SupplementState()
        let d = Supplement(name: "Creatine", dose: "5 g", timesPerDay: 1)
        state.supplements = [d]
        state.taken[Repository.dayString(Date())] = [d.id.uuidString: 1]
        let data = try JSONEncoder.foodLog.encode(state)
        let back = try JSONDecoder.foodLog.decode(SupplementState.self, from: data)
        XCTAssertEqual(back, state)
    }
}
