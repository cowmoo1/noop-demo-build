import Foundation
import WhoopStore
import StrandImport

// MARK: - Supplement log (12.2.0) — a preloaded daily list with doses ticked off
//
// The user preloads each supplement once (name, dose as printed on the bottle, times per day), then
// ticks doses off through the day and sees at a glance what is still owed today. History keeps the
// last 7 days so a missed day is visible.
//
// Everything lives in UserDefaults under the whitelisted "supplement.log" settings key (see
// `BackupSettings`), carried in a `.noopbak` exactly like the food log's "food.log" key. Deliberately
// NO metric-series mirroring: taken / not-taken is a checklist, not a number, so it rides the log
// screen, the Coach context and the CSV export only.

/// One preloaded supplement. `dose` is free text as printed on the bottle ("2000 IU", "500 mg").
struct Supplement: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var dose: String
    /// Planned doses per day. The taken count is compared against this.
    var timesPerDay: Int
    var createdAt: Date

    init(id: UUID = UUID(), name: String, dose: String = "", timesPerDay: Int = 1, createdAt: Date = Date()) {
        self.id = id; self.name = name; self.dose = dose
        self.timesPerDay = max(1, min(6, timesPerDay))
        // Truncate to whole seconds: the log is encoded with .secondsSince1970, and a
        // sub-second createdAt can come back a fraction off, which would break state equality
        // after a backup round-trip. Whole seconds encode and decode exactly.
        self.createdAt = Date(timeIntervalSince1970: createdAt.timeIntervalSince1970.rounded())
    }
}

/// The whole stored state as one blob, so a backup restore brings the list and its history atomically.
struct SupplementState: Codable, Equatable, Sendable {
    var supplements: [Supplement] = []
    /// Local day (Repository.dayString) → supplement id → doses taken that day.
    var taken: [String: [String: Int]] = [:]
}

@MainActor
final class SupplementStore: ObservableObject {
    static let shared = SupplementStore()

    @Published private(set) var state: SupplementState { didSet { save() } }

    /// UserDefaults key; also the backup whitelist key (`BackupSettings`), stored as a JSON string.
    static let key = "supplement.log"

