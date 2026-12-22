import Foundation
#if os(iOS)
import Combine
import EventKit
#endif

// MARK: - Workout plan (12.2.3) — the Coach's schedule mode
//
// The calendar button in the Coach composer swaps the chat transcript for a training calendar. The
// wearer and the Coach plan sessions together there: the Coach proposes sessions as `PLAN:` lines in
// its reply, the wearer adds them with one tap, ticks them off as done, and can copy them into a
// "NOOP" calendar in any account the iPhone's Calendar app already holds (a Google account included),
// which is how the plan reaches Google Calendar with no NOOP server in between.
//
// Stored in UserDefaults under the whitelisted "workout.plan" settings key (see `BackupSettings`), a
// JSON object string, carried in a `.noopbak` like "food.log" and "supplement.log". No Date fields:
// days are `Repository.dayString` keys and times are minutes after local midnight, so a backup
// round-trip is exact.

/// One planned session on one local day.
struct PlannedWorkout: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    /// Local day key, `yyyy-MM-dd` (Repository.dayString).
    var day: String
    var title: String
    /// Planned duration in minutes (1...600).
    var minutes: Int
    /// Free-text details: intervals, paces, sets.
    var detail: String
    /// Start time, minutes after local midnight.
    var startMinute: Int
    var done: Bool
    /// True when the session came from a Coach `PLAN:` line rather than being typed in.
    var fromCoach: Bool
    /// The EventKit event identifier once the session has been copied into the NOOP calendar.
    var calendarEventId: String?

    init(id: UUID = UUID(), day: String, title: String, minutes: Int = 45, detail: String = "",
         startMinute: Int = 7 * 60, done: Bool = false, fromCoach: Bool = false,
         calendarEventId: String? = nil) {
        self.id = id
        self.day = day
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.minutes = max(1, min(600, minutes))
        self.detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        self.startMinute = max(0, min(24 * 60 - 1, startMinute))
        self.done = done
        self.fromCoach = fromCoach
        self.calendarEventId = calendarEventId
    }

    /// "07:00"
    var startLabel: String { String(format: "%02d:%02d", startMinute / 60, startMinute % 60) }
}

struct WorkoutPlanState: Codable, Equatable, Sendable {
    var sessions: [PlannedWorkout] = []
}

@MainActor
final class WorkoutPlanStore: ObservableObject {
    static let shared = WorkoutPlanStore()

    /// UserDefaults key; also the backup whitelist key (`BackupSettings`), stored as a JSON string.
    static let key = "workout.plan"

    @Published private(set) var state: WorkoutPlanState { didSet { save() } }

    /// Suggestions already accepted or declined, so a reply still on screen stops offering them, and the
    /// declined ones in words for the Coach. Kept on this device; not part of a backup.
    @Published private(set) var handled: [String]
    @Published private(set) var declined: [String]
    private static let handledKey = "workout.plan.handledSuggestions"
    private static let declinedKey = "workout.plan.declinedSuggestions"

