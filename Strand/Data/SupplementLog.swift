import Foundation
import WhoopStore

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
