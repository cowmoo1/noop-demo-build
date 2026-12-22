import Foundation

// MARK: - Coach plan suggestions (12.2.9)
//
// The calendar is built by two people. The Coach never writes to it: a reply can only suggest a change
// (`PLAN:` to add, `MOVE:` to reschedule, `REMOVE:` to drop), each one is shown on its day as a suggestion,
// and the plan changes when the wearer accepts it. What they decline is told to the Coach next time, so it
// does not keep offering the same thing.

/// One change the Coach suggested, resolved against the plan as it stands now.
struct CoachPlanSuggestion: Equatable, Identifiable, Sendable {
    enum Change: Equatable, Sendable {
        case add(PlannedWorkout)
        /// `session` is the one already planned; `day` and `startMinute` are where it would go.
        case move(session: PlannedWorkout, day: String, startMinute: Int)
        case remove(PlannedWorkout)
    }

    var change: Change
    /// The reply it came from. Part of the id, so turning something down once does not hide it when the
    /// wearer later asks for it again.
    var source = ""

    /// Stable across parses of one reply, whatever random id the parsed session gets.
    var id: String { source + "|" + key }

    private var key: String {
        switch change {
        case .add(let s): return "add|\(s.day)|\(WorkoutPlanStore.fold(s.title))|\(s.startMinute)|\(s.minutes)"
        case .move(let s, let day, let start): return "move|\(s.id.uuidString)|\(s.day)|\(day)|\(start)"
        case .remove(let s): return "remove|\(s.id.uuidString)"
        }
    }

    /// The day the calendar shows it on: where a session would land, or the day it would leave.
    var day: String {
        switch change {
        case .add(let s), .remove(let s): return s.day
        case .move(_, let day, _): return day
        }
    }

    /// Plain English for the Coach's own context.
    var summary: String {
        switch change {
        case .add(let s): return "add \(s.title) on \(s.day), \(s.minutes) min"
        case .move(let s, let day, _): return "move \(s.title) from \(s.day) to \(day)"
        case .remove(let s): return "remove \(s.title) on \(s.day)"
        }
    }

    /// Every change in `reply` that still means something: nothing in the past, nothing already planned, and
    /// a move or removal only when it names a session that is planned and not done.
    static func parse(_ reply: String, plan: [PlannedWorkout], today: String,
                      source: String = "") -> [CoachPlanSuggestion] {
        var out: [CoachPlanSuggestion] = []
        func append(_ change: Change) {
            let s = CoachPlanSuggestion(change: change, source: source)
            if !out.contains(where: { $0.id == s.id }) { out.append(s) }
        }
        for rawLine in reply.components(separatedBy: .newlines) {
            if let parts = fields(rawLine, keyword: "MOVE"), parts.count >= 3,
               let session = find(day: parts[0], title: parts[1], in: plan, today: today),
               let day = WorkoutPlanStore.canonicalDay(parts[2]), day >= today {
                let start = parts.count > 3 ? WorkoutPlanStore.minutesAfterMidnight(parts[3]) : nil
                let newStart = start ?? session.startMinute
                if day != session.day || newStart != session.startMinute {
                    append(.move(session: session, day: day, startMinute: newStart))
                }
            } else if let parts = fields(rawLine, keyword: "REMOVE"), parts.count >= 2,
                      let session = find(day: parts[0], title: parts[1], in: plan, today: today) {
                append(.remove(session))
            }
        }
        for s in WorkoutPlanStore.parseCoachPlan(reply)
        where s.day >= today && !WorkoutPlanStore.containsDuplicate(s, in: plan) {
            append(.add(s))
        }
        return out
    }

    /// The `|` separated fields after `KEYWORD:`, tolerating the bullets and bold a model adds.
    static func fields(_ rawLine: String, keyword: String) -> [String]? {
        let line = rawLine.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        guard let start = line.firstIndex(where: \.isLetter) else { return nil }
        let body = line[start...]
        guard body.uppercased().hasPrefix(keyword + ":") else { return nil }
        return body.dropFirst(keyword.count + 1)
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func find(day: String, title: String, in plan: [PlannedWorkout], today: String) -> PlannedWorkout? {
        guard day >= today else { return nil }
        let t = WorkoutPlanStore.fold(title)
        return plan.first { $0.day == day && !$0.done && WorkoutPlanStore.fold($0.title) == t }
    }

    /// What the Coach is told about suggestions the wearer turned down.
    static func declinedBlock(_ declined: [String]) -> String {
        guard !declined.isEmpty else { return "" }
        return (["SUGGESTIONS THE ATHLETE TURNED DOWN (do not repeat them; ask why if it matters):"]
            + declined.suffix(8).map { "  \($0)" }).joined(separator: "\n")
    }
}
