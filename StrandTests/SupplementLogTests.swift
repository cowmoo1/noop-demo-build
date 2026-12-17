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
        XCTAssertTrue(csv.hasPrefix("date,supplement,dose,planned,taken,status,timing\n"))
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

    // MARK: - 12.2.2 import fixes

    func testImportNeverLowersADoseAlreadyTicked() {
        let store = makeStore()
        let d = Supplement(name: "Omega 3", dose: "1 g", timesPerDay: 2)
        store.upsert(d)
        store.setDosesTaken(2, for: d, day: "2026-12-10")
        store.setDosesTaken(1, for: d, day: "2026-12-11")

        // An older export (1 dose on the 10th) and an explicit 0 on the 11th must not undo ticks.
        let csv = """
        date,supplement,planned,taken
        2026-12-10,Omega 3,2,1
        2026-12-11,Omega 3,2,0
        2026-12-12,Omega 3,2,0
        """
        store.applyImport(csv)
        XCTAssertEqual(store.dosesTaken(d, day: "2026-12-10"), 2)
        XCTAssertEqual(store.dosesTaken(d, day: "2026-12-11"), 1)
        // A day with nothing stored still records the explicit miss.
        XCTAssertEqual(store.state.taken["2026-12-12"]?[d.id.uuidString], 0)
    }

    func testImportClampsToTheExistingSupplementsOwnPlan() {
        let store = makeStore()
        let d = Supplement(name: "Zinc", dose: "15 mg", timesPerDay: 1)
        store.upsert(d)
        store.applyImport("date,supplement,planned,taken\n2026-12-10,Zinc,3,3\n")
        XCTAssertEqual(store.dosesTaken(d, day: "2026-12-10"), 1, "a count must never exceed the list's own plan")
    }

    func testImportMatchedCountsSupplementsNotRows() {
        let store = makeStore()
        store.upsert(Supplement(name: "Zinc", timesPerDay: 1))
        store.upsert(Supplement(name: "Magnesium", timesPerDay: 1))
        var rows = ["date,supplement,taken"]
        for day in 10...13 { rows.append("2026-12-\(day),zinc,1"); rows.append("2026-12-\(day),MAGNESIUM,1"); rows.append("2026-12-\(day),Creatine,1") }
        let result = store.applyImport(rows.joined(separator: "\n"))
        XCTAssertEqual(result.supplementsMatched, 2)
        XCTAssertEqual(result.supplementsAdded, 1)
        XCTAssertEqual(result.dosesRecorded, 12)
    }

    func testImportedSupplementIsDatedFromItsFirstDay() {
        var state = SupplementState()
        SupplementStore.importCSV("date,supplement,taken\n2026-12-03,Creatine,1\n2026-12-01,Creatine,1\n", into: &state)
        let created = Repository.dayString(state.supplements[0].createdAt)
        XCTAssertEqual(created, "2026-12-01")
    }

    func testImportLooseHeadersDoNotStealEachOthersColumns() {
        var state = SupplementState()
        let csv = """
        taken_at,name,count
        2026-12-10,Creatine,1
        """
        let result = SupplementStore.importCSV(csv, into: &state)
        XCTAssertEqual(result.daysImported, 1)
        XCTAssertEqual(state.taken["2026-12-10"]?[state.supplements[0].id.uuidString], 1)
    }

    func testUpsertTrimsNameAndDose() {
        let store = makeStore()
        store.upsert(Supplement(name: "Cordyceps ", dose: " 500 mg", timesPerDay: 1))
        XCTAssertEqual(store.supplements[0].name, "Cordyceps")
        XCTAssertEqual(store.supplements[0].dose, "500 mg")
    }

    // MARK: - 12.2.4

    func testTakeAllCompletesTheDayAndKeepsExtras() {
        let store = makeStore()
        let a = Supplement(name: "Vitamin D", timesPerDay: 2)
        let b = Supplement(name: "Creatine", timesPerDay: 1)
        store.upsert(a); store.upsert(b)
        let day = Repository.dayString(Date())
        store.toggle(a)
        XCTAssertEqual(store.dayTotals(day).taken, 1)
        XCTAssertEqual(store.dayTotals(day).planned, 3)
        store.completeDay(day)
        XCTAssertEqual(store.dayTotals(day).taken, 3)
    }

    func testStreakCountsBackAndIgnoresAnUnfinishedToday() {
        let store = makeStore()
        let a = Supplement(name: "Magnesium", timesPerDay: 1)
        store.upsert(a)
        let now = Date()
        let day = { (n: Int) in Repository.dayString(now.addingTimeInterval(-Double(n) * 86_400)) }
        XCTAssertEqual(store.streak(now: now), 0)
        store.completeDay(day(1)); store.completeDay(day(2))
        XCTAssertEqual(store.streak(now: now), 2, "today not done yet does not break it")
        store.completeDay(day(0))
        XCTAssertEqual(store.streak(now: now), 3)
        store.setDosesTaken(0, for: a, day: day(1))
        XCTAssertEqual(store.streak(now: now), 1)
    }

    // MARK: - 12.2.5

    func testAddingASupplementDoesNotRewriteAFinishedPastDay() {
        let store = makeStore()
        let a = Supplement(name: "Magnesium", timesPerDay: 1)
        store.upsert(a)
        let now = Date()
        let day = { (n: Int) in Repository.dayString(Calendar.current.date(byAdding: .day, value: -n, to: now)!) }
        store.completeDay(day(1)); store.completeDay(day(2))
        XCTAssertEqual(store.streak(now: now), 2)
        // A supplement added today, and a raised dose count on the old one, must not undo yesterday.
        store.upsert(Supplement(name: "Creatine", timesPerDay: 1))
        var raised = a; raised.timesPerDay = 3
        store.upsert(raised)
        XCTAssertEqual(store.streak(now: now), 2, "past days keep the plan they were recorded under")
        XCTAssertEqual(store.dayTotals(day(1)).planned, 1)
        XCTAssertEqual(store.dayTotals(day(1)).taken, 1)
    }

    func testRaisingTodaysPlanAppliesToToday() {
        let store = makeStore()
        var a = Supplement(name: "Vitamin D", timesPerDay: 1)
        store.upsert(a)
        store.toggle(a)
        let today = Repository.dayString(Date())
        XCTAssertEqual(store.dayTotals(today).planned, 1)
        a.timesPerDay = 2
        store.upsert(a)
        XCTAssertEqual(store.dayTotals(today).planned, 2)
    }

    func testPlansAreOptionalForOlderLogs() throws {
        let old = #"{"supplements":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Zinc","dose":"","timesPerDay":2,"createdAt":0}],"taken":{"2026-12-01":{"6F9619FF-8B86-D011-B42D-00C04FC964FF":2}}}"#
        let state = try JSONDecoder.foodLog.decode(SupplementState.self, from: Data(old.utf8))
        XCTAssertTrue(state.plans.isEmpty)
        let round = try JSONDecoder.foodLog.decode(SupplementState.self, from: JSONEncoder.foodLog.encode(state))
        XCTAssertEqual(round, state)
    }

    func testTimingSurvivesCSVRoundTrip() {
        let store = makeStore()
        store.upsert(Supplement(name: "Melatonin", dose: "3 mg", timesPerDay: 1, timing: "bedtime"))
        store.completeDay(Repository.dayString(Date()))
        var fresh = SupplementState()
        SupplementStore.importCSV(SupplementStore.csv(store.state), into: &fresh)
        XCTAssertEqual(fresh.supplements.first?.timing, "bedtime")
    }

    func testTimingIsOptionalForOlderLogs() throws {
        let old = #"{"supplements":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Zinc","dose":"","timesPerDay":1,"createdAt":0}],"taken":{}}"#
        let state = try JSONDecoder.foodLog.decode(SupplementState.self, from: Data(old.utf8))
        XCTAssertNil(state.supplements[0].timing)
        var withTiming = state
        withTiming.supplements[0].timing = "bedtime"
        let round = try JSONDecoder.foodLog.decode(SupplementState.self, from: JSONEncoder.foodLog.encode(withTiming))
        XCTAssertEqual(round.supplements[0].timing, "bedtime")
    }
}
