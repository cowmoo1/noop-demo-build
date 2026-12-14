import Foundation
import WhoopStore

// MARK: - Heart summary for a clinician (12.2.2)
//
// A one-page, printable summary of the heart-related numbers NOOP already stores, built for a
// wearer who is followed by a cardiologist between clinic visits (e.g. a valve condition watched by
// echocardiogram). It answers "has anything drifted since last time?" with plain measured numbers:
//
//   • Overnight vitals — resting HR, HRV (RMSSD), SDNN, breathing rate and SpO2 where present —
//     as a window average, low/high with the day each fell on, and the FIRST 30 days against the
//     LAST 30 days of the window.
//   • Exercise tolerance — sessions, minutes, average and peak workout heart rate, how often a
//     session reached 85% of max HR, and 1-minute heart-rate recovery after hard sessions.
//   • Questions for the clinician — each a measured change that crossed one of NOOP's simple
//     cutoffs, with the dates and values. Never a diagnosis and never "all clear".
//
// Pure and deterministic: no Repository, no I/O, no clock reads beyond what the caller passes, so
// every figure is unit-tested (`HeartSummaryTests`). The page and the sheet live in
// `HeartSummaryView.swift`.

/// One workout reduced to what the summary reads. `hrr1` is the 1-minute heart-rate recovery
/// (`HeartRateRecovery.Result.after1Minute`), nil when the session wasn't eligible or the strap
/// had no coverage after it ended.
struct HeartSummaryWorkout: Equatable, Sendable {
    let day: String          // local "yyyy-MM-dd" the session started on
    let durationMin: Double
    let sport: String
    let avgHr: Int?
    let maxHr: Int?
    let hrr1: Int?
}

/// The overnight vitals the page reports, in print order.
enum HeartVital: String, CaseIterable, Sendable {
    case restingHr, hrv, sdnn, respRate, spo2

    var label: String {
        switch self {
        case .restingHr: return String(localized: "Resting heart rate")
        case .hrv:       return String(localized: "HRV (RMSSD, overnight)")
        case .sdnn:      return String(localized: "HRV (SDNN index, overnight)")
        case .respRate:  return String(localized: "Breathing rate (asleep)")
        case .spo2:      return String(localized: "Blood oxygen (SpO2, asleep)")
        }
    }

    var unit: String {
        switch self {
        case .restingHr: return "bpm"
        case .hrv, .sdnn: return "ms"
        case .respRate:  return "br/min"
        case .spo2:      return "%"
        }
    }

    /// Breathing rate and SpO2 move in tenths; the rest read as whole numbers.
    var decimals: Int { (self == .respRate || self == .spo2) ? 1 : 0 }

    func value(_ d: DailyMetric) -> Double? {
        switch self {
        case .restingHr: return d.restingHr.map(Double.init)
        case .hrv:       return d.avgHrv
        case .sdnn:      return d.avgSdnn
        case .respRate:  return d.respRateBpm
        case .spo2:      return d.spo2Pct
        }
    }

    /// Plausibility gate: a stored zero or an impossible value is a missing reading, not a number
    /// to average (the backups carry a few bpm=0 rows from strap glitches).
    func plausible(_ v: Double) -> Bool {
        switch self {
        case .restingHr: return (25...140).contains(v)
        case .hrv, .sdnn: return v > 0 && v < 400
        case .respRate:  return (4...40).contains(v)
        case .spo2:      return (70...100).contains(v)
        }
    }
}

struct HeartReading: Equatable, Sendable {
    let day: String
    let value: Double
}

struct HeartVitalStat: Equatable, Sendable {
    let vital: HeartVital
    let nights: Int
    let mean: Double
    let low: HeartReading
    let high: HeartReading
    /// Mean of the first / last `HeartSummaryEngine.compareDays` days of the window; nil when that
    /// stretch has fewer than `minComparisonNights` readings.
    let early: Double?
    let late: Double?

    var change: Double? {
        guard let e = early, let l = late else { return nil }
        return l - e
    }
}

struct HeartExerciseStat: Equatable, Sendable {
    let sessions: Int
    let totalMinutes: Double
    let perWeek: Double
    /// Mean of the sessions' own average HR.
    let avgWorkoutHr: Double?
    let peak: HeartReading?
    /// Sessions whose max HR reached 85% of `hrMax`; nil when no max HR is known.
    let sessionsAt85: Int?
    let hrr1Count: Int
    let hrr1Median: Double?
    /// Sessions in the first / last comparison stretch (activity confounds every vital above).
    let earlySessions: Int
    let lateSessions: Int
    /// Sessions whose 1-minute recovery was under `HeartSummaryEngine.lowHrr1`.
    let lowHrr1: [HeartReading]
}

