import Foundation
import GRDB

/// Rebuilds a store file with its six per-second tables stored once per row instead of twice.
///
/// Each of those tables has a text + time primary key, which SQLite keeps as a table AND a separate key
/// index holding the same strap id and timestamp again. `WITHOUT ROWID` stores the row in the key itself.
/// Same columns, same key, same values: only the layout changes, so every query reads as before.
///
/// Not a migration. It rewrites the whole file, which takes minutes on a large store, and a migration runs
/// inside every open, including the ones iOS makes in the background. The app asks for it once, on screen.
/// The new file is built beside the store, compared with it row by row, and only then takes its place; the
/// store itself is never written to. An older layout stays valid, so a store nobody shrinks works unchanged.
public enum CompactStorage {

    /// The tables that hold practically all of a large store.
    public static let tables = ["hrSample", "rrInterval", "spo2Sample", "skinTempSample",
                                "respSample", "gravitySample"]

    /// The rebuilt tables whose insert frontier `analysisFingerprint` reads. `hrSample` is counted instead.
    static let frontierTables = ["rrInterval", "spo2Sample", "skinTempSample", "respSample", "gravitySample"]

    /// One row per rebuilt table: how many rows have ever been inserted, continuing from the old table's
    /// highest rowid. A table without rowids has no such frontier of its own.
    static let counterTable = "compactStream"

    public enum Failure: LocalizedError, Equatable {
        case stopped
        case notEnoughSpace(needed: Int64, free: Int64)
        case storeBusy
        case mismatch(table: String)
        case damaged(String)

        public var errorDescription: String? {
            switch self {
            case .stopped: return "stopped before it finished"
            case .notEnoughSpace(let needed, let free): return "needs \(needed) bytes free, has \(free)"
            case .storeBusy: return "the store still had unsaved changes in its log"
            case .mismatch(let table): return "the new copy of \(table) did not match"
            case .damaged(let why): return "the new copy failed its check: \(why)"
            }
        }
    }

    public struct Report: Equatable, Sendable {
        public let bytesBefore: Int64
        public let bytesAfter: Int64
        public let rows: Int
        public let seconds: Double
    }

    // MARK: - Paths

    static func stagedPath(_ path: String) -> String { path + ".compacting" }
    static func previousPath(_ path: String) -> String { path + ".before-compact" }

    // MARK: - Layout

    static func isWithoutRowID(_ db: Database, table: String, schema: String = "main") throws -> Bool {
        let sql = try String.fetchOne(db, sql: "SELECT sql FROM \(schema).sqlite_master WHERE type = 'table' AND name = ?",
                                      arguments: [table])
        return sql.map(endsWithoutRowID) ?? false
    }

    private static func endsWithoutRowID(_ sql: String) -> Bool {
        sql.uppercased().split(whereSeparator: \.isWhitespace).suffix(2).elementsEqual(["WITHOUT", "ROWID"])
    }

