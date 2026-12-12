import Foundation

/// Descriptive agreement between two sleep windows for the same night, from different sources.
///
/// This answers a narrow, descriptive question: for one night, how do a primary (strap) session
/// window and a comparison (e.g. Garmin) session window line up — onset difference, wake
/// difference, duration difference, and temporal overlap? It is the measurement half of a
/// Garmin cross-check view: the caller pairs the windows (see `bestMatch(for:in:)`) and owns
/// raw numbers, never a quality verdict.
///
/// Wellness context only. It deliberately emits no accuracy grade, pass/fail threshold, or
/// diagnostic label — which source is "right" for a given night is a user judgement call that
/// needs reference data and repeated nights, not a per-night constant baked into an engine.
public enum SleepSourceAgreement {

    /// One sleep session window as epoch seconds. Invalid (empty/reversed) windows cannot be built.
    public struct Window: Equatable, Sendable {
        public let start: TimeInterval
        public let end: TimeInterval

        public init?(start: TimeInterval, end: TimeInterval) {
            guard end > start else { return nil }
            self.start = start
            self.end = end
        }

        public var durationMinutes: Double { (end - start) / 60 }
    }

    public struct Result: Equatable, Sendable {
        /// `other.start - primary.start` in minutes. Positive means the other source starts later.
        public let onsetDiffMinutes: Double
        /// `other.end - primary.end` in minutes. Positive means the other source ends later.
        public let wakeDiffMinutes: Double
        /// `other.duration - primary.duration` in minutes.
        public let durationDiffMinutes: Double
        /// Minutes both windows cover at once. Zero when they do not overlap.
        public let overlapMinutes: Double
        /// Minutes spanned from the earlier start to the later end.
        public let unionMinutes: Double
        /// `overlap / union`, 0...1. One only when the windows are identical.
        public let overlapFractionOfUnion: Double
        /// `overlap / primary.duration`, 0...1.
        public let overlapFractionOfPrimary: Double
        /// `overlap / other.duration`, 0...1.
        public let overlapFractionOfOther: Double

        public init(onsetDiffMinutes: Double, wakeDiffMinutes: Double, durationDiffMinutes: Double,
                    overlapMinutes: Double, unionMinutes: Double,
                    overlapFractionOfUnion: Double, overlapFractionOfPrimary: Double,
                    overlapFractionOfOther: Double) {
            self.onsetDiffMinutes = onsetDiffMinutes
            self.wakeDiffMinutes = wakeDiffMinutes
            self.durationDiffMinutes = durationDiffMinutes
            self.overlapMinutes = overlapMinutes
            self.unionMinutes = unionMinutes
            self.overlapFractionOfUnion = overlapFractionOfUnion
            self.overlapFractionOfPrimary = overlapFractionOfPrimary
            self.overlapFractionOfOther = overlapFractionOfOther
        }
    }

    /// Compare a primary session window with another source's window for (presumably) the same night.
    public static func evaluate(primary: Window, other: Window) -> Result {
        let overlapSeconds = max(0, min(primary.end, other.end) - max(primary.start, other.start))
        let unionSeconds = max(primary.end, other.end) - min(primary.start, other.start)
        return Result(
            onsetDiffMinutes: (other.start - primary.start) / 60,
            wakeDiffMinutes: (other.end - primary.end) / 60,
            durationDiffMinutes: other.durationMinutes - primary.durationMinutes,
            overlapMinutes: overlapSeconds / 60,
            unionMinutes: unionSeconds / 60,
            overlapFractionOfUnion: unionSeconds > 0 ? overlapSeconds / unionSeconds : 0,
            overlapFractionOfPrimary: primary.durationMinutes > 0 ? (overlapSeconds / 60) / primary.durationMinutes : 0,
            overlapFractionOfOther: other.durationMinutes > 0 ? (overlapSeconds / 60) / other.durationMinutes : 0
        )
    }

    /// The candidate window with the greatest overlap with `primary`, plus its agreement result.
    /// Returns nil only when `candidates` is empty. Ties keep the earliest candidate.
    public static func bestMatch(for primary: Window, in candidates: [Window]) -> (window: Window, result: Result)? {
        var best: (window: Window, result: Result)?
        for candidate in candidates {
            let result = evaluate(primary: primary, other: candidate)
            if best == nil || result.overlapMinutes > best!.result.overlapMinutes {
                best = (candidate, result)
            }
        }
        return best
    }
}
