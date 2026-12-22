import Foundation
import SwiftUI
import UserNotifications
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The two journal reminders (12.2.9): a banner the first time NOOP is opened in the morning, and a
/// notification while winding down for bed. Before this the "Journal reminder" switch only showed a card on
/// Today, so nothing ever reminded anyone.
///
/// Both times are the person's own to set. The evening one follows the wind-down time until they pick one.
@MainActor
final class JournalReminders: ObservableObject {

    static let shared = JournalReminders()

    /// Routes a tapped notification (see `NotificationPresenter`).
    nonisolated static let notificationCategoryId = "noop.journal.reminder"
    nonisolated static let dayInfoKey = "journalDay"
    private static let requestPrefix = "noop.journal.evening."

    private enum K {
        static let morningOn = "journalReminder.morningEnabled"
        static let morningMinute = "journalReminder.morningMinute"
        static let morningHandledDay = "journalReminder.morningHandledDay"
        static let eveningOn = "journalReminder.eveningEnabled"
        static let eveningMinute = "journalReminder.eveningMinute"
        static let lastAnswerDay = "journalReminder.lastAnswerDay"
        static let lastAnswerAt = "journalReminder.lastAnswerAt"
    }

    enum Permission { case unknown, notAsked, allowed, denied }

    /// The journal day the morning banner is offering to fill in, or nil when there is nothing to offer.
    @Published private(set) var morningOffer: String?
    @Published private(set) var permission: Permission = .unknown

    @Published var morningEnabled: Bool {
        didSet {
            d.set(morningEnabled, forKey: K.morningOn)
            if !morningEnabled { morningOffer = nil }
        }
    }
    /// The earliest minute of the day that counts as morning.
    @Published var morningMinute: Int { didSet { d.set(morningMinute, forKey: K.morningMinute) } }

    @Published var eveningEnabled: Bool {
        didSet {
            d.set(eveningEnabled, forKey: K.eveningOn)
            if eveningEnabled { askThenSchedule() } else { schedule() }
        }
    }
    /// The chosen evening time as a minute of the day, or nil to follow the wind-down time.
    @Published var eveningMinute: Int? {
        didSet {
            if let eveningMinute { d.set(eveningMinute, forKey: K.eveningMinute) }
            else { d.removeObject(forKey: K.eveningMinute) }
            schedule()
        }
    }

