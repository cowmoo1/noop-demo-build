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
        XCTAssertTrue(csv.contains("\(day),\"Omega 3\",\"1 g\",2,1,partial"))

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

    // MARK: - 12.2.1: backfill and CSV import

    func testSetDosesTakenClampsToThePlan() {
        let store = makeStore()
        let d = Supplement(name: "Vitamin D", dose: "2000 IU", timesPerDay: 2)
        store.upsert(d)
        let day = Repository.dayString(Date())

        store.setDosesTaken(5, for: d, day: day)
        XCTAssertEqual(store.dosesTaken(d, day: day), 2)
        store.setDosesTaken(-1, for: d, day: day)
        XCTAssertEqual(store.dosesTaken(d, day: day), 0)
        store.setDosesTaken(1, for: d, day: day)
        XCTAssertEqual(store.dosesTaken(d, day: day), 1)
    }

    func testImportCSVMatchesExistingNamesAndAddsNewOnes() {
        let store = makeStore()
        let existing = Supplement(name: "Vitamin D", dose: "2000 IU", timesPerDay: 1)
        store.upsert(existing)

        let csv = """
        date,supplement,dose,planned,taken,status
        2026-12-10,vitamin d,2000 IU,1,1,complete
        2026-12-10,Magnesium,400 mg,1,0,not taken
        2026-12-11,"Omega 3","1 g",2,2,complete
        """
        let result = store.applyImport(csv)
        let state = store.state

        XCTAssertEqual(result.supplementsMatched, 1, "case-insensitive name fold must match Vitamin D")
        XCTAssertEqual(result.supplementsAdded, 2)
        XCTAssertEqual(result.daysImported, 2)
        XCTAssertEqual(result.dosesRecorded, 3)
        XCTAssertEqual(result.earliestDay, "2026-12-10")
        XCTAssertEqual(result.latestDay, "2026-12-11")

        let byName = Dictionary(state.supplements.map { ($0.name.lowercased(), $0) },
                                uniquingKeysWith: { a, _ in a })
        // The matched row lands on the EXISTING supplement's id — no duplicate history.
        XCTAssertEqual(store.dosesTaken(existing, day: "2026-12-10"), 1)
        XCTAssertEqual(byName["magnesium"]?.dose, "400 mg")
        XCTAssertEqual(byName["omega 3"]?.timesPerDay, 2)
        XCTAssertEqual(store.dosesTaken(byName["omega 3"]!, day: "2026-12-11"), 2)
    }

    func testImportCSVSkipsUnreadableRowsAndCountsThem() {
        let store = makeStore()
        let csv = """
        date,supplement,taken
        2026-12-10,Creatine,1
        not-a-date,Creatine,1
        2026-12-11,,1
        2026-12-12,Zinc,1
        """
        var state = store.state
        let result = SupplementStore.importCSV(csv, into: &state)
        XCTAssertEqual(result.daysImported, 2)
        XCTAssertEqual(result.skippedRows, 2, "a bad date and a blank name are skipped, never guessed")
    }

    func testImportCSVDuplicateDayLastRowWins() {
        let store = makeStore()
        let csv = """
        date,supplement,taken
        2026-12-10,Creatine,0
        2026-12-10,Creatine,1
        """
        var state = store.state
        SupplementStore.importCSV(csv, into: &state)
        let creatine = state.supplements.first { $0.name == "Creatine" }!
        XCTAssertEqual(state.taken["2026-12-10"]?[creatine.id.uuidString], 1)
    }

    func testImportCSVRoundTripsTheAppExport() {
        let store = makeStore()
        let d = Supplement(name: "Omega 3", dose: "1 g", timesPerDay: 2)
        store.upsert(d)
        let day = Repository.dayString(Date())
        store.setDosesTaken(1, for: d, day: day)

        // Export → wipe → import must land the same counts on the same supplement.
        let csv = SupplementStore.csv(store.state)
        var fresh = SupplementState()
        let result = SupplementStore.importCSV(csv, into: &fresh)
        XCTAssertEqual(result.supplementsMatched, 0, "a fresh state knows nothing yet")
        XCTAssertEqual(fresh.supplements.count, 1)
        XCTAssertEqual(fresh.supplements[0].name, "Omega 3")
        XCTAssertEqual(fresh.taken[day]?[fresh.supplements[0].id.uuidString], 1)
    }
}
