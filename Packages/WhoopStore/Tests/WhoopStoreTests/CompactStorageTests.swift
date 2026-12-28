import XCTest
import GRDB
import WhoopProtocol
@testable import WhoopStore

/// Shrinking rewrites every reading a person has, so each test asks what they would lose if it went wrong.
final class CompactStorageTests: XCTestCase {

    private var dir = URL(fileURLWithPath: NSTemporaryDirectory())
    private var path: String { dir.appendingPathComponent("whoop.sqlite").path }

    override func setUpWithError() throws {
        dir = dir.appendingPathComponent("compact-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func raw<T>(_ body: (Database) throws -> T) throws -> T {
        let queue = try DatabaseQueue(path: path)
        defer { try? queue.close() }
        return try queue.inDatabase(body)
    }

    /// Two straps, duplicate beats, a strap with a wrong clock, and rows in tables that keep their rowids.
    private func makeStore(seconds: Int = 4_000) async throws {
        _ = try await WhoopStore(path: path)
        try raw { db in
            try db.execute(sql: "BEGIN")
            for (d, device) in ["my-whoop", "whoop-é'\"x"].enumerated() {
                for i in 0..<seconds {
                    let ts = i == 0 && d == 1 ? 1_000 : 1_790_000_000 + i * 97
                    try db.execute(sql: "INSERT INTO hrSample (deviceId, ts, bpm) VALUES (?, ?, ?)", arguments: [device, ts, 40 + i % 150])
                    for seq in 0..<(i % 5 == 0 ? 2 : 1) {
                        try db.execute(sql: """
                            INSERT INTO rrInterval (deviceId, ts, rrMs, seq, ord, srcChannel, tsSuspect) VALUES (?, ?, ?, ?, ?, ?, ?)
                            """, arguments: [device, ts, 700 + i % 90, seq, seq, i % 3 == 0 ? nil : 8, i % 11 == 0 ? 1 : nil])
                    }
                    try db.execute(sql: "INSERT INTO spo2Sample (deviceId, ts, red, ir, synced) VALUES (?, ?, ?, ?, ?)",
                                   arguments: [device, ts, i, -i, i % 2])
                    try db.execute(sql: "INSERT INTO skinTempSample (deviceId, ts, raw, aux1Raw) VALUES (?, ?, ?, ?)",
                                   arguments: [device, ts, i, i % 4 == 0 ? nil : i])
                    try db.execute(sql: "INSERT INTO respSample (deviceId, ts, raw) VALUES (?, ?, ?)", arguments: [device, ts, i])
                    try db.execute(sql: "INSERT INTO gravitySample (deviceId, ts, x, y, z, dynAccel) VALUES (?, ?, ?, ?, ?, ?)",
                                   arguments: [device, ts, Double(i) / 3, -0.1, 1e-9, i % 2 == 0 ? nil : 0.25])
                }
            }
            for i in 0..<20 {
                try db.execute(sql: "INSERT INTO event (deviceId, ts, kind, payloadJSON) VALUES ('my-whoop', ?, 'k', '{}')", arguments: [i])
            }
            try db.execute(sql: "DELETE FROM event WHERE ts IN (3, 4)")
            try db.execute(sql: "COMMIT")
        }
    }

    /// Every table's every row, in key order, plus the rowids of the tables that keep them.
    private func contents() throws -> [String: [String]] {
        try raw { db in
            var out: [String: [String]] = [:]
            for t in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
            where t != CompactStorage.counterTable {
                out[t] = try Row.fetchAll(db, sql: "SELECT * FROM \"\(t)\"").map(\.description).sorted()
            }
            out["event.rowid"] = try String.fetchAll(db, sql: "SELECT rowid || ':' || ts FROM event ORDER BY rowid")
            return out
        }
    }

    /// Columns, key and explicit indexes of every table, which reads and later migrations depend on.
    private func schema() throws -> [String: String] {
        try raw { db in
            var out: [String: String] = [:]
            for t in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
            where t != CompactStorage.counterTable {
                let cols = try Row.fetchAll(db, sql: "PRAGMA table_info(\"\(t)\")").map(\.description)
                let idx = try String.fetchAll(db, sql: "SELECT sql FROM sqlite_master WHERE type = 'index' AND tbl_name = ? AND sql IS NOT NULL ORDER BY name", arguments: [t])
                out[t] = (cols + idx).joined(separator: "\n")
            }
            return out
        }
    }

    /// Apple's SQLite keeps an empty log and its index beside a closed store; those belong to the store.
    private func leftovers() throws -> [String] {
        XCTAssertEqual(CompactStorage.fileSize(path + "-wal"), 0)
        let own = ["whoop.sqlite", "whoop.sqlite-wal", "whoop.sqlite-shm"]
        return try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { !own.contains($0) }.sorted()
    }

    func testEveryReadingSurvivesAndTheFileShrinks() async throws {
        try await makeStore()
        let rowsBefore = try contents(), schemaBefore = try schema()
        var seen: [Double] = []
        let report = try CompactStorage.rebuild(at: path, progress: { seen.append($0) })

        XCTAssertEqual(try contents(), rowsBefore)
        XCTAssertEqual(try schema(), schemaBefore)
        XCTAssertLessThan(Double(report.bytesAfter), Double(report.bytesBefore) * 0.75)
        XCTAssertGreaterThan(report.rows, 48_000)
        XCTAssertEqual(seen, seen.sorted(), "progress went backwards")
        XCTAssertEqual(seen.last, 1)
        let stillLarge = try raw { db in try CompactStorage.tables.filter { try !CompactStorage.isWithoutRowID(db, table: $0) } }
        XCTAssertEqual(stillLarge, [])
        XCTAssertEqual(try leftovers(), ["whoop.sqlite.before-compact"])
        CompactStorage.discardPrevious(at: path)
        XCTAssertEqual(try leftovers(), [])
    }

    /// The watermark is compared across launches: a changed value would re-score everything once, and one that
    /// stopped moving would leave new nights unscored.
    func testFingerprintsAreUnchangedAndStillMoveForEachStream() async throws {
        try await makeStore()
        func prints(_ s: WhoopStore) async throws -> [String] {
            [try await s.analysisFingerprint(),
             try await s.dayStreamFingerprint(deviceId: "my-whoop", from: 1_790_000_000, to: 1_790_200_000)]
        }
        let before = try await prints(WhoopStore(path: path))
        _ = try CompactStorage.rebuild(at: path)
        let store = try await WhoopStore(path: path)
        let after = try await prints(store)
        XCTAssertEqual(after, before)

        var last = after[0]
        for table in CompactStorage.frontierTables {
            let insert: String
            switch table {
            case "rrInterval": insert = "(deviceId, ts, rrMs) VALUES ('my-whoop', 5, 800)"
            case "spo2Sample": insert = "(deviceId, ts, red, ir) VALUES ('my-whoop', 5, 1, 1)"
            case "gravitySample": insert = "(deviceId, ts, x, y, z) VALUES ('my-whoop', 5, 0, 0, 1)"
            default: insert = "(deviceId, ts, raw) VALUES ('my-whoop', 5, 1)"
            }
            try await store.runForTest("INSERT INTO \(table) \(insert)")
            let moved = try await store.analysisFingerprint()
            XCTAssertNotEqual(moved, last, "\(table) no longer moves the watermark")
            try await store.runForTest("INSERT INTO \(table) \(insert) ON CONFLICT DO NOTHING")
            let idle = try await store.analysisFingerprint()
            XCTAssertEqual(idle, moved, "\(table): a duplicate moved the watermark")
            last = moved
        }
    }

    /// The ordinary write path still counts only new rows, with the counter's trigger in place.
    func testNewReadingsAreStoredAfterwards() async throws {
        try await makeStore(seconds: 50)
        _ = try CompactStorage.rebuild(at: path)
        let store = try await WhoopStore(path: path)
        var streams = Streams()
        streams.hr = [HRSample(ts: 1_800_000_000, bpm: 61)]
        streams.rr = [RRInterval(ts: 1_800_000_000, rrMs: 980), RRInterval(ts: 1_800_000_000, rrMs: 980)]
        let first = try await store.insert(streams, deviceId: "my-whoop")
        XCTAssertEqual(first.hr, 1)
        XCTAssertEqual(first.rr, 2)
        let again = try await store.insert(streams, deviceId: "my-whoop")
        XCTAssertEqual(again.hr, 0)
        XCTAssertEqual(again.rr, 0)
    }

    func testStoppingPartwayLeavesTheStoreAlone() async throws {
        try await makeStore(seconds: 1_500)
        let before = try contents()
        for allowed in [0, 1, 40, 60] {
            var asked = 0
            XCTAssertThrowsError(try CompactStorage.rebuild(at: path, keepGoing: { asked += 1; return asked <= allowed })) {
                XCTAssertEqual($0 as? CompactStorage.Failure, .stopped)
            }
            XCTAssertEqual(try contents(), before)
            XCTAssertEqual(try leftovers(), [])
        }
        let canStill = try await WhoopStore(path: path).canShrink()
        XCTAssertTrue(canStill)
    }

    /// Readings committed to the log but not yet folded into the main file must make it across.
    func testReadingsStillInTheLogAreCarried() async throws {
        try await makeStore(seconds: 200)
        let store = try await WhoopStore(path: path)
        var streams = Streams()
        streams.hr = [HRSample(ts: 1_800_000_123, bpm: 77)]
        _ = try await store.insert(streams, deviceId: "my-whoop")
        XCTAssertGreaterThan(CompactStorage.fileSize(path + "-wal"), 0)
        _ = try CompactStorage.rebuild(at: path)
        let found = try raw { try Int.fetchOne($0, sql: "SELECT bpm FROM hrSample WHERE ts = 1800000123") }
        XCTAssertEqual(found, 77)
        _ = store
    }

    func testPuttingTheOldFileBack() async throws {
        try await makeStore(seconds: 200)
        let before = try contents()
        _ = try CompactStorage.rebuild(at: path)
        try CompactStorage.restorePrevious(at: path)
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(try leftovers(), [])
        let canStill = try await WhoopStore(path: path).canShrink()
        XCTAssertTrue(canStill)
    }

    /// Killed while copying, or between the swap and the clean-up: the next launch finds a whole store.
    func testLeftoversOfAKilledAttemptAreCleared() async throws {
        try await makeStore(seconds: 200)
        let before = try contents()
        try Data("half a copy".utf8).write(to: URL(fileURLWithPath: CompactStorage.stagedPath(path)))
        try FileManager.default.linkItem(atPath: path, toPath: CompactStorage.previousPath(path))
        CompactStorage.removeLeftovers(at: path)
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(try leftovers(), [])
    }

    /// The app's route: asked once, before the first open, and never again in the same run.
    func testTheFirstOpenShrinksAndOnlyTheFirst() async throws {
        try await makeStore(seconds: 200)
        // `makeStore` opened this path already, and only a first open may replace a file.
        let moved = dir.appendingPathComponent("second.sqlite").path
        try FileManager.default.copyItem(atPath: path, toPath: moved)
        let asked = Counter()
        WhoopStore.beforeFirstOpen = { p in
            guard p == moved else { return false }
            asked.add()
            return (try? CompactStorage.rebuild(at: p)) != nil
        }
        defer { WhoopStore.beforeFirstOpen = nil }
        let first = try await WhoopStore(path: moved)
        let second = try await WhoopStore(path: moved)
        let large = try await [first.canShrink(), second.canShrink()]
        XCTAssertEqual(large, [false, false])
        XCTAssertEqual(asked.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: CompactStorage.previousPath(moved)))
    }