    /// The highest number of inserts `table` has seen: its counter once rebuilt, its highest rowid before.
    static func insertFrontier(_ db: Database, table: String) throws -> Int {
        if try isWithoutRowID(db, table: table) {
            return try Int.fetchOne(db, sql: "SELECT inserted FROM \(counterTable) WHERE tbl = ?", arguments: [table]) ?? 0
        }
        return try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(rowid), 0) FROM \(table)") ?? 0
    }

    // MARK: - Rebuild

    /// Rebuild the store at `path` in place. No connection to it may be open in this process.
    ///
    /// On any error the store is exactly as it was and the partial copy is gone. On success the previous file
    /// is kept beside the new one until `discardPrevious`, so a new file that will not open can be undone with
    /// `restorePrevious`.
    /// - Parameter keepGoing: asked several times a second; `false` stops with `.stopped`.
    /// - Parameter progress: 0...1.
    public static func rebuild(at path: String,
                               keepGoing: @escaping () -> Bool = { true },
                               progress: @escaping (Double) -> Void = { _ in }) throws -> Report {
        let started = DispatchTime.now().uptimeNanoseconds
        let fm = FileManager.default
        let staged = stagedPath(path)
        removeStore(staged)
        var finished = false
        defer { if !finished { removeStore(staged) } }

        let before = fileSize(path) + fileSize(path + "-wal")
        try requireSpace(for: before, at: path)

        let rows: Int
        do {
            var config = Configuration()
            config.busyMode = .timeout(10)
            config.prepareDatabase { db in
                try db.execute(sql: "PRAGMA cache_size = -32000")
                try db.execute(sql: "PRAGMA mmap_size = 268435456")
            }
            let source = try DatabaseQueue(path: path, configuration: config)
            rows = try source.inDatabase { db in
                // Fold the log in, so the main file alone is the whole store when it is replaced.
                try foldLog(db)
                try createEmptyCopy(of: db, at: staged)
                try db.execute(sql: "ATTACH DATABASE ? AS fresh", arguments: [staged])
                defer { try? db.execute(sql: "DETACH DATABASE fresh") }
                try db.execute(sql: "PRAGMA fresh.journal_mode = OFF")
                try db.execute(sql: "PRAGMA fresh.synchronous = OFF")
                try db.execute(sql: "PRAGMA fresh.cache_size = -32000")
                // Held from the first row copied to the last row compared: nothing else can write meanwhile.
                try db.execute(sql: "BEGIN IMMEDIATE")
                do {
                    let count = try copyAndCompare(db, keepGoing: keepGoing, progress: progress)
                    try db.execute(sql: "COMMIT")
                    return count
                } catch {
                    try? db.execute(sql: "ROLLBACK")
                    throw error
                }
            }
            try source.close()
        }

        guard keepGoing() else { throw Failure.stopped }
        // On disk before it is trusted, then read back by a connection that never saw it written.
        try sync(staged)
        if let complaint = DatabaseIntegrity.quickCheckFailure(atPath: staged) { throw Failure.damaged(complaint) }
        removeStore(staged, sidecarsOnly: true)
        guard keepGoing() else { throw Failure.stopped }
        guard fileSize(path + "-wal") == 0 else { throw Failure.storeBusy }

        copyAttributes(from: path, to: staged)
        let after = fileSize(staged)
        // The old file gets a second name, then the new one takes the store's name in a single step: there is
        // no moment at which a crash would leave the store's name empty.
        let previous = previousPath(path)
        if fm.fileExists(atPath: previous) { try fm.removeItem(atPath: previous) }
        try fm.linkItem(atPath: path, toPath: previous)
        guard rename(staged, path) == 0 else {
            let code = errno
            try? fm.removeItem(atPath: previous)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        finished = true
        for suffix in ["-wal", "-shm"] { try? fm.removeItem(atPath: path + suffix) }
        progress(1)
        return Report(bytesBefore: before, bytesAfter: after, rows: rows,
                      seconds: Double(DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000_000)
    }

    /// Put back the file `rebuild` replaced. For a rebuilt store that would not open.
    public static func restorePrevious(at path: String) throws {
        let previous = previousPath(path)
        guard FileManager.default.fileExists(atPath: previous) else { return }
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        guard rename(previous, path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Free the space the replaced file still takes. Call once the rebuilt store has opened.
    public static func discardPrevious(at path: String) {
        try? FileManager.default.removeItem(atPath: previousPath(path))
    }

    /// Clear what an attempt that was killed partway left behind. Never touches the store.
    static func removeLeftovers(at path: String) {
        removeStore(stagedPath(path))
        // A second name for the store itself (killed before the swap), or the old file after a finished one.
        // Either way the store's own name holds a complete, checked store.
        if FileManager.default.fileExists(atPath: path) { discardPrevious(at: path) }
    }

    // MARK: - Steps

    private static func foldLog(_ db: Database) throws {
        let busy = try Int.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)") ?? 0
        if busy != 0 { throw Failure.storeBusy }
    }

    /// Every table of the store, empty, with the six rewritten. Indexes come after the rows.
    private static func createEmptyCopy(of db: Database, at staged: String) throws {
        let creates = try Row.fetchAll(db, sql: """
            SELECT name, sql FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY rowid
            """)
        let header = try ["user_version", "application_id"].map { ($0, try Int.fetchOne(db, sql: "PRAGMA \($0)") ?? 0) }
        let fresh = try DatabaseQueue(path: staged)
        try fresh.inDatabase { out in
            for (key, value) in header { try out.execute(sql: "PRAGMA \(key) = \(value)") }
            for row in creates {
                let name: String = row["name"], sql: String = row["sql"]
                let rewrite = tables.contains(name) && !endsWithoutRowID(sql)
                try out.execute(sql: rewrite ? sql + " WITHOUT ROWID" : sql)
            }
            try out.execute(sql: """
                CREATE TABLE IF NOT EXISTS \(counterTable) (tbl TEXT NOT NULL PRIMARY KEY, inserted INTEGER NOT NULL)
                """)
        }
        try fresh.close()
    }

    private static func copyAndCompare(_ db: Database, keepGoing: () -> Bool,
                                       progress: (Double) -> Void) throws -> Int {
        let present = try String.fetchAll(db, sql: """
            SELECT name FROM main.sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
            """)
        let big = tables.filter(present.contains)
        let small = present.filter { !tables.contains($0) && $0 != counterTable }

        for table in small {
            guard keepGoing() else { throw Failure.stopped }
            try copySmall(db, table: table)
        }
        if try db.tableExists("sqlite_sequence", in: "main") {
            try db.execute(sql: "DELETE FROM fresh.sqlite_sequence")
            try db.execute(sql: "INSERT INTO fresh.sqlite_sequence SELECT * FROM main.sqlite_sequence")
        }

        // Progress by table: the six are within a few percent of each other in rows on a real store.
        var rows = 0
        for (i, table) in big.enumerated() {
            let share = 0.92 / Double(big.count)
            rows += try copyBig(db, table: table, keepGoing: keepGoing) { progress((Double(i) + $0) * share) }
        }

        for table in frontierTables where big.contains(table) {
            let frontier = try insertFrontier(db, table: table)
            try db.execute(sql: "INSERT OR REPLACE INTO fresh.\(counterTable) (tbl, inserted) VALUES (?, ?)",
                           arguments: [table, frontier])
        }
        try createIndexesAndTriggers(db, keepGoing: keepGoing)
        progress(0.95)
        return rows
    }

    private static func columns(_ db: Database, _ table: String) throws -> [Row] {
        try Row.fetchAll(db, sql: "PRAGMA main.table_info(\(quoted(table)))")
    }

    private static func quoted(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Copied with their rowids, which some reads use to break ties, then compared both ways.
    private static func copySmall(_ db: Database, table: String) throws {
        let info = try columns(db, table)
        let names = info.map { quoted($0["name"]) }.joined(separator: ", ")
        let keys = info.filter { ($0["pk"] as Int) > 0 }
        let keyIsRowID = keys.count == 1 && (keys[0]["type"] as String).uppercased() == "INTEGER"
        let sql = try String.fetchOne(db, sql: "SELECT sql FROM main.sqlite_master WHERE type = 'table' AND name = ?",
                                      arguments: [table]) ?? ""
        let list = keyIsRowID || endsWithoutRowID(sql) ? names : "rowid, " + names
        let t = quoted(table)
        try db.execute(sql: "INSERT INTO fresh.\(t) (\(list)) SELECT \(list) FROM main.\(t)")
        for (a, b) in [("main", "fresh"), ("fresh", "main")] {
            if try Row.fetchOne(db, sql: "SELECT \(list) FROM \(a).\(t) EXCEPT SELECT \(list) FROM \(b).\(t) LIMIT 1") != nil {
                throw Failure.mismatch(table: table)
            }
        }
    }

    /// How much of one strap's timeline is copied between two looks at `keepGoing`.
    private static let windowSeconds = 86_400

    /// Copy one per-second table in key order, a day of one strap at a time, comparing each day with its
    /// source before moving on.
    private static func copyBig(_ db: Database, table: String, keepGoing: () -> Bool,
                                progress: (Double) -> Void) throws -> Int {
        let info = try columns(db, table)
        let names = info.map { $0["name"] as String }
        let keys = info.filter { ($0["pk"] as Int) > 0 }.sorted { ($0["pk"] as Int) < ($1["pk"] as Int) }
            .map { $0["name"] as String }
        let list = names.map(quoted).joined(separator: ", ")
        let order = keys.map(quoted).joined(separator: ", ")
        let onKey = keys.map { "n.\(quoted($0)) = o.\(quoted($0))" }.joined(separator: " AND ")
        let same = names.filter { !keys.contains($0) }.map { "n.\(quoted($0)) IS o.\(quoted($0))" }
        let equal = same.isEmpty ? "1" : same.joined(separator: " AND ")

        let devices = try Row.fetchAll(db, sql: """
            SELECT deviceId AS d, MIN(ts) AS lo, MAX(ts) AS hi FROM main.\(table) GROUP BY deviceId ORDER BY deviceId
            """)
        let copy = try db.makeStatement(sql: """
            INSERT INTO fresh.\(table) (\(list)) SELECT \(list) FROM main.\(table)
            WHERE deviceId = :d AND ts >= :f AND ts < :t ORDER BY \(order)
            """)
        // Every source row must find its twin with equal values. With equal counts that is equality.
        let matched = try db.makeStatement(sql: """
            SELECT COUNT(*) FROM main.\(table) AS o CROSS JOIN fresh.\(table) AS n ON \(onKey)
            WHERE o.deviceId = :d AND o.ts >= :f AND o.ts < :t AND \(equal)
            """)
        let next = try db.makeStatement(sql: "SELECT MIN(ts) FROM main.\(table) WHERE deviceId = :d AND ts >= :f")

        var total = 0
        for (i, device) in devices.enumerated() {
            let id: String = device["d"], lo: Int = device["lo"], hi: Int = device["hi"]
            var from: Int? = lo
            while let start = from {
                guard keepGoing() else { throw Failure.stopped }
                let end = start + windowSeconds
                let window: StatementArguments = ["d": id, "f": start, "t": end]
                try copy.execute(arguments: window)
                let copied = db.changesCount
                guard try Int.fetchOne(matched, arguments: window) == copied else { throw Failure.mismatch(table: table) }
                total += copied
                let done = hi > lo ? min(1, Double(end - lo) / Double(hi - lo)) : 1
                progress((Double(i) + done) / Double(devices.count))
                // A strap with a wrong clock can leave years between two rows: go straight to the next one.
                from = try Int.fetchOne(next, arguments: ["d": id, "f": end])
            }
        }
        let expected = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM main.\(table)") ?? 0
        guard total == expected else { throw Failure.mismatch(table: table) }
        return total
    }

    private static func createIndexesAndTriggers(_ db: Database, keepGoing: () -> Bool) throws {
        let extras = try Row.fetchAll(db, sql: """
            SELECT type, name, sql FROM main.sqlite_master WHERE type IN ('index', 'trigger', 'view') AND sql IS NOT NULL
            """)
        for row in extras {
            guard keepGoing() else { throw Failure.stopped }
            let type: String = row["type"], name: String = row["name"], sql: String = row["sql"]
            if type == "trigger", name.hasPrefix(counterTable + "_") { continue }
            try db.execute(sql: try inFresh(sql, type: type, name: name))
        }
        for table in frontierTables where try db.tableExists(table, in: "fresh") {
            try db.execute(sql: """
                CREATE TRIGGER fresh.\(counterTable)_\(table) AFTER INSERT ON \(table)
                BEGIN UPDATE \(counterTable) SET inserted = inserted + 1 WHERE tbl = '\(table)'; END
                """)
        }
    }

    /// `CREATE INDEX "name" …` as SQLite stored it, pointed at the attached copy.
    private static func inFresh(_ sql: String, type: String, name: String) throws -> String {
        for spelled in [quoted(name), "`\(name)`", "[\(name)]", name] {
            for prefix in ["CREATE \(type.uppercased()) ", "CREATE UNIQUE \(type.uppercased()) "]
            where sql.uppercased().hasPrefix(prefix) && sql.dropFirst(prefix.count).hasPrefix(spelled) {
                return sql.prefix(prefix.count) + "fresh." + sql.dropFirst(prefix.count)
            }
        }
        throw Failure.damaged("unexpected \(type) \(name)")
    }

    // MARK: - Files

    static func fileSize(_ path: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Room for the new file, which is smaller than the old one, plus a margin for the phone itself.
    public static func bytesNeeded(forStoreOf bytes: Int64) -> Int64 { bytes + 200_000_000 }

    private static func requireSpace(for bytes: Int64, at path: String) throws {
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: (path as NSString).deletingLastPathComponent)
        guard let free = (attrs?[.systemFreeSize] as? NSNumber)?.int64Value, free > 0 else { return }
        let needed = bytesNeeded(forStoreOf: bytes)
        if free < needed { throw Failure.notEnoughSpace(needed: needed, free: free) }
    }

    private static func removeStore(_ path: String, sidecarsOnly: Bool = false) {
        for suffix in (sidecarsOnly ? [] : [""]) + ["-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }

    private static func sync(_ path: String) throws {
        let handle = try FileHandle(forUpdating: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.synchronize()
    }

    /// The store must stay readable while the phone is locked, which on iOS is a property of the file.
    private static func copyAttributes(from: String, to: String) {
        #if os(iOS)
        if let protection = (try? FileManager.default.attributesOfItem(atPath: from))?[.protectionKey] {
            try? FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: to)
        }
        #endif
    }
}

extension WhoopStore {
    /// Whether the open store still keeps its per-second tables in the larger layout.
    public func canShrink() async throws -> Bool {
        try syncRead { db in
            try CompactStorage.tables.contains { try !CompactStorage.isWithoutRowID(db, table: $0) }
        }
    }
}
