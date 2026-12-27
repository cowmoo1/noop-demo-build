import Foundation

// AutoWorkoutDetector+Sessions.swift - the rule behind the Today "Looks like a workout" card.
//
// The original rule (`detect`) called a heart rate "working" at resting + 30 bpm. For a fit wearer whose
// resting rate is in the 40s that gate sits around 75 bpm, below an ordinary day on their feet, so it
// produced one window lasting most of the day; and because any window touching a logged session was thrown
// away whole, one logged workout silenced the detector for that entire day.
//
// This rule places both of its gates on heart-rate RESERVE (resting to maximum), so they scale with the
// wearer, works on one-minute averages so a single noisy second decides nothing, and cuts already-logged
// time out of the signal instead of discarding everything around it.
//
// `detect` stays as it was: the Test Centre shadow comparison still measures against it.
//
// The Kotlin twin is `AutoWorkoutSessions`: same constants, same steps, same outputs.
// Pure: no I/O, no clock. All times are unix SECONDS. NOT medical advice.

extension AutoWorkoutDetector {

    /// A minute belongs to a session while its average is at least this share of heart-rate reserve.
    public static let sessionReserve = 0.45
    /// A minute is CORE exercise at this share of reserve. Sessions are anchored on these.
    public static let coreReserve = 0.60
    /// A session needs this many core minutes. Walking about and stress rarely reach it.
    public static let minCoreMinutes = 8
    /// Minutes below the session gate (or missing) that are bridged: a rest between sets, a lost minute.
    public static let maxGapMinutes = 4
    /// Core minutes further apart than this are two sessions, even when the time between stayed raised.
    public static let maxCoreGapMinutes = 30
    /// Warm-up and cool-down kept either side of the first and last core minute.
    public static let edgeMinutes = 5
    /// Time cut out either side of a logged session, so its warm-up is not offered as another one.
    public static let savedPadS = 5 * 60
    /// A session has to have been over for this long, so the card never offers half of one in progress.
    public static let settleS = 10 * 60
    /// Maximum heart rate when the caller has none.
    public static let defaultMaxHR = 190
    /// Missing heart rate shorter than this is not worth telling anyone about.
    public static let minMissingMinutes = 60

    /// The longest stretch of `from..<to` with too little heart rate for a session to be found in it, or nil
    /// when none lasts `minMissingMinutes`. Lets the card say "couldn't look" instead of showing nothing,
    /// which reads as "looked, and there was no workout".
    ///
    /// Recorded minutes are joined over the same gaps a session is, and a recorded stretch shorter than the
    /// shortest session counts as missing: a few stray minutes cannot hold a workout.
    ///
    /// - Parameter minutes: start (unix seconds) of each minute that has any heart rate, in any order.
    public static func longestMissingHeartRate(minutes: [Int], from: Int, to: Int) -> (start: Int, end: Int)? {
        var recorded: [(start: Int, end: Int)] = []
        for minute in minutes.sorted() where minute + 60 > from && minute < to {
            if let last = recorded.last, minute - last.end <= maxGapMinutes * 60 {
                recorded[recorded.count - 1].end = max(last.end, minute + 60)
            } else {
                recorded.append((minute, minute + 60))
            }
        }
        var best: (start: Int, end: Int)?
        var cursor = from
        let usable = recorded.filter { Double($0.end - $0.start) >= minSustainedMin * 60 }
        for next in usable + [(start: to, end: to)] {
            if next.start - cursor > (best.map { $0.end - $0.start } ?? 0) { best = (cursor, next.start) }
            cursor = max(cursor, next.end)
        }
        guard let best, best.end - best.start >= minMissingMinutes * 60 else { return nil }
        return best
    }

    /// One stretch the session rule looked at, and what became of it.
    struct SessionReview: Equatable {
        let workout: DetectedWorkout
        let coreMinutes: Int
        /// nil = offered; otherwise why it was not.
        let dropped: String?
    }

    /// Workouts worth suggesting, oldest first.
    ///
    ///  1. Leave out every sample inside a saved span, padded by `savedPadS`. Average the rest per minute.
    ///  2. Join minutes at or above the session gate, bridging up to `maxGapMinutes`.
    ///  3. Inside each run, group its core minutes, splitting where they are more than
    ///     `maxCoreGapMinutes` apart, and keep `edgeMinutes` of the run either side of each group.
    ///  4. Offer a group with at least `minCoreMinutes` core minutes, spanning at least `minSustainedMin`,
    ///     that ended at least `settleS` before `now`.
    ///
    /// - Parameter now: the present, for the settling rule. nil skips it (reviewing a past day).
    public static func detectSessions(hr: [(ts: Int, bpm: Int)],
                                      restingBpm: Int?,
                                      maxHR: Int?,
                                      savedSpans: [SavedWorkoutSpan] = [],
                                      now: Int? = nil) -> [DetectedWorkout] {
        reviewSessions(hr: hr, restingBpm: restingBpm, maxHR: maxHR, savedSpans: savedSpans, now: now)
            .filter { $0.dropped == nil }
            .map(\.workout)
    }