struct HeartSummary: Equatable, Sendable {
    let start: String
    let end: String
    let totalDays: Int
    let compareDays: Int
    let vitals: [HeartVitalStat]
    let exercise: HeartExerciseStat
    let questions: [String]
    let hrMax: Int?
    let hrMaxMeasured: Bool

    var isEmpty: Bool { vitals.isEmpty && exercise.sessions == 0 }
}

enum HeartSummaryEngine {
    /// Length of the "first" and "last" stretches compared against each other.
    static let compareDays = 30
    /// Fewer readings than this in a stretch and the comparison is left blank rather than guessed.
    static let minComparisonNights = 5
    /// Workouts shorter than this aren't counted as exercise sessions.
    static let minSessionMinutes = 10.0

    // Change cutoffs that turn a number into a question. Deliberately simple and stated on the
    // page; they are prompts to ask, not clinical thresholds.
    static let restingHrRise = 5.0          // bpm
    static let hrvDropFraction = 0.15       // 15%
    static let respRateRise = 1.5           // breaths/min
    static let lowSpo2 = 90.0               // %
    /// 1-minute HRR of 12 bpm or less is the cutoff most often cited in exercise-test literature.
    static let lowHrr1 = 12

    static func build(days: [DailyMetric], workouts: [HeartSummaryWorkout],
                      start: String, end: String,
                      hrMax: Int?, hrMaxMeasured: Bool) -> HeartSummary {
        let total = dayCount(start, end)
        let compare = min(compareDays, max(1, total / 3))
        let earlyEnd = addDays(start, compare - 1)
        let lateStart = addDays(end, -(compare - 1))

        // One row per day: the caller's merged history can carry duplicates; the later row wins.
        var byDay: [String: DailyMetric] = [:]
        for d in days where d.day >= start && d.day <= end { byDay[d.day] = d }
        let sortedDays = byDay.keys.sorted()

        var vitals: [HeartVitalStat] = []
        for vital in HeartVital.allCases {
            let readings = sortedDays.compactMap { day -> HeartReading? in
                guard let v = byDay[day].flatMap(vital.value), vital.plausible(v) else { return nil }
                return HeartReading(day: day, value: v)
            }
            guard !readings.isEmpty else { continue }
            let mean = readings.map(\.value).reduce(0, +) / Double(readings.count)
            // Ties keep the earliest day, so the page is stable run to run.
            let low = readings.min { $0.value < $1.value }!
            let high = readings.max { $0.value < $1.value }!
            let earlyVals = readings.filter { $0.day <= earlyEnd }.map(\.value)
            let lateVals = readings.filter { $0.day >= lateStart }.map(\.value)
            vitals.append(HeartVitalStat(
                vital: vital, nights: readings.count, mean: mean, low: low, high: high,
                early: earlyVals.count >= minComparisonNights ? avg(earlyVals) : nil,
                late: lateVals.count >= minComparisonNights ? avg(lateVals) : nil))
        }

        let sessions = workouts
            .filter { $0.day >= start && $0.day <= end && $0.durationMin >= minSessionMinutes }
            .sorted { $0.day < $1.day }
        let avgHrs = sessions.compactMap(\.avgHr).filter { $0 > 30 }.map(Double.init)
        let peak = sessions
            .compactMap { w in w.maxHr.flatMap { $0 > 30 && $0 < 250 ? HeartReading(day: w.day, value: Double($0)) : nil } }
            .max { $0.value < $1.value }
        let at85: Int? = hrMax.flatMap { m in
            guard m > 0 else { return nil }
            return sessions.filter { ($0.maxHr ?? 0) >= Int((Double(m) * 0.85).rounded()) }.count
        }
        let hrr = sessions.compactMap { w in w.hrr1.map { HeartReading(day: w.day, value: Double($0)) } }
        let exercise = HeartExerciseStat(
            sessions: sessions.count,
            totalMinutes: sessions.map(\.durationMin).reduce(0, +),
            perWeek: total > 0 ? Double(sessions.count) / (Double(total) / 7.0) : 0,
            avgWorkoutHr: avgHrs.isEmpty ? nil : avg(avgHrs),
            peak: peak,
            sessionsAt85: at85,
            hrr1Count: hrr.count,
            hrr1Median: median(hrr.map(\.value)),
            earlySessions: sessions.filter { $0.day <= earlyEnd }.count,
            lateSessions: sessions.filter { $0.day >= lateStart }.count,
            lowHrr1: hrr.filter { $0.value <= Double(lowHrr1) })

        return HeartSummary(
            start: start, end: end, totalDays: total, compareDays: compare,
            vitals: vitals, exercise: exercise,
            questions: questions(vitals: vitals, exercise: exercise, compare: compare),
            hrMax: hrMax, hrMaxMeasured: hrMaxMeasured)
    }

