import Foundation

/// When the two journal reminders are due. Pure date arithmetic with the calendar and the clock passed in,
/// so every rule here is unit-tested without a notification centre. `JournalReminders` owns the side effects.
enum JournalReminderPlan {

    /// A day belongs to the night before until this minute (04:00), the same rollover the rest of NOOP uses.
    static let rolloverMinute = 4 * 60
    /// How many evenings are booked ahead. Each open of the app books them again, so this is how long the
    /// reminder survives without NOOP being opened.
    static let eveningsAhead = 14
    /// The evening reminder follows the wind-down nudge by this much, so they never arrive together.
    static let afterWindDownMinutes = 15
    /// An answer saved this close to the evening reminder means the day is already filled in.
    static let recentAnswerSeconds: TimeInterval = 3 * 3600

    struct Evening: Equatable {
        /// The journal day (yyyy-MM-dd) the reminder is about. Not always the date it fires on.
        let day: String
        let fire: Date
    }

    // MARK: Morning

    /// The morning reminder's window: from the chosen time until noon, or three hours for a late start.
    static func isMorning(now: Date, from minute: Int, calendar: Calendar = .current) -> Bool {
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let current = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let from = min(max(minute, 0), 1439)
        return current >= from && current < max(12 * 60, min(from + 180, 1440))
    }

    /// Which day the morning reminder offers: yesterday if it was never filled in, else today, else nothing.
    static func morningDay(now: Date, logged: Set<String>, calendar: Calendar = .current,
                           key: (Date) -> String) -> String? {
        let today = key(now)
        if let y = calendar.date(byAdding: .day, value: -1, to: now), !logged.contains(key(y)) { return key(y) }
        return logged.contains(today) ? nil : today
    }

    // MARK: Evening

    /// Minutes after `day`'s own midnight that its evening reminder fires. Can pass 1440: a bedtime after
    /// midnight still belongs to the evening before.
    /// - custom: the time the person picked, as a minute of the day, or nil to follow the wind-down.
    /// - nextWake: the wake minute of the morning after `day`.
    static func eveningOffset(custom: Int?, nextWake: Int, sleepNeed: Int, lead: Int) -> Int {
        if let custom {
            let m = min(max(custom, 0), 1439)
            return m < rolloverMinute ? m + 1440 : m
        }
        return 1440 + nextWake - sleepNeed - lead + afterWindDownMinutes
    }

    /// The instant `offset` minutes into `day`, by the clock on the wall (so a clock change can't shift it).
    static func date(day: Date, offset: Int, calendar: Calendar = .current) -> Date? {
        let start = calendar.startOfDay(for: day)
        guard let target = calendar.date(byAdding: .day, value: offset / 1440, to: start) else { return nil }
        var c = calendar.dateComponents([.year, .month, .day], from: target)
        c.hour = (offset % 1440) / 60
        c.minute = (offset % 1440) % 60
        return calendar.date(from: c)
    }

    /// The next evenings to remind on, soonest first. Tonight is left out when its journal was just filled in.
    static func evenings(now: Date, lastAnswer: (day: String, at: Date)?, calendar: Calendar = .current,
                         key: (Date) -> String, offset: (Date) -> Int) -> [Evening] {
        var out: [Evening] = []
        // Starts at yesterday: at 00:20 a 00:45 reminder still belongs to the day that just ended.
        for i in -1...eveningsAhead {
            guard out.count < eveningsAhead,
                  let day = calendar.date(byAdding: .day, value: i, to: calendar.startOfDay(for: now)),
                  let fire = date(day: day, offset: offset(day), calendar: calendar), fire > now else { continue }
            let k = key(day)
            if let last = lastAnswer, last.day == k, fire.timeIntervalSince(last.at) < recentAnswerSeconds { continue }
            out.append(Evening(day: k, fire: fire))
        }
        return out
    }

    /// How many days back `day` is from today, for the journal's day picker, or nil outside its range.
    static func daysBack(day: String, now: Date, calendar: Calendar = .current, key: (Date) -> String) -> Int? {
        (0...6).first { n in
            calendar.date(byAdding: .day, value: -n, to: now).map { key($0) == day } ?? false
        }
    }
}