    private let d: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.d = defaults
        state = Self.load(from: defaults)
        handled = defaults.stringArray(forKey: Self.handledKey) ?? []
        declined = defaults.stringArray(forKey: Self.declinedKey) ?? []
    }

    func reload() { state = Self.load(from: d) }

    private static func load(from defaults: UserDefaults) -> WorkoutPlanState {
        let raw = defaults.string(forKey: key) ?? ""
        return (try? JSONDecoder().decode(WorkoutPlanState.self, from: Data(raw.utf8))) ?? WorkoutPlanState()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(state), let s = String(data: data, encoding: .utf8) else { return }
        d.set(s, forKey: Self.key)
    }

    var sessions: [PlannedWorkout] { state.sessions }

    func sessions(on day: String) -> [PlannedWorkout] {
        state.sessions.filter { $0.day == day }.sorted { $0.startMinute < $1.startMinute }
    }

    /// Days (yyyy-MM-dd) that hold at least one planned session.
    var plannedDays: Set<String> { Set(state.sessions.map(\.day)) }

    func upsert(_ s: PlannedWorkout) {
        if let i = state.sessions.firstIndex(where: { $0.id == s.id }) { state.sessions[i] = s }
        else { state.sessions.append(s) }
    }

    func remove(_ id: UUID) { state.sessions.removeAll { $0.id == id } }

    func toggleDone(_ id: UUID) {
        guard let i = state.sessions.firstIndex(where: { $0.id == id }) else { return }
        state.sessions[i].done.toggle()
    }

    func setCalendarEventId(_ eventId: String?, for id: UUID) {
        guard let i = state.sessions.firstIndex(where: { $0.id == id }) else { return }
        state.sessions[i].calendarEventId = eventId
    }

    func move(_ id: UUID, to day: String, startMinute: Int? = nil) {
        guard let i = state.sessions.firstIndex(where: { $0.id == id }) else { return }
        var s = state.sessions[i]
        s.day = day
        if let startMinute { s.startMinute = startMinute }
        state.sessions[i] = s
    }

    // MARK: Coach suggestions

    func isHandled(_ s: CoachPlanSuggestion) -> Bool { handled.contains(s.id) }

    /// Apply a suggestion. The caller removes a dropped session's calendar event.
    func accept(_ s: CoachPlanSuggestion) {
        switch s.change {
        case .add(let session): addFromCoach([session])
        case .move(let session, let day, let start): move(session.id, to: day, startMinute: start)
        case .remove(let session): remove(session.id)
        }
        markHandled(s)
    }

    func decline(_ s: CoachPlanSuggestion) {
        declined = Array((declined + [s.summary]).suffix(8))
        d.set(declined, forKey: Self.declinedKey)
        markHandled(s)
    }

    func markHandled(_ s: CoachPlanSuggestion) {
        guard !handled.contains(s.id) else { return }
        handled = Array((handled + [s.id]).suffix(200))
        d.set(handled, forKey: Self.handledKey)
    }

    /// Whether a session with the same day and (folded) title is already planned.
    func contains(_ s: PlannedWorkout) -> Bool {
        Self.containsDuplicate(s, in: state.sessions)
    }

    /// Add sessions the Coach proposed, skipping any already planned (same day + same title).
    /// Returns how many were added.
    @discardableResult
    func addFromCoach(_ proposed: [PlannedWorkout]) -> Int {
        var added = 0
        for p in proposed where !Self.containsDuplicate(p, in: state.sessions) {
            state.sessions.append(p)
            added += 1
        }
        return added
    }

    nonisolated static func containsDuplicate(_ s: PlannedWorkout, in list: [PlannedWorkout]) -> Bool {
        let t = fold(s.title)
        return list.contains { $0.day == s.day && fold($0.title) == t }
    }

    nonisolated static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Coach reply parsing

    /// The line format the Coach is asked to use for every concrete session it proposes:
    /// `PLAN: YYYY-MM-DD | HH:MM | Title | minutes | details`. The time and the details are optional,
    /// markdown decoration (bullets, bold, backticks) is tolerated, and a line that does not carry a
    /// real date and a title is ignored rather than guessed at.
    nonisolated static func parseCoachPlan(_ text: String) -> [PlannedWorkout] {
        var out: [PlannedWorkout] = []
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)
            while let first = line.first, "-*•>0123456789.)".contains(first), !line.uppercased().hasPrefix("PLAN") {
                line.removeFirst()
                line = line.trimmingCharacters(in: .whitespaces)
            }
            guard line.uppercased().hasPrefix("PLAN") else { continue }
            line = String(line.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespaces))
            var parts = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 2, let day = canonicalDay(parts[0]) else { continue }
            parts.removeFirst()
            var start = 7 * 60
            if let first = parts.first, let m = minutesAfterMidnight(first) {
                start = m
                parts.removeFirst()
            }
            guard let title = parts.first, !title.isEmpty else { continue }
            parts.removeFirst()
            var minutes = 45
            if let first = parts.first {
                let digits = first.prefix { $0.isNumber }
                if let n = Int(digits), n > 0 {
                    minutes = n
                    parts.removeFirst()
                }
            }
            let detail = parts.filter { !$0.isEmpty }.joined(separator: " · ")
            let s = PlannedWorkout(day: day, title: title, minutes: minutes, detail: detail,
                                   startMinute: start, fromCoach: true)
            if !containsDuplicate(s, in: out) { out.append(s) }
        }
        return out
    }

    /// `2026-12-18` → itself, validated as a real calendar day. Anything else → nil.
    nonisolated static func canonicalDay(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        f.isLenient = false
        guard s.count == 10, let d = f.date(from: s) else { return nil }
        return f.string(from: d) == s ? s : nil
    }

    /// `7:00`, `07:30`, `18:05` → minutes after midnight. Anything else → nil.
    nonisolated static func minutesAfterMidnight(_ raw: String) -> Int? {
        let p = raw.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard p.count == 2, p[0].count <= 2, p[1].count == 2,
              let h = Int(p[0]), let m = Int(p[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    // MARK: Coach context

    /// The plan as the Coach sees it: the last 14 days (done / not done) and the next 28 days.
    nonisolated static func planBlock(_ state: WorkoutPlanState, today: String) -> String {
        let sorted = state.sessions.sorted { ($0.day, $0.startMinute) < ($1.day, $1.startMinute) }
        let past = sorted.filter { $0.day < today && daysBetween($0.day, today) <= 14 }
        let ahead = sorted.filter { $0.day >= today && daysBetween(today, $0.day) <= 28 }
        guard !past.isEmpty || !ahead.isEmpty else {
            return "WORKOUT PLAN: nothing planned yet."
        }
        var lines = ["WORKOUT PLAN (the athlete's training calendar):"]
        for s in past {
            lines.append("  \(s.day) \(s.startLabel) \(s.title), \(s.minutes) min — \(s.done ? "done" : "not marked done")")
        }
        for s in ahead {
            var l = "  \(s.day) \(s.startLabel) \(s.title), \(s.minutes) min — planned"
            if !s.detail.isEmpty { l += " (\(s.detail))" }
            lines.append(l)
        }
        return lines.joined(separator: "\n")
    }

    nonisolated static func daysBetween(_ a: String, _ b: String) -> Int {
        guard let da = canonicalDayDate(a), let db = canonicalDayDate(b) else { return Int.max }
        return abs(Calendar(identifier: .gregorian).dateComponents([.day], from: da, to: db).day ?? Int.max)
    }

    private nonisolated static func canonicalDayDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }

    /// The schedule-mode instruction appended to the Coach context while the calendar is open.
    nonisolated static func scheduleInstruction(today: String) -> String {
        """
        SCHEDULE MODE: the athlete has opened their training calendar to plan workouts together with you. \
        Today is \(today). Build the program WITH them: look at the recent workouts, recovery, sleep and the \
        plan above, ask about goals, event dates and which days and times they can train when you do not know, \
        and keep hard days away from low-recovery days. Whenever you propose concrete sessions, list each one \
        on its own line in exactly this form so the app can add it to their calendar: \
        PLAN: YYYY-MM-DD | HH:MM | Title | minutes | short details \
        To suggest rescheduling or dropping a session that is already in the plan, use its exact date and title: \
        MOVE: YYYY-MM-DD | Title | new YYYY-MM-DD | HH:MM \
        or REMOVE: YYYY-MM-DD | Title. \
        Each line appears on their calendar as a suggestion they accept, change or decline; nothing is planned \
        until they accept, so never say you have added, moved or removed something. Start each of these lines \
        on a new line. Say in one sentence which of their numbers led to each change. Keep each 7-day block \
        close to what they have really been doing unless they ask for more, and include easy days. If they have \
        told you about a heart condition or another medical limit, do not set intensity or lifting limits \
        yourself: keep suggestions easy to moderate and tell them to follow what their clinician has cleared.
        """
    }
}

// MARK: - NOOP calendar (iOS): copy the plan into a "NOOP" calendar in an account the iPhone holds
//
// Uses EventKit only. A Google account added in iOS Settings → Calendar → Accounts appears as a CalDAV
// source; a calendar created in it syncs to that Google account and can be shared from Google Calendar
// like any other. NOOP never talks to Google itself.

#if os(iOS)
@MainActor
final class NoopCalendarSync: ObservableObject {
    static let shared = NoopCalendarSync()

    /// UserDefaults key holding the NOOP calendar's identifier (device-local, not backed up).
    static let calendarIdKey = "coach.noopCalendarId"
    /// Whether the Coach may see the wearer's busy TIMES (never titles) for the next 14 days.
    static let shareBusyKey = "coach.shareBusyTimes"
    /// 12.2.6: the Apple Calendar switch. Unset counts as on for someone who already linked a calendar.
    static let enabledKey = "coach.appleCalendarSync"

    private let store = EKEventStore()
    @Published private(set) var authorized = false
    @Published private(set) var denied = false
    @Published var lastMessage: String?
    @Published private(set) var enabled: Bool
    @Published private(set) var lastSynced: Date?
    private var watch: AnyCancellable?

    init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: Self.enabledKey) as? Bool ?? (d.string(forKey: Self.calendarIdKey) != nil)
        refreshStatus()
    }

    /// Follow the plan while the switch is on. `calendarEventId` is blanked before comparing because a
    /// sync writes it back into the plan, which would otherwise start the next sync.
    func startWatching(_ plan: WorkoutPlanStore) {
        guard watch == nil else { return }
        watch = plan.$state
            .map { state in state.sessions.map { s -> PlannedWorkout in var c = s; c.calendarEventId = nil; return c } }
            .removeDuplicates()
            .debounce(for: .seconds(1.5), scheduler: RunLoop.main)
            .sink { [weak self, weak plan] _ in
                guard let self, let plan, self.enabled, self.noopCalendar != nil else { return }
                self.sync(plan, today: Repository.dayString(Date()))
            }
    }

    func turnOn(plan: WorkoutPlanStore) async {
        lastMessage = nil
        refreshStatus()
        if !authorized && !denied { await requestAccess() }
        guard authorized else {
            lastMessage = "Calendar access is off. Turn it on in iPhone Settings → NOOP → Calendars, then try again."
            return
        }
        setEnabled(true)
        startWatching(plan)
        if noopCalendar == nil, writableSources.count == 1 { ensureCalendar(in: writableSources[0]) }
        if noopCalendar != nil { sync(plan, today: Repository.dayString(Date())) }
    }

    func turnOff() {
        setEnabled(false)
        lastMessage = "Apple Calendar sync is off. Sessions already sent stay in your calendar."
    }

    private func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
    }

    func refreshStatus() {
        let s = EKEventStore.authorizationStatus(for: .event)
        authorized = (s == .fullAccess)
        denied = (s == .denied || s == .restricted)
    }

    func requestAccess() async {
        do {
            _ = try await store.requestFullAccessToEvents()
        } catch {
            lastMessage = error.localizedDescription
        }
        refreshStatus()
    }

    /// Accounts that can hold a new calendar, iCloud first (Google has its own switch since 12.2.6).
    var writableSources: [EKSource] {
        let kinds: [EKSourceType] = [.calDAV, .exchange, .local]
        let ok = store.sources.filter { kinds.contains($0.sourceType) }
        return ok.sorted { a, b in
            let ga = a.title.localizedCaseInsensitiveContains("icloud")
            let gb = b.title.localizedCaseInsensitiveContains("icloud")
            if ga != gb { return ga }
            return a.title < b.title
        }
    }

    var noopCalendar: EKCalendar? {
        guard authorized, let id = UserDefaults.standard.string(forKey: Self.calendarIdKey) else { return nil }
        return store.calendar(withIdentifier: id)
    }

    /// Create (or find) the NOOP calendar in the chosen account.
    @discardableResult
    func ensureCalendar(in source: EKSource) -> EKCalendar? {
        if let c = noopCalendar, c.source.sourceIdentifier == source.sourceIdentifier { return c }
        if let existing = store.calendars(for: .event).first(where: {
            $0.title == "NOOP" && $0.source.sourceIdentifier == source.sourceIdentifier
        }) {
            UserDefaults.standard.set(existing.calendarIdentifier, forKey: Self.calendarIdKey)
            return existing
        }
        let cal = EKCalendar(for: .event, eventStore: store)
        cal.title = "NOOP"
        cal.source = source
        do {
            try store.saveCalendar(cal, commit: true)
            UserDefaults.standard.set(cal.calendarIdentifier, forKey: Self.calendarIdKey)
            lastMessage = "Made the NOOP calendar in \(source.title)."
            return cal
        } catch {
            lastMessage = "Couldn't make the calendar in \(source.title): \(error.localizedDescription)"
            return nil
        }
    }

    /// Copy every not-yet-done session from today on into the NOOP calendar, updating ones already
    /// copied. Returns how many events were written.
    @discardableResult
    func sync(_ plan: WorkoutPlanStore, today: String) -> Int {
        guard let cal = noopCalendar else {
            lastMessage = "Pick an account to make the NOOP calendar in first."
            return 0
        }
        var written = 0
        var failure: String?
        var linked: [(session: PlannedWorkout, event: EKEvent)] = []
        for s in plan.sessions where s.day >= today {
            guard let start = Self.startDate(s) else { continue }
            let title = s.done ? "✓ \(s.title)" : s.title
            let end = start.addingTimeInterval(Double(s.minutes) * 60)
            let notes = [s.detail, "Planned with NOOP Coach"].filter { !$0.isEmpty }.joined(separator: "\n\n")
            let existing = s.calendarEventId.flatMap { store.event(withIdentifier: $0) }
                ?? unlinkedEvent(title: s.title, start: start, end: end, in: cal)
            let event = existing ?? EKEvent(eventStore: store)
            if existing != nil, event.title == title, event.startDate == start, event.endDate == end,
               event.notes == notes, event.calendar?.calendarIdentifier == cal.calendarIdentifier {
                linked.append((s, event))
                continue
            }
            event.calendar = cal
            event.title = title
            event.startDate = start
            event.endDate = end
            event.notes = notes
            do {
                try store.save(event, span: .thisEvent, commit: false)
                linked.append((s, event))
                written += 1
            } catch {
                failure = "Couldn't save \(s.title): \(error.localizedDescription)"
            }
        }
        do { try store.commit() } catch {
            store.reset()
            lastMessage = error.localizedDescription
            return 0
        }
        // Read identifiers only after the commit: a new event is not guaranteed one before it, and a
        // missing identifier would make the next live sync add the session a second time.
        for (s, event) in linked {
            let id: String? = event.eventIdentifier
            if let id, id != s.calendarEventId { plan.setCalendarEventId(id, for: s.id) }
        }
        lastSynced = Date()
        lastMessage = failure
        return written
    }

    /// An event already in the NOOP calendar for this session that the plan holds no identifier for.
    private func unlinkedEvent(title: String, start: Date, end: Date, in cal: EKCalendar) -> EKEvent? {
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: [cal])
        return store.events(matching: pred).first {
            $0.startDate == start && ($0.title == title || $0.title == "✓ \(title)")
        }
    }

    /// Remove a session's event from the NOOP calendar (used when the session is deleted).
    func removeEvent(id: String?) {
        guard authorized, let id, let e = store.event(withIdentifier: id) else { return }
        try? store.remove(e, span: .thisEvent, commit: true)
    }

    /// Busy blocks (start–end times only, never titles) on the wearer's OTHER calendars for one day.
    func busyBlocks(on day: String) -> [String] {
        guard authorized, let start = Self.dayStart(day) else { return [] }
        let end = start.addingTimeInterval(86_400)
        let others = store.calendars(for: .event).filter { $0.calendarIdentifier != noopCalendar?.calendarIdentifier }
        guard !others.isEmpty else { return [] }
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: others)
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return store.events(matching: pred)
            .filter { !$0.isAllDay }
            .sorted { $0.startDate < $1.startDate }
            .map { "\(f.string(from: $0.startDate))–\(f.string(from: $0.endDate))" }
    }

    /// The Coach's view of the next 14 days' busy times, when the wearer allowed it.
    func busyContext(today: String) -> String {
        guard enabled, authorized, UserDefaults.standard.bool(forKey: Self.shareBusyKey),
              let start = Self.dayStart(today) else { return "" }
        var lines: [String] = []
        for offset in 0..<14 {
            let date = start.addingTimeInterval(Double(offset) * 86_400 + 3_600)
            let key = Repository.dayString(date)
            let blocks = busyBlocks(on: key)
            if !blocks.isEmpty { lines.append("  \(key): busy \(blocks.joined(separator: ", "))") }
        }
        guard !lines.isEmpty else { return "CALENDAR: no busy times in the next 14 days." }
        return (["CALENDAR, busy times only (next 14 days):"] + lines).joined(separator: "\n")
    }

    static func dayStart(_ day: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: day).map { Calendar.current.startOfDay(for: $0) }
    }

    static func startDate(_ s: PlannedWorkout) -> Date? {
        dayStart(s.day).map { $0.addingTimeInterval(Double(s.startMinute) * 60) }
    }
}
#endif
