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
    /// 12.2.4: when in the day it is taken ("morning", "midday", "evening", "bedtime"); nil = any time.
    /// Optional so logs and backups written before 12.2.4 decode unchanged.
    var timing: String?

    init(id: UUID = UUID(), name: String, dose: String = "", timesPerDay: Int = 1, createdAt: Date = Date(),
         timing: String? = nil) {
        self.id = id; self.name = name; self.dose = dose; self.timing = timing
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
    /// 12.2.5: local day → supplement id → doses per day THAT DAY. A past day is scored against the plan
    /// it was recorded under, so adding a supplement or raising "doses per day" no longer rewrites the
    /// streak and the 7-day rings. Optional on disk: logs and backups from before 12.2.5 decode unchanged.
    var plans: [String: [String: Int]] = [:]

    init(supplements: [Supplement] = [], taken: [String: [String: Int]] = [:],
         plans: [String: [String: Int]] = [:]) {
        self.supplements = supplements; self.taken = taken; self.plans = plans
    }

    private enum CodingKeys: String, CodingKey { case supplements, taken, plans }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        supplements = try c.decodeIfPresent([Supplement].self, forKey: .supplements) ?? []
        taken = try c.decodeIfPresent([String: [String: Int]].self, forKey: .taken) ?? [:]
        plans = try c.decodeIfPresent([String: [String: Int]].self, forKey: .plans) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(supplements, forKey: .supplements)
        try c.encode(taken, forKey: .taken)
        if !plans.isEmpty { try c.encode(plans, forKey: .plans) }
    }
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
        dosesTaken(supplement, day: day) >= plan(for: supplement, day: day)
    }

    /// Tick one dose off. Tapping a row that is already complete undoes one instead, so a mistaken
    /// tap on a done row is always recoverable with one more tap.
    func toggle(_ supplement: Supplement, day: String? = nil) {
        let day = day ?? Repository.dayString(Date())
        let had = dosesTaken(supplement, day: day)
        if had >= plan(for: supplement, day: day) { setTaken(had - 1, for: supplement, day: day) }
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
        // 12.2.5: remember the plan this day was recorded under (see `SupplementState.plans`).
        if state.plans[day]?[supplement.id.uuidString] == nil {
            state.plans[day, default: [:]][supplement.id.uuidString] = supplement.timesPerDay
        }
    }

    /// 12.2.5: the doses per day `supplement` had on `day`: the plan it was recorded under, else today's.
    func plan(for supplement: Supplement, day: String) -> Int {
        state.plans[day]?[supplement.id.uuidString] ?? supplement.timesPerDay
    }

    /// 12.2.5: whether `supplement` was part of the list on `day`. Added later and never recorded on that
    /// day means it did not exist yet, so it must not turn a finished past day into a missed one.
    private func isInList(_ supplement: Supplement, on day: String) -> Bool {
        if state.plans[day]?[supplement.id.uuidString] != nil { return true }
        if (state.taken[day]?[supplement.id.uuidString] ?? 0) > 0 { return true }
        return Repository.dayString(supplement.createdAt) <= day
    }

    /// Backfill one day's doses for a supplement (12.2.1): set the taken count directly, clamped to
    /// the plan. Used by the history rows' backfill control and by CSV import; a backfilled day is
    /// indistinguishable from a ticked one on purpose — both are "this happened".
    func setDosesTaken(_ count: Int, for supplement: Supplement, day: String) {
        setTaken(max(0, min(count, plan(for: supplement, day: day))), for: supplement, day: day)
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
    /// taken/count/doses. A row whose `taken` is 0 or empty records the day as not taken only
    /// when nothing is stored for it yet; an import never lowers a stored count (12.2.2). Supplement names fold onto existing rows case- and
    /// whitespace-insensitively; anything new is added. Pure state in, state out — the caller saves.
    @discardableResult
    static func importCSV(_ text: String, into state: inout SupplementState) -> ImportResult {
        let table = LabMarkerCsvImport.publicTable(text)
        var result = ImportResult()
        guard !table.rows.isEmpty else { return result }

        // Exact header names are claimed first for every field, then loose "contains" matches fill
        // the gaps, and a column claimed by one field is never reused by another — so a hand-made
        // file with `taken_at` (a date) cannot be read as the taken COUNT, nor `doses_per_day` as
        // the day (12.2.2).
        var claimed = Set<String>()
        func exact(_ names: [String]) -> String? {
            for e in names where table.headers.contains(e) && !claimed.contains(e) { claimed.insert(e); return e }
            return nil
        }
        func loose(_ parts: [String]) -> String? {
            for h in table.headers where !claimed.contains(h) {
                if parts.contains(where: { h.contains($0) }) { claimed.insert(h); return h }
            }
            return nil
        }
        var dateCol = exact(["date", "day", "taken_at", "takenat"])
        var nameCol = exact(["supplement", "name", "item", "supplement_name"])
        var doseCol = exact(["dose", "strength", "amount"])
        var plannedCol = exact(["planned", "per_day", "doses_per_day", "times_per_day"])
        var takenCol = exact(["taken", "count", "doses", "doses_taken"])
        let timingCol = exact(["timing", "time_of_day", "when"])   // 12.2.5
        if dateCol == nil { dateCol = loose(["date", "day"]) }
        if nameCol == nil { nameCol = loose(["supplement", "name"]) }
        if doseCol == nil { doseCol = loose(["dose"]) }
        if plannedCol == nil { plannedCol = loose(["planned", "per_day"]) }
        if takenCol == nil { takenCol = loose(["taken", "count"]) }

        // Name → existing supplement, folded so "vitamin d" matches "Vitamin D".
        func fold(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var byFoldedName: [String: Supplement] = [:]
        for s in state.supplements { byFoldedName[fold(s.name)] = s }

        // (day, folded name) → last row wins, matching the other importers' duplicate rule.
        var pending: [(day: String, name: String, dose: String, planned: Int?, taken: Int, timing: String?)] = []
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
            let timing = timingCol.flatMap { row[$0] }?.trimmingCharacters(in: .whitespacesAndNewlines)
            pending.append((day, name, dose, planned, taken, (timing?.isEmpty ?? true) ? nil : timing?.lowercased()))
        }

        // A supplement the file introduces is dated from the first day the file has it, so its history
        // does not predate its own creation.
        var firstDay: [String: String] = [:]
        for p in pending { let k = fold(p.name); firstDay[k] = min(firstDay[k] ?? p.day, p.day) }
        let dayParser: DateFormatter = {
            let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current; f.dateFormat = "yyyy-MM-dd"
            return f
        }()

        // Apply in file order. Within the file the last duplicate wins; against what is already
        // stored, an import only ever ADDS doses — re-importing an older table must never undo
        // doses ticked since it was exported (12.2.2).
        var fileCounts: [String: [String: Int]] = [:]
        var matchedIds = Set<UUID>()
        var addedIds = Set<UUID>()
        for p in pending {
            let key = fold(p.name)
            let supplement: Supplement
            if let existing = byFoldedName[key] {
                supplement = existing
                if !addedIds.contains(existing.id) { matchedIds.insert(existing.id) }
            } else {
                let created = firstDay[key].flatMap { dayParser.date(from: $0) } ?? Date()
                let fresh = Supplement(name: p.name, dose: p.dose, timesPerDay: p.planned ?? 1,
                                       createdAt: min(created, Date()), timing: p.timing)
                state.supplements.append(fresh)
                byFoldedName[key] = fresh
                addedIds.insert(fresh.id)
                supplement = fresh
                result.supplementsAdded += 1
            }
            // Clamp to the supplement's OWN plan — the file's `planned` must not let a count exceed
            // what the list says is a full day (that would draw >100% on the day header).
            let plan = supplement.timesPerDay
            fileCounts[p.day, default: [:]][supplement.id.uuidString] = min(p.taken, plan)
            result.dosesRecorded += 1
            result.earliestDay = min(result.earliestDay ?? p.day, p.day)
            result.latestDay = max(result.latestDay ?? p.day, p.day)
        }
        for (day, counts) in fileCounts {
            for (id, n) in counts {
                // -1 for "nothing stored" so an explicit 0 can still record a missed day.
                if n > (state.taken[day]?[id] ?? -1) {
                    state.taken[day, default: [:]][id] = n
                    if state.plans[day]?[id] == nil,
                       let plan = state.supplements.first(where: { $0.id.uuidString == id })?.timesPerDay {
                        state.plans[day, default: [:]][id] = plan
                    }
                }
            }
        }
        result.supplementsMatched = matchedIds.subtracting(addedIds).count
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
        // Trim stray spaces from the name and dose ("Cordyceps ", " 500 mg") so the list, the CSV
        // table and import matching all see the same text (12.2.2).
        var supplement = supplement
        supplement.name = supplement.name.trimmingCharacters(in: .whitespacesAndNewlines)
        supplement.dose = supplement.dose.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = state.supplements
        if let i = list.firstIndex(where: { $0.id == supplement.id }) { list[i] = supplement }
        else { list.append(supplement) }
        var next = state
        next.supplements = list
        // 12.2.5: a plan edit applies from today on; days already recorded keep the plan they had.
        let today = Repository.dayString(Date())
        if next.plans[today]?[supplement.id.uuidString] != nil {
            next.plans[today]?[supplement.id.uuidString] = supplement.timesPerDay
        }
        state = next
    }

    /// Remove a supplement and its per-day counts (the history would otherwise point at nothing).
    func remove(_ id: UUID) {
        state.supplements.removeAll { $0.id == id }
        for (day, var counts) in state.taken {
            counts.removeValue(forKey: id.uuidString)
            if counts.isEmpty { state.taken.removeValue(forKey: day) } else { state.taken[day] = counts }
        }
        for (day, var plans) in state.plans {
            plans.removeValue(forKey: id.uuidString)
            if plans.isEmpty { state.plans.removeValue(forKey: day) } else { state.plans[day] = plans }
        }
    }

    /// The last `n` local days with the list's plan, newest first, even an empty day between entries.
    func recentDays(_ n: Int = 7, now: Date = Date()) -> [String] {
        var out: [String] = []
        for offset in 0..<max(1, n) { out.append(Repository.dayString(Self.daysAgo(offset, from: now))) }
        return out
    }

    /// 12.2.5: calendar-day arithmetic. Subtracting 86,400 s lands on the wrong date across a daylight-saving
    /// change (a 23 or 25 hour day), skipping or repeating one.
    private static func daysAgo(_ offset: Int, from now: Date) -> Date {
        Calendar.current.date(byAdding: .day, value: -offset, to: now) ?? now.addingTimeInterval(-Double(offset) * 86_400)
    }

    /// 12.2.4: planned and taken doses for one day across the whole list (taken clamped to each plan).
    func dayTotals(_ day: String) -> (taken: Int, planned: Int) {
        let inList = supplements.filter { isInList($0, on: day) }
        let planned = inList.reduce(0) { $0 + plan(for: $1, day: day) }
        let taken = inList.reduce(0) { $0 + min(plan(for: $1, day: day), dosesTaken($1, day: day)) }
        return (taken, planned)
    }

    /// 12.2.4: mark every supplement's full plan taken for `day`, keeping any extra already recorded.
    func completeDay(_ day: String) {
        for s in supplements {
            setDosesTaken(max(dosesTaken(s, day: day), plan(for: s, day: day)), for: s, day: day)
        }
    }

    /// 12.2.4: consecutive fully-taken days, counting back from today. An unfinished today does not
    /// break the streak (the day is not over), it just is not counted yet.
    func streak(now: Date = Date()) -> Int {
        guard !supplements.isEmpty else { return 0 }
        var count = 0
        for offset in 0..<366 {
            let day = Repository.dayString(Self.daysAgo(offset, from: now))
            let t = dayTotals(day)
            if t.planned > 0, t.taken >= t.planned { count += 1 }
            else if offset == 0 { continue }
            else { break }
        }
        return count
    }

    /// Whole log as a table: one row per supplement per day with counts.
    static func csv(_ state: SupplementState) -> String {
        func cell(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var rows = ["date,supplement,dose,planned,taken,status,timing"]
        for day in state.taken.keys.sorted() {
            for s in state.supplements.sorted(by: { $0.name < $1.name }) {
                guard let n = state.taken[day]?[s.id.uuidString], n > 0 else { continue }
                let status = n >= s.timesPerDay ? "complete" : "partial"
                rows.append([day, cell(s.name), cell(s.dose), String(s.timesPerDay), String(n), status,
                             cell(s.timing ?? "")].joined(separator: ","))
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
