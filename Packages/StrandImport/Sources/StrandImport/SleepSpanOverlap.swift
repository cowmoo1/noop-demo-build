import Foundation

/// How many minutes each sleep interval adds to a night once shared time is counted once.
///
/// Apple Health keeps every source's own copy of a night. A watch, a strap and a sleep app each writing one
/// made a night of three times its length: one person's import held 20 days of more than 16 hours asleep.
/// Twin of the Kotlin `SleepSpanOverlap`.
public enum SleepSpanOverlap {
    /// What claims shared time first. Stages say more than a bare "asleep", which only fills what they leave.
    /// Time in bed runs alongside sleep, so it is counted apart from both.
    public enum Kind: Int, Sendable { case staged, unstaged, inBed }

    /// Seconds each span contributes, in the order given. Spans that share no time keep their full length.
    public static func seconds(_ spans: [(start: Double, end: Double, kind: Kind)]) -> [Double] {
        var out = [Double](repeating: 0, count: spans.count)
        var staged: [(start: Double, end: Double)] = []
        for kind in [Kind.staged, .unstaged, .inBed] {
            let order = spans.indices.filter { spans[$0].kind == kind && spans[$0].end > spans[$0].start }
                .sorted { spans[$0].start != spans[$1].start ? spans[$0].start < spans[$1].start : $0 < $1 }
            var reached = -Double.infinity
            for i in order {
                let from = max(spans[i].start, reached), to = spans[i].end
                guard to > from else { continue }
                reached = to
                var left = to - from
                if kind == .staged {
                    if let last = staged.last, last.end >= from { staged[staged.count - 1].end = to }
                    else { staged.append((from, to)) }
                } else if kind == .unstaged {
                    for s in staged { left -= max(0, min(to, s.end) - max(from, s.start)) }
                }
                out[i] = max(0, left)
            }
        }
        return out
    }
}
