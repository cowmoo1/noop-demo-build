import Foundation
import WhoopStore

// MARK: - Food log (12.1.8) — AI photo calorie estimates, stored as editable entries
//
// The user snaps a photo of a plate (or of food sitting on a kitchen scale) from the Coach. The Coach's
// own AI provider estimates each item; NOOP does the per-gram arithmetic itself, the user reviews and
// edits, and only the NUMBERS are kept. THE PHOTO IS NEVER WRITTEN ANYWHERE: it is held in memory for
// the one request and dropped when the sheet closes.
//
// Entries live in UserDefaults (like the caffeine log) and are carried in a `.noopbak` through the
// whitelisted `food.log` settings key. Each day's totals are mirrored into the metric-series store under
// the existing "nutrition-csv" source (calories_in / protein_g / carbs_g / fat_g), so Explore, Compare,
// Insights and the energy-balance estimate see food-log days exactly like an imported nutrition CSV.
// A day that has food-log entries is owned by the food log: its totals replace that day's imported
// values. Days without entries are never touched.

/// One logged food item. Every field is user-editable after the fact.
struct FoodEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var at: Date
    var name: String
    /// Portion weight in grams, when known (read off a scale, typed, or estimated).
    var grams: Double?
    /// Energy per 100 g, when the estimate supplied it. With `grams`, NOOP computes `kcal` from it.
    var kcalPer100g: Double?
    var kcal: Double
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?
    /// "ai-photo" / "ai-text" for an AI estimate (possibly edited), "manual" for hand-typed numbers,
    /// "note" for words that are saved but not estimated yet.
    var source: String
    /// True once the user changed any number the AI suggested.
    var edited: Bool
    /// What the user typed, word for word. Optional so 12.1.8 entries and backups still decode.
    var note: String?

    /// Saved words with no numbers yet: left out of every total.
    var isPending: Bool { source == "note" }

    init(id: UUID = UUID(), at: Date, name: String, grams: Double? = nil, kcalPer100g: Double? = nil,
                kcal: Double, proteinG: Double? = nil, carbsG: Double? = nil, fatG: Double? = nil,
                source: String = "manual", edited: Bool = false, note: String? = nil) {
        self.id = id; self.at = at; self.name = name; self.grams = grams; self.kcalPer100g = kcalPer100g
        self.kcal = kcal; self.proteinG = proteinG; self.carbsG = carbsG; self.fatG = fatG
        self.source = source; self.edited = edited; self.note = note
    }

    /// The per-gram arithmetic: when both a weight and an energy density are known, kcal = g × kcal/100 g.
    /// Otherwise the stored `kcal` stands.
    static func computedKcal(grams: Double?, kcalPer100g: Double?) -> Double? {
        guard let g = grams, let d = kcalPer100g, g.isFinite, d.isFinite, g > 0, d >= 0 else { return nil }
        return (g * d / 100).rounded()
    }
}

/// Daily totals for a set of entries — pure, unit-testable.
enum FoodLogMath {
    struct DayTotals: Equatable, Sendable {
        var kcal: Double = 0
        var proteinG: Double = 0
        var carbsG: Double = 0
        var fatG: Double = 0
        var hasProtein = false, hasCarbs = false, hasFat = false
    }

    static func totals(_ entries: [FoodEntry]) -> DayTotals {
        var t = DayTotals()
        for e in entries where !e.isPending {
            t.kcal += max(0, e.kcal)
            if let p = e.proteinG { t.proteinG += max(0, p); t.hasProtein = true }
            if let c = e.carbsG { t.carbsG += max(0, c); t.hasCarbs = true }
            if let f = e.fatG { t.fatG += max(0, f); t.hasFat = true }
        }
        return t
    }
}

@MainActor
final class FoodLogStore: ObservableObject {
    static let shared = FoodLogStore()

    /// All entries, newest first.
    @Published private(set) var entries: [FoodEntry] { didSet { save() } }