    /// If the replacement will not open, the readings come back rather than an empty app.
    func testAReplacementThatWillNotOpenIsUndone() async throws {
        try await makeStore(seconds: 200)
        let moved = dir.appendingPathComponent("second.sqlite").path
        try FileManager.default.copyItem(atPath: path, toPath: moved)
        WhoopStore.beforeFirstOpen = { p in
            guard p == moved, (try? CompactStorage.rebuild(at: p)) != nil else { return false }
            try? Data(repeating: 0x5A, count: 8_192).write(to: URL(fileURLWithPath: p))
            return true
        }
        defer { WhoopStore.beforeFirstOpen = nil }
        let store = try await WhoopStore(path: moved)
        let rows = try await store.hrFingerprint().count
        XCTAssertEqual(rows, 400)
        let canStill = try await store.canShrink()
        XCTAssertTrue(canStill)
    }

    func testShrinkingTwiceIsHarmless() async throws {
        try await makeStore(seconds: 300)
        let before = try contents()
        _ = try CompactStorage.rebuild(at: path)
        let print1 = try await WhoopStore(path: path).analysisFingerprint()
        _ = try CompactStorage.rebuild(at: path)
        let print2 = try await WhoopStore(path: path).analysisFingerprint()
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(print1, print2)
        let canStill = try await WhoopStore(path: path).canShrink()
        XCTAssertFalse(canStill)
    }

    /// "Any WHOOP 5 beats?" must not walk every beat of a strap that has none.
    func testTheOwnerCheckUsesTheSourceIndex() async throws {
        for shrink in [false, true] {
            if !shrink { try await makeStore(seconds: 300) }
            if shrink { _ = try CompactStorage.rebuild(at: path) }
            let plan = try raw { try Row.fetchAll($0, sql: """
                EXPLAIN QUERY PLAN SELECT EXISTS(SELECT 1 FROM rrInterval WHERE +deviceId = 'my-whoop' AND srcChannel IN (5, 6, 7))
                """).map { $0["detail"] as String } }
            XCTAssertTrue(plan.contains { $0.contains("rrInterval_source_suspect") }, "\(plan)")
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return n }
}

extension WhoopStore {
    func runForTest(_ sql: String) throws { try syncWrite { try $0.execute(sql: sql) } }
}
