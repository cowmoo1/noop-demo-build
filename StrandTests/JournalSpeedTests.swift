import XCTest
import WhoopStore
import WhoopProtocol
@testable import Strand

/// 12.2.6: the journal's quick reads give the same answers as the full ones they replaced.
final class JournalSpeedTests: XCTestCase {

    private func e(_ day: String, _ q: String, _ yes: Bool, _ value: Double? = nil) -> JournalEntry {
        JournalEntry(day: day, question: q, answeredYes: yes, notes: nil, numericValue: value)
    }

    func testJournalMapsMatchTheMergedList() {
        let imported = [e("2026-12-01", "Alcohol", true), e("2026-12-02", "Alcohol", false), e("2026-12-01", "Sauna", true)]
        let native = [e("2026-12-01", "Alcohol", false), e("2026-12-03", "Caffeine mg", true, 120)]
        let maps = JournalMaps(imported: imported, native: native)
        var yes: [String: Set<String>] = [:], no: [String: Set<String>] = [:], numeric: [String: [String: Double]] = [:]
        for row in Repository.mergeJournal(imported: imported, native: native) {
            if row.answeredYes { yes[row.question, default: []].insert(row.day) }
            else { no[row.question, default: []].insert(row.day) }
            if let v = row.numericValue { numeric[row.question, default: [:]][row.day] = v }
        }
        XCTAssertEqual(maps.behaviours, yes)
        XCTAssertEqual(maps.controls, no)
        XCTAssertEqual(maps.numeric, numeric)
        XCTAssertEqual(maps.controls["Alcohol"], ["2026-12-01", "2026-12-02"], "the in-app answer wins its day")
    }

    /// Also prints how long each read takes, so the saving is measured rather than assumed.
    @MainActor
    func testQuickReadsMatchTheFullOnes() async throws {
        let id = "my-whoop"
        let store = try await WhoopStore.inMemory()
        try await store.upsertDevice(id: id, mac: nil, name: "WHOOP")
        let now = Int(Date().timeIntervalSince1970)

        var workouts: [WorkoutRow] = []
        for i in 1...60 {
            let start = now - i * 86_400
            workouts.append(WorkoutRow(startTs: start, endTs: start + 1_800, sport: i % 2 == 0 ? "Running" : "Cycling",
                                       source: "manual", durationS: 1_800, energyKcal: nil, avgHr: nil, maxHr: nil,
                                       strain: 8, distanceM: nil, zonesJSON: nil, notes: nil, steps: nil))
            let hr = (0..<1_800).map { HRSample(ts: start + $0, bpm: 120 + $0 % 40) }
            _ = try await store.insert(Streams(hr: hr), deviceId: id)
        }
        _ = try await store.upsertWorkouts(workouts, deviceId: id)

        var journal: [JournalEntry] = []
        for d in 1...400 {
            let day = Repository.localDayKey(Date().addingTimeInterval(-Double(d) * 86_400))
            for q in 0..<15 { journal.append(e(day, "Question \(q)", (d + q) % 3 == 0)) }
        }
        _ = try await store.upsertJournal(journal, deviceId: id)

        let repo = Repository(deviceId: id)
        repo.setStoreForTesting(store)
        await repo.refresh()

        func timed<T>(_ label: String, _ work: () async -> T) async -> T {
            let t = Date()
            let out = await work()
            print("JOURNAL-TIMING \(label): \(Int(Date().timeIntervalSince(t) * 1000)) ms")
            return out
        }
        let full = await timed("workouts with heart-rate recompute") { await repo.workoutRows() }
        let quick = await timed("workouts without") { await repo.workoutRows(reconcileHr: false) }
        XCTAssertEqual(quick.map(\.startTs), full.map(\.startTs))
        XCTAssertEqual(quick.map(\.sport), full.map(\.sport))
        XCTAssertEqual(quick.count, 60)

        let rows = await timed("imported journal rows") { await repo.importedJournalEntries() }
        let questions = await timed("imported questions only") { await repo.importedJournalQuestions() }
        XCTAssertEqual(questions, NSOrderedSet(array: rows.map(\.question)).array as? [String])
        let maps = await timed("journal maps") { await repo.journalMaps() }
        XCTAssertEqual(maps.behaviours.values.map(\.count).reduce(0, +), rows.filter(\.answeredYes).count)
        _ = await timed("one day of answers") { await repo.nativeJournalAnswers(day: Repository.localDayKey(Date())) }
    }
}