    /// UserDefaults key; also the backup whitelist key (`BackupSettings`), stored as a JSON string.
    static let key = "food.log"
    static let sourceId = "nutrition-csv"
    static let metricKeys = ["calories_in", "protein_g", "carbs_g", "fat_g"]

    private let d: UserDefaults

    /// Entries whose estimate is in flight, and the last failure to show the user.
    @Published private(set) var estimating: Set<UUID> = []
    @Published var lastProblem: String?

    init(defaults: UserDefaults = .standard) {
        self.d = defaults
        let raw = defaults.string(forKey: Self.key) ?? ""
        let loaded = (try? JSONDecoder.foodLog.decode([FoodEntry].self, from: Data(raw.utf8))) ?? []
        self.entries = loaded.sorted { $0.at > $1.at }
    }

    /// Re-read from UserDefaults (after a backup restore wrote the key).
    func reload() {
        let raw = d.string(forKey: Self.key) ?? ""
        entries = ((try? JSONDecoder.foodLog.decode([FoodEntry].self, from: Data(raw.utf8))) ?? [])
            .sorted { $0.at > $1.at }
    }

    func entriesOn(day: String) -> [FoodEntry] {
        entries.filter { Repository.dayString($0.at) == day }
    }

    /// Distinct days with entries, newest first.
    var days: [String] {
        var seen = Set<String>(); var out: [String] = []
        for e in entries { let k = Repository.dayString(e.at); if seen.insert(k).inserted { out.append(k) } }
        return out
    }

    /// Save the user's words at once, then fill in the numbers in the background. Lives on the store,
    /// not the sheet, so closing the screen does not cancel it.
    func save(note: String, photoBase64: String?, scaleGrams: Double?, coach: AICoachEngine, repo: Repository) {
        let entry = FoodEntry(at: Date(), name: note, grams: scaleGrams, kcal: 0, source: "note", note: note)
        entries = ([entry] + entries).sorted { $0.at > $1.at }
        estimate(entry, photoBase64: photoBase64, coach: coach, repo: repo)
    }

    /// Estimate one saved note. Tries photo + words first, then words alone. On failure the note stays.
    func estimate(_ entry: FoodEntry, photoBase64: String?, coach: AICoachEngine, repo: Repository) {
        guard entry.isPending, !estimating.contains(entry.id) else { return }
        estimating.insert(entry.id)
        lastProblem = nil
        let words = entry.note ?? entry.name
        Task {
            defer { estimating.remove(entry.id) }
            var items: [FoodEstimateItem] = []
            var problem: String?
            var usedPhoto = false
            let attempts: [String?] = photoBase64 == nil ? [nil] : [photoBase64, nil]
            for photo in attempts where items.isEmpty {
                do {
                    items = try await coach.estimateFood(imageJPEGBase64: photo, scaleGrams: entry.grams, note: words)
                    usedPhoto = photo != nil
                } catch {
                    problem = (error as? AICoachError)?.errorDescription ?? error.localizedDescription
                }
            }
            // The user may have edited or deleted it while we waited.
            guard entries.contains(where: { $0 == entry }) else { return }
            guard !items.isEmpty else {
                lastProblem = "Saved your words. No estimate yet\(problem.map { ": \($0)" } ?? "")."
                return
            }
            let source = usedPhoto ? "ai-photo" : "ai-text"
            let new = items.map {
                FoodEntry(at: entry.at, name: $0.name, grams: $0.grams, kcalPer100g: $0.kcalPer100g,
                          kcal: $0.resolvedKcal, proteinG: $0.proteinG, carbsG: $0.carbsG, fatG: $0.fatG,
                          source: source, note: words)
            }
            entries.removeAll { $0.id == entry.id }
            await add(new, repo: repo)
        }
    }