    /// `detectSessions` plus the reason behind every stretch, for the Workouts test mode.
    public static func detectSessionsTrace(hr: [(ts: Int, bpm: Int)],
                                           restingBpm: Int?,
                                           maxHR: Int?,
                                           savedSpans: [SavedWorkoutSpan] = [],
                                           now: Int? = nil,
                                           path: String = "autoDetect")
        -> (results: [DetectedWorkout], trace: [String]) {
        let reviews = reviewSessions(hr: hr, restingBpm: restingBpm, maxHR: maxHR,
                                     savedSpans: savedSpans, now: now)
        let gates = sessionGates(restingBpm: restingBpm, maxHR: maxHR)
        var lines = [
            "autoDetect path=\(path) rule=reserve hrSamples=\(hr.count) "
                + "restingBpm=\(restingBpm.map(String.init) ?? "default(\(defaultRestingHR))") "
                + "maxHR=\(maxHR.map(String.init) ?? "default(\(defaultMaxHR))") "
                + "sessionGate=\(Int(gates.session.rounded()))bpm coreGate=\(Int(gates.core.rounded()))bpm "
                + "savedSpans=\(savedSpans.count)",
            "autoDetect thresholds minSustainedMin=\(minSustainedMin) minCoreMinutes=\(minCoreMinutes) "
                + "maxGapMinutes=\(maxGapMinutes) maxCoreGapMinutes=\(maxCoreGapMinutes)",
        ]
        if reviews.isEmpty { lines.append("autoDetect no stretch reached the core gate") }
        for r in reviews {
            lines.append("autoDetect window start=\(r.workout.startSec) end=\(r.workout.endSec) "
                + "min=\(r.workout.durationMin) avg=\(r.workout.avgBpm) core=\(r.coreMinutes) "
                + (r.dropped.map { "dropped=\($0)" } ?? "offered"))
        }
        return (reviews.filter { $0.dropped == nil }.map(\.workout), lines)
    }

    static func sessionGates(restingBpm: Int?, maxHR: Int?) -> (session: Double, core: Double) {
        let rest = Double(restingBpm ?? defaultRestingHR)
        // A maximum at or barely above resting is a bad setting, not a wearer: the gates would collapse.
        let ceiling = Double(maxHR ?? defaultMaxHR)
        let reserve = (ceiling - rest >= 60 ? ceiling : Double(defaultMaxHR)) - rest
        return (rest + sessionReserve * reserve, rest + coreReserve * reserve)
    }

    private struct Minute {
        let index: Int
        var sum = 0
        var count = 0
        var peak = 0
        var first: Int
        var last: Int
        var mean: Double { Double(sum) / Double(count) }
    }

    static func reviewSessions(hr: [(ts: Int, bpm: Int)],
                               restingBpm: Int?,
                               maxHR: Int?,
                               savedSpans: [SavedWorkoutSpan],
                               now: Int?) -> [SessionReview] {
        let gates = sessionGates(restingBpm: restingBpm, maxHR: maxHR)
        let samples = hr.sorted { $0.ts < $1.ts }
        guard let firstTs = samples.first?.ts, let lastTs = samples.last?.ts else { return [] }

        // --- 1: per-minute averages of the time that is not already logged ---
        let saved = savedSpans
            .map { (start: $0.startSec - savedPadS, end: $0.endSec + savedPadS) }
            .filter { $0.end >= firstTs && $0.start <= lastTs }
        var minutes: [Minute] = []
        for sample in samples {
            if saved.contains(where: { sample.ts >= $0.start && sample.ts <= $0.end }) { continue }
            let index = sample.ts / 60
            if minutes.last?.index != index {
                minutes.append(Minute(index: index, first: sample.ts, last: sample.ts))
            }
            let i = minutes.count - 1
            minutes[i].sum += sample.bpm
            minutes[i].count += 1
            minutes[i].peak = max(minutes[i].peak, sample.bpm)
            minutes[i].last = sample.ts
        }

        // --- 2: runs of raised minutes, bridging short gaps ---
        var runs: [[Minute]] = []
        for minute in minutes where minute.mean >= gates.session {
            if let previous = runs.last?.last, minute.index - previous.index <= maxGapMinutes + 1 {
                runs[runs.count - 1].append(minute)
            } else {
                runs.append([minute])
            }
        }

        // --- 3 + 4: anchor on the core minutes ---
        var out: [SessionReview] = []
        for run in runs {
            var groups: [[Int]] = []
            for minute in run where minute.mean >= gates.core {
                if let previous = groups.last?.last, minute.index - previous <= maxCoreGapMinutes {
                    groups[groups.count - 1].append(minute.index)
                } else {
                    groups.append([minute.index])
                }
            }
            for group in groups {
                let from = group[0] - edgeMinutes, to = group[group.count - 1] + edgeMinutes
                let part = run.filter { $0.index >= from && $0.index <= to }
                let start = part[0].first, end = part[part.count - 1].last
                let total = part.reduce(0) { $0 + $1.sum }, count = part.reduce(0) { $0 + $1.count }
                let peak = part.reduce(0) { max($0, $1.peak) }
                let workout = DetectedWorkout(startSec: start, endSec: end,
                                              avgBpm: Int((Double(total) / Double(count)).rounded()),
                                              peakBpm: peak, durationMin: (end - start) / 60)
                let dropped: String?
                if group.count < minCoreMinutes {
                    dropped = "tooFewCoreMinutes"
                } else if Double(end - start) < minSustainedMin * 60 {
                    dropped = "tooShort"
                } else if let now, now - end < settleS {
                    dropped = "stillGoing"
                } else {
                    dropped = nil
                }
                out.append(SessionReview(workout: workout, coreMinutes: group.count, dropped: dropped))
            }
        }
        return out
    }
}