    /// Each crossed cutoff becomes one sentence with the numbers and dates. Order: resting HR, HRV,
    /// breathing, SpO2, HR recovery, then the activity confounder.
    static func questions(vitals: [HeartVitalStat], exercise: HeartExerciseStat,
                          compare: Int) -> [String] {
        var out: [String] = []
        func stat(_ v: HeartVital) -> HeartVitalStat? { vitals.first { $0.vital == v } }

        if let s = stat(.restingHr), let e = s.early, let l = s.late, l - e >= restingHrRise {
            out.append(String(localized: "Resting heart rate averaged \(fmt(l, 0)) bpm over the last \(compare) days, up from \(fmt(e, 0)) bpm in the first \(compare) days (+\(fmt(l - e, 0)) bpm)."))
        }
        if let s = stat(.hrv), let e = s.early, let l = s.late, e > 0, (e - l) / e >= hrvDropFraction {
            out.append(String(localized: "Overnight HRV averaged \(fmt(l, 0)) ms over the last \(compare) days, down from \(fmt(e, 0)) ms in the first \(compare) days (−\(fmt((e - l) / e * 100, 0))%)."))
        }
        if let s = stat(.respRate), let e = s.early, let l = s.late, l - e >= respRateRise {
            out.append(String(localized: "Breathing rate during sleep averaged \(fmt(l, 1)) br/min over the last \(compare) days, up from \(fmt(e, 1)) br/min."))
        }
        if let s = stat(.spo2), s.low.value < lowSpo2 {
            out.append(String(localized: "Overnight SpO2 read as low as \(fmt(s.low.value, 1))% on \(s.low.day). Wrist SpO2 is often wrong; is a proper overnight oximetry worth doing?"))
        }
        if exercise.lowHrr1.count >= 2 {
            let list = exercise.lowHrr1.suffix(4).map { "\($0.day) (\(fmt($0.value, 0)) bpm)" }.joined(separator: ", ")
            out.append(String(localized: "Heart rate dropped \(lowHrr1) bpm or less in the first minute after \(exercise.lowHrr1.count) hard sessions: \(list). Often a cool-down artifact; worth a formal exercise test?"))
        }
        if exercise.earlySessions >= 3, exercise.lateSessions * 2 < exercise.earlySessions {
            out.append(String(localized: "Training dropped from \(exercise.earlySessions) sessions in the first \(compare) days to \(exercise.lateSessions) in the last \(compare). Less exercise alone can raise resting HR and lower HRV."))
        }
        return out
    }

    // MARK: Helpers

    static func avg(_ xs: [Double]) -> Double { xs.reduce(0, +) / Double(xs.count) }

    static func median(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func fmt(_ x: Double, _ decimals: Int) -> String {
        decimals == 0 ? "\(Int(x.rounded()))" : String(format: "%.\(decimals)f", x)
    }

    private static let ymd: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Day-key arithmetic in UTC so a daylight-saving change can't skip or repeat a key.
    static func addDays(_ day: String, _ n: Int) -> String {
        guard let d = ymd.date(from: day) else { return day }
        return ymd.string(from: d.addingTimeInterval(Double(n) * 86_400))
    }

    /// Inclusive count of days from `start` to `end`.
    static func dayCount(_ start: String, _ end: String) -> Int {
        guard let a = ymd.date(from: start), let b = ymd.date(from: end), b >= a else { return 0 }
        return Int((b.timeIntervalSince(a) / 86_400).rounded()) + 1
    }

    /// The local "yyyy-MM-dd" a workout started on.
    static func localDay(_ unix: Int, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }
}