    private let d: UserDefaults
    /// The last booking pass. Each waits for the one before, so two quick changes can't interleave.
    private var booking: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        d = defaults
        morningEnabled = defaults.object(forKey: K.morningOn) as? Bool ?? true
        morningMinute = defaults.object(forKey: K.morningMinute) as? Int ?? JournalReminderPlan.rolloverMinute
        eveningEnabled = defaults.object(forKey: K.eveningOn) as? Bool ?? true
        eveningMinute = defaults.object(forKey: K.eveningMinute) as? Int
    }

    // MARK: App events

    /// The app came to the front: book the coming evenings again and decide on the morning banner.
    func becameActive(repo: Repository) {
        schedule()
        Task { await offerMorning(repo: repo) }
    }

    /// The journal is on screen: the moment to ask for permission, if it was never asked.
    func journalOpened() {
        markMorningHandled()
        if eveningEnabled { askThenSchedule() }
    }

    /// An answer was saved for `day`: that day needs no more reminding tonight.
    func answerSaved(day: String) {
        d.set(day, forKey: K.lastAnswerDay)
        d.set(Date().timeIntervalSince1970, forKey: K.lastAnswerAt)
        if morningOffer != nil { markMorningHandled() }
        // Every tap in the journal lands here, so only the one evening is touched, not the whole booking.
        let center = UNUserNotificationCenter.current()
        let id = Self.requestPrefix + day
        center.removeDeliveredNotifications(withIdentifiers: [id])
        if let fire = Self.eveningFire(dayKey: day, custom: eveningMinute),
           fire.timeIntervalSinceNow < JournalReminderPlan.recentAnswerSeconds {
            center.removePendingNotificationRequests(withIdentifiers: [id])
        }
    }

    /// The banner was used or closed: not again today.
    func markMorningHandled() {
        morningOffer = nil
        if JournalReminderPlan.isMorning(now: Date(), from: morningMinute) {
            d.set(Repository.localDayKey(Date()), forKey: K.morningHandledDay)
        }
    }

    private func offerMorning(repo: Repository) async {
        let now = Date()
        guard morningEnabled, JournalReminderPlan.isMorning(now: now, from: morningMinute),
              d.string(forKey: K.morningHandledDay) != Repository.localDayKey(now) else {
            morningOffer = nil
            return
        }
        // A store that can't be opened reads as "nothing logged", which would ask for a day already filled in.
        guard await repo.storeHandle() != nil else { return }
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
        let logged = await repo.nativeJournalDays(from: Repository.localDayKey(yesterday),
                                                  to: Repository.localDayKey(now))
        // Closed or answered while the store was being read.
        guard morningEnabled, d.string(forKey: K.morningHandledDay) != Repository.localDayKey(now) else { return }
        morningOffer = JournalReminderPlan.morningDay(now: now, logged: logged, key: Repository.localDayKey)
    }

    // MARK: Evening times

    /// The minute of the day tonight's reminder is set for, whether picked or following the wind-down.
    var tonightMinute: Int {
        (Self.eveningOffset(for: Date(), custom: eveningMinute) % 1440 + 1440) % 1440
    }

    private static func eveningOffset(for day: Date, custom: Int?) -> Int {
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
        return JournalReminderPlan.eveningOffset(
            custom: custom,
            nextWake: WindDownNudge.wakeMinutes(forWeekday: Calendar.current.component(.weekday, from: next)),
            sleepNeed: WindDownNudge.sleepNeedMinutes, lead: WindDownNudge.leadMinutes)
    }

    private static func eveningFire(dayKey: String, custom: Int?) -> Date? {
        guard let back = JournalReminderPlan.daysBack(day: dayKey, now: Date(), key: Repository.localDayKey),
              let day = Calendar.current.date(byAdding: .day, value: -back, to: Date()) else { return nil }
        return JournalReminderPlan.date(day: day, offset: eveningOffset(for: day, custom: custom))
    }

    // MARK: Booking

    private func askThenSchedule() {
        Task {
            let center = UNUserNotificationCenter.current()
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            schedule()
        }
    }

    /// Book the coming evenings as one-off notifications, replacing whatever was booked. One-off rather than
    /// repeating, so tonight's can be dropped once the journal is filled in. Never asks for permission.
    private func schedule() {
        let previous = booking
        booking = Task {
            await previous?.value
            let center = UNUserNotificationCenter.current()
            switch await center.notificationSettings().authorizationStatus {
            case .notDetermined: permission = .notAsked
            case .denied: permission = .denied
            default: permission = .allowed
            }
            var evenings: [JournalReminderPlan.Evening] = []
            if eveningEnabled, permission == .allowed {
                var last: (day: String, at: Date)?
                if let day = d.string(forKey: K.lastAnswerDay) {
                    last = (day, Date(timeIntervalSince1970: d.double(forKey: K.lastAnswerAt)))
                }
                let custom = eveningMinute
                evenings = JournalReminderPlan.evenings(now: Date(), lastAnswer: last, key: Repository.localDayKey,
                                                        offset: { Self.eveningOffset(for: $0, custom: custom) })
            }
            let wanted = Set(evenings.map { Self.requestPrefix + $0.day })
            let stale = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(Self.requestPrefix) && !wanted.contains($0) }
            center.removePendingNotificationRequests(withIdentifiers: stale)
            for evening in evenings {
                let content = UNMutableNotificationContent()
                content.title = String(localized: "Fill in your journal")
                content.body = String(localized: "Before you wind down, log today, your supplements and your meals.")
                content.sound = .default
                content.categoryIdentifier = Self.notificationCategoryId
                content.userInfo = [Self.dayInfoKey: evening.day]
                let at = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: evening.fire)
                // Same id as the booking it replaces, so there is never a moment with none.
                try? await center.add(UNNotificationRequest(
                    identifier: Self.requestPrefix + evening.day, content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: at, repeats: false)))
            }
        }
    }

    /// The system asks for permission only once, so after a "no" its own settings are the only way back.
    static func openNotificationSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        #elseif os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }
}