    private let d: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.d = defaults
        state = Self.load(from: defaults)
    }

    /// Re-read from UserDefaults (after a backup restore wrote the key).
    func reload() {
        state = Self.load(from: d)
    }

    private static func load(from defaults: UserDefaults) -> SupplementState {
        let raw = defaults.string(forKey: SupplementStore.key) ?? ""
        return (try? JSONDecoder.foodLog.decode(SupplementState.self, from: Data(raw.utf8))) ?? SupplementState()
    }

    var supplements: [Supplement] { state.supplements }

    func dosesTaken(_ supplement: Supplement, day: String) -> Int {
        state.taken[day]?[supplement.id.uuidString] ?? 0
    }

    func isComplete(_ supplement: Supplement, day: String) -> Bool {
        dosesTaken(supplement, day: day) >= supplement.timesPerDay
    }

    /// Tick one dose off. Tapping a row that is already complete undoes one instead, so a mistaken
    /// tap on a done row is always recoverable with one more tap.
    func toggle(_ supplement: Supplement, day: String? = nil) {
        let day = day ?? Repository.dayString(Date())
        let had = dosesTaken(supplement, day: day)
        if had >= supplement.timesPerDay { setTaken(had - 1, for: supplement, day: day) }
        else { setTaken(had + 1, for: supplement, day: day) }
    }

    /// Undo one dose (never below zero).
    func undo(_ supplement: Supplement, day: String? = nil) {
        setTaken(max(0, dosesTaken(supplement, day: day ?? Repository.dayString(Date())) - 1),
                 for: supplement, day: day ?? Repository.dayString(Date()))
    }

    private func setTaken(_ count: Int, for supplement: Supplement, day: String) {
        if state.taken[day] == nil { state.taken[day] = [:] }
        state.taken[day]?[supplement.id.uuidString] = count
    }

    /// Backfill one day's doses for a supplement (12.2.1): set the taken count directly, clamped to
    /// the plan. Used by the history rows' backfill control and by CSV import; a backfilled day is
    /// indistinguishable from a ticked one on purpose — both are "this happened".
    func setDosesTaken(_ count: Int, for supplement: Supplement, day: String) {
        setTaken(max(0, min(count, supplement.timesPerDay)), for: supplement, day: day)
    }

    /// Result of a CSV import (12.2.1): what landed, what matched, what was skipped.
    struct ImportResult: Equatable, Sendable {
        var daysImported = 0
        var supplementsAdded = 0
        var supplementsMatched = 0
        var dosesRecorded = 0
        var skippedRows = 0
        var earliestDay: String?
        var latestDay: String?

        var summary: String {
            var parts = ["\(daysImported) day\(daysImported == 1 ? "" : "s")"]
            if supplementsAdded > 0 { parts.append("\(supplementsAdded) new") }
            if supplementsMatched > 0 { parts.append("\(supplementsMatched) matched") }
            parts.append("\(dosesRecorded) doses")
            var s = parts.joined(separator: ", ")
            if let a = earliestDay, let b = latestDay, a != b { s += " (\(a)–\(b))" }
            if skippedRows > 0 { s += " · \(skippedRows) row\(skippedRows == 1 ? "" : "s") skipped" }
            return s
        }
    }

    /// Import a supplements CSV (12.2.1). Accepts the app's own export shape
    /// (date,supplement,dose,planned,taken,status) and hand-made files with tolerant headers:
    /// date/day/taken_at; supplement/name/item; dose/strength/amount; planned/per_day/doses_per_day;
    /// taken/count/doses. A row whose `taken` is 0 or empty backfills the day as NOT TAKEN, so a
    /// missed day can be recorded too. Supplement names fold onto existing rows case- and
    /// whitespace-insensitively; anything new is added. Pure state in, state out — the caller saves.
    @discardableResult
    static func importCSV(_ text: String, into state: inout SupplementState) -> ImportResult {
        let table = LabMarkerCsvImport.publicTable(text)
        var result = ImportResult()
        guard !table.rows.isEmpty else { return result }

        func resolve(_ exact: [String], _ contains: [String]) -> String? {
            for e in exact where table.headers.contains(e) { return e }
            for h in table.headers {
                if contains.contains(where: { h.contains($0) }) { return h }
            }
            return nil
        }
        let dateCol = resolve(["date", "day", "taken_at", "takenat"], ["date", "day"])
        let nameCol = resolve(["supplement", "name", "item", "supplement_name"], ["supplement", "name"])
        let doseCol = resolve(["dose", "strength", "amount"], ["dose"])
        let plannedCol = resolve(["planned", "per_day", "doses_per_day", "times_per_day"], ["planned", "per_day"])
        let takenCol = resolve(["taken", "count", "doses", "doses_taken"], ["taken", "count"])

        // Name → existing supplement, folded so "vitamin d" matches "Vitamin D".
        func fold(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var byFoldedName: [String: Supplement] = [:]
        for s in state.supplements { byFoldedName[fold(s.name)] = s }

        // (day, folded name) → last row wins, matching the other importers' duplicate rule.
        var pending: [(day: String, name: String, dose: String, planned: Int?, taken: Int)] = []
        for row in table.rows {
            guard let dateKey = dateCol, let nameKey = nameCol,
                  let rawDay = row[dateKey], let day = LabMarkerCsvImport.publicCanonicalDay(rawDay),
                  let rawName = row[nameKey]
            else { result.skippedRows += 1; continue }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { result.skippedRows += 1; continue }

            var planned: Int?
            if let c = plannedCol, let v = row[c], let n = Int(v.trimmingCharacters(in: .whitespaces)), n > 0 {
                planned = max(1, min(6, n))
            }
            var taken = 0
            if let c = takenCol, let v = row[c] {
                let t = v.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty, let n = Int(t) { taken = max(0, n) }
            }
            let dose = doseCol.flatMap { row[$0] }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            pending.append((day, name, dose, planned, taken))
        }

        // Apply in file order so the last duplicate wins.
        for p in pending {
            let key = fold(p.name)
            let supplement: Supplement
            if let existing = byFoldedName[key] {
                supplement = existing
                result.supplementsMatched += 1
            } else {
                let fresh = Supplement(name: p.name, dose: p.dose, timesPerDay: p.planned ?? 1)
                state.supplements.append(fresh)
                byFoldedName[key] = fresh
                supplement = fresh
                result.supplementsAdded += 1
            }
            // A missing/0 planned count falls back to the supplement's own plan.
            let plan = p.planned ?? supplement.timesPerDay
            if state.taken[p.day] == nil { state.taken[p.day] = [:] }
            state.taken[p.day]?[supplement.id.uuidString] = min(p.taken, plan)
            result.dosesRecorded += 1
            result.earliestDay = min(result.earliestDay ?? p.day, p.day)
            result.latestDay = max(result.latestDay ?? p.day, p.day)
        }
        result.daysImported = Set(pending.map(\.day)).count
        return result
    }

    /// Import and save in one step (`state` is read-only outside the store). Nothing is written
    /// when no row was usable.
    @discardableResult
    func applyImport(_ text: String) -> ImportResult {
        var next = state
        let result = Self.importCSV(text, into: &next)
        if result.daysImported > 0 { state = next }
        return result
    }

    /// Add a new supplement or save edits to an existing one.
    func upsert(_ supplement: Supplement) {
        var list = state.supplements
        if let i = list.firstIndex(where: { $0.id == supplement.id }) { list[i] = supplement }
        else { list.append(supplement) }
        state.supplements = list
    }

    /// Remove a supplement and its per-day counts (the history would otherwise point at nothing).
    func remove(_ id: UUID) {
        state.supplements.removeAll { $0.id == id }
        for (day, var counts) in state.taken {
            counts.removeValue(forKey: id.uuidString)
            if counts.isEmpty { state.taken.removeValue(forKey: day) } else { state.taken[day] = counts }
        }
    }

    /// The last `n` local days with the list's plan, newest first, even an empty day between entries.
    func recentDays(_ n: Int = 7, now: Date = Date()) -> [String] {
        var out: [String] = []
        for offset in 0..<max(1, n) {
            out.append(Repository.dayString(now.addingTimeInterval(-Double(offset) * 86_400)))
        }
        return out
    }

    /// Whole log as a table: one row per supplement per day with counts.
    static func csv(_ state: SupplementState) -> String {
        func cell(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var rows = ["date,supplement,dose,planned,taken,status"]
        for day in state.taken.keys.sorted() {
            for s in state.supplements.sorted(by: { $0.name < $1.name }) {
                guard let n = state.taken[day]?[s.id.uuidString], n > 0 else { continue }
                let status = n >= s.timesPerDay ? "complete" : "partial"
                rows.append([day, cell(s.name), cell(s.dose), String(s.timesPerDay), String(n), status].joined(separator: ","))
            }
        }
        return rows.joined(separator: "\n") + "\n"
    }

    private func save() {
        if let data = try? JSONEncoder.foodLog.encode(state), let s = String(data: data, encoding: .utf8) {
            d.set(s, forKey: Self.key)
        }
    }
}
