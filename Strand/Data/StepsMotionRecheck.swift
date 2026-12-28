import Foundation

/// When the step calibration may use an older day's stored motion without counting that day's rows again.
///
/// It fits one number from sixty days, and counted every one of them on every pass: 4 to 10 seconds a pass on
/// one phone, for days that were finished weeks ago. History from a second strap can still arrive a day or
/// more late, so recent days are always counted and older ones a few times a day.
enum StepsMotionRecheck {
    static let recentDays = 7
    static let interval: TimeInterval = 6 * 3_600

    static func canSkip(daysAgo: Int, checkedAt: Date?, now: Date) -> Bool {
        guard daysAgo >= recentDays, let checkedAt else { return false }
        let age = now.timeIntervalSince(checkedAt)
        return age >= 0 && age < interval
    }
}
