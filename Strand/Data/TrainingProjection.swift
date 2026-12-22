import Foundation
import WhoopStore

// MARK: - Training projection (12.2.9)
//
// Where the plan is heading, next to what was really done: training time in 7-day blocks, four behind and
// four ahead. Time rather than Effort, because most imported workouts carry a duration and no Effort. It is
// arithmetic on recorded and planned minutes, not a prediction of fitness, form or injury.

struct TrainingProjection: Equatable, Sendable {
    enum Step: Equatable, Sendable {
        /// Too little recorded lately to compare with.
        case unknown
        case light, steady, build, steep
    }

    struct Week: Equatable, Identifiable, Sendable {
        /// First local day of the block.
        var start: String
        var minutes: Int
        var ahead: Bool
        /// Compared with the average of the four blocks before it. `.unknown` for blocks behind.
        var step: Step
        var id: String { start }
    }

    var weeks: [Week]
    /// Average minutes per 7 days over the last 28 days.
    var usual: Int

    var past: [Week] { weeks.filter { !$0.ahead } }
    var ahead: [Week] { weeks.filter(\.ahead) }
    var firstSteep: Week? { weeks.first { $0.step == .steep } }

    /// Below this an average week is too small for a ratio to mean anything.
    static let minimumUsual = 60
    /// A planning rule of thumb, not a medical limit.
    static let steepRatio = 1.3

    /// - Parameters:
    ///   - recorded: minutes per local day key (`recordedMinutes`).
    ///   - today: today's local day key. Today counts as ahead: the larger of recorded and planned.
    static func make(recorded: [String: Int], plan: [PlannedWorkout], today: String) -> TrainingProjection {
        let planned = Dictionary(grouping: plan, by: \.day)
        func minutes(_ offset: Int) -> Int {
            guard let key = day(today, plus: offset) else { return 0 }
            let done = recorded[key] ?? 0
            let sessions = planned[key] ?? []
            if offset < 0 {
                // A ticked session with nothing recorded still happened.
                return done > 0 ? done : sessions.filter(\.done).reduce(0) { $0 + $1.minutes }
            }
            return max(done, sessions.reduce(0) { $0 + $1.minutes })
        }
        var weeks: [Week] = []
        for block in -4..<4 {
            let total = (0..<7).reduce(0) { $0 + minutes(block * 7 + $1) }
            var step = Step.unknown
            if block >= 0 {
                let base = Double(weeks.suffix(4).reduce(0) { $0 + $1.minutes }) / 4
                if base >= Double(minimumUsual) {
                    let ratio = Double(total) / base
                    step = ratio > steepRatio ? .steep : ratio > 1.1 ? .build : ratio < 0.7 ? .light : .steady
                }
            }
            weeks.append(Week(start: day(today, plus: block * 7) ?? today, minutes: total, ahead: block >= 0, step: step))
        }
        let usual = Int((Double(weeks.prefix(4).reduce(0) { $0 + $1.minutes }) / 4).rounded())
        return TrainingProjection(weeks: weeks, usual: usual)
    }

    /// Minutes trained per day, counting time two sources both recorded once.
    static func recordedMinutes(_ rows: [WorkoutRow], dayKey: (Date) -> String) -> [String: Int] {
        var seconds: [String: Int] = [:]
        var coveredTo = Int.min
        for r in rows.sorted(by: { $0.startTs < $1.startTs }) {
            let end = max(r.endTs, r.startTs)
            let from = max(r.startTs, coveredTo)
            guard end > from else { continue }
            seconds[dayKey(Date(timeIntervalSince1970: TimeInterval(r.startTs))), default: 0] += end - from
            coveredTo = end
        }
        return seconds.mapValues { Int((Double($0) / 60).rounded()) }
    }

    /// A recorded workout that looks like this planned session: same day, started within three hours of the
    /// planned time, at least half as long.
    static func recordedMatch(for s: PlannedWorkout, in rows: [WorkoutRow], calendar: Calendar = .current) -> WorkoutRow? {
        rows.first { r in
            let c = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(r.startTs)))
            let start = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            return abs(start - s.startMinute) <= 180 && (r.endTs - r.startTs) * 2 >= s.minutes * 60
        }
    }

    /// `yyyy-MM-dd` plus whole days, in UTC so a clock change can't skip or repeat one.
    static func day(_ key: String, plus days: Int) -> String? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: key).map { f.string(from: $0.addingTimeInterval(Double(days) * 86_400)) }
    }

    /// The same numbers for the Coach.
    var coachBlock: String {
        var lines = ["TRAINING TIME BY 7-DAY BLOCK (recorded behind, planned ahead; the app shows the athlete these same numbers):",
                     "  usual: \(usual) min per 7 days over the last 28 days"]
        for w in weeks {
            let note: String
            switch w.step {
            case .steep: note = ", more than 30% above the four blocks before it"
            case .build: note = ", building"
            case .light: note = ", lighter"
            case .steady, .unknown: note = ""
            }
            lines.append("  from \(w.start): \(w.minutes) min \(w.ahead ? "planned" : "recorded")\(note)")
        }
        return lines.joined(separator: "\n")
    }
}