    /// Retry every note still waiting for numbers (12.2.2). An estimate that failed — the Coach's model
    /// was offline or renamed — used to wait for a manual "Estimate now"; opening the Food log now
    /// tries again, words only (the photo was never kept). Already-running estimates are skipped.
    func retryPending(coach: AICoachEngine, repo: Repository) {
        for e in entries where e.isPending && !estimating.contains(e.id) {
            estimate(e, photoBase64: nil, coach: coach, repo: repo)
        }
    }

    /// Everything logged, as a table (one row per item).
    static func csv(_ entries: [FoodEntry]) -> String {
        func cell(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        func num(_ v: Double?) -> String { v.map { String(format: "%g", $0) } ?? "" }
        var rows = ["date,time,typed,item,grams,kcal,protein_g,carbs_g,fat_g,source"]
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "HH:mm"
        for e in entries.sorted(by: { $0.at < $1.at }) {
            rows.append([Repository.dayString(e.at), time.string(from: e.at), cell(e.note ?? ""), cell(e.name),
                         num(e.grams), e.isPending ? "" : num(e.kcal), num(e.proteinG), num(e.carbsG),
                         num(e.fatG), e.source].joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    func add(_ new: [FoodEntry], repo: Repository) async {
        let touched = Set(new.map { Repository.dayString($0.at) })
        entries = (new + entries).sorted { $0.at > $1.at }
        await sync(days: touched, repo: repo)
    }

    func update(_ entry: FoodEntry, repo: Repository) async {
        guard let i = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let touched: Set<String> = [Repository.dayString(entries[i].at), Repository.dayString(entry.at)]
        let wordsOnly = entries[i].isPending && entry.isPending
        entries[i] = entry
        entries.sort { $0.at > $1.at }
        // Unestimated words must never overwrite that day's imported nutrition values.
        if wordsOnly { return }
        await sync(days: touched, repo: repo)
    }

    func remove(_ id: UUID, repo: Repository) async {
        guard let hit = entries.first(where: { $0.id == id }) else { return }
        entries.removeAll { $0.id == id }
        if hit.isPending { return }
        await sync(days: [Repository.dayString(hit.at)], repo: repo)
    }

    /// Mirror the given days' totals into the metric-series store. A day left with no entries has its
    /// food-log points removed (only days the food log owned are ever passed here).
    func sync(days: Set<String>, repo: Repository) async {
        guard !days.isEmpty, let store = await repo.storeHandle() else { return }
        var points: [MetricPoint] = []
        for day in days {
            let list = entriesOn(day: day).filter { !$0.isPending }
            if list.isEmpty {
                for k in Self.metricKeys {
                    _ = try? await store.deleteMetricSeriesPoint(deviceId: Self.sourceId, day: day, key: k)
                }
                continue
            }
            let t = FoodLogMath.totals(list)
            points.append(MetricPoint(day: day, key: "calories_in", value: t.kcal.rounded()))
            // A macro the day never recorded is removed rather than written as a misleading 0.
            let macros: [(String, Bool, Double)] = [("protein_g", t.hasProtein, t.proteinG),
                                                    ("carbs_g", t.hasCarbs, t.carbsG),
                                                    ("fat_g", t.hasFat, t.fatG)]
            for (k, has, v) in macros {
                if has { points.append(MetricPoint(day: day, key: k, value: (v * 10).rounded() / 10)) }
                else { _ = try? await store.deleteMetricSeriesPoint(deviceId: Self.sourceId, day: day, key: k) }
            }
        }
        if !points.isEmpty { _ = try? await store.upsertMetricSeries(points, deviceId: Self.sourceId) }
        await repo.refresh()
    }

    private func save() {
        if let data = try? JSONEncoder.foodLog.encode(entries), let s = String(data: data, encoding: .utf8) {
            d.set(s, forKey: Self.key)
        }
    }
}

extension JSONEncoder {
    static var foodLog: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; e.outputFormatting = .sortedKeys
        return e
    }
}
extension JSONDecoder {
    static var foodLog: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
    }
}
