import Foundation

/// When the Today workout card looks through the last two days of heart rate again.
///
/// A strap in range can finish a history sync every couple of minutes, day and night, and the card's view stays
/// mounted while NOOP is in the background. Nobody can see an answer there, and on screen a workout that
/// ended is not found sooner by looking every two minutes than every ten.
struct AutoWorkoutScanGate {
    enum Reason { case opened, returned, newData, acted }

    static let minimumGap: TimeInterval = 10 * 60

    private var lastScan: Date?
    private var lastDataScan: Date?
    /// Something changed that has not been looked at.
    private(set) var owed = false

    mutating func shouldScan(_ reason: Reason, onScreen: Bool, now: Date = Date()) -> Bool {
        guard onScreen else { owed = true; return false }
        switch reason {
        case .opened, .acted:
            break
        case .returned:
            guard owed || isDue(lastScan, now) else { return false }
        case .newData:
            // Timed apart from the other reasons: opening NOOP starts a sync, and the scan on opening must not
            // hold back the one that sees what that sync brought.
            guard isDue(lastDataScan, now) else { owed = true; return false }
            lastDataScan = now
        }
        lastScan = now
        owed = false
        return true
    }

    private func isDue(_ last: Date?, _ now: Date) -> Bool {
        guard let last else { return true }
        let gap = now.timeIntervalSince(last)
        return gap < 0 || gap >= Self.minimumGap   // a clock set back must not stop the scans
    }
}
