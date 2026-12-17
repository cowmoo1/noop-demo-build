import SwiftUI
import MarkdownUI
import StrandDesign
import WhoopStore

/// 12.2.3: the Coach's schedule mode. Opened from the calendar button in the Coach composer, it takes
/// the transcript's place on screen: a month calendar of planned sessions (accent dots) and recorded
/// workouts (green dots), the selected day's detail, the Coach's latest reply with any sessions it
/// proposed ready to add, and (iOS) the NOOP calendar link that copies the plan into an account the
/// iPhone already holds, such as Google.
///
/// The conversation itself still goes through the shared composer and `AICoachEngine.send`; schedule mode
/// only changes what the Coach is given (see `AICoachEngine.buildFullContext`).
struct CoachScheduleView: View {
    @EnvironmentObject var coach: AICoachEngine
    @EnvironmentObject var repo: Repository
    @ObservedObject private var plan = WorkoutPlanStore.shared
    @ObservedObject private var google = GoogleCalendarSync.shared
    @AppStorage(GoogleCalendarSync.shareBusyKey) private var shareBusyTimes = false
    @AppStorage(GoogleCalendarSync.clientIdKey) private var pastedClientID = ""
    #if os(iOS)
    @ObservedObject private var calendarSync = NoopCalendarSync.shared
    #endif

    /// Sends a prompt through the Coach screen's own send path.
    var onPrompt: (String) -> Void

    @State private var month: Date = CoachScheduleView.startOfMonth(Date())
    @State private var selectedDay: String = Repository.dayString(Date())
    @State private var recorded: [String: [WorkoutRow]] = [:]
    @State private var editing: PlannedWorkout?
    @State private var addedNote: String?

    private var today: String { Repository.dayString(Date()) }

    static let planningPrompts = [
        "Build my training week",
        "Plan a 4-week block with me",
        "Review my last 4 weeks of training",
        "Move today's session, I'm not recovered",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            googleCard
            monthCard
            dayCard
            coachCard
            #if os(iOS)
            if !google.enabled { calendarCard }
            #endif
        }
        .task {
            google.startWatching(plan)
            await loadRecorded()
        }
        .sheet(item: $editing) { session in
            PlannedWorkoutEditor(session: session,
                                 isNew: !plan.sessions.contains { $0.id == session.id }) { saved in
                plan.upsert(saved)
            } onDelete: { id in
                #if os(iOS)
                calendarSync.removeEvent(id: plan.sessions.first { $0.id == id }?.calendarEventId)
                #endif
                plan.remove(id)
            }
        }
    }

    // MARK: Month grid

    private var monthCard: some View {
        StrandCard(padding: 14) {
            VStack(spacing: 10) {
                HStack {
                    Button { shiftMonth(-1) } label: {
                        Image(systemName: "chevron.left").frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous month")
                    Spacer()
                    Text(Self.monthTitle(month))
                        .font(StrandFont.headline)
                        .foregroundStyle(StrandPalette.textPrimary)
                    Spacer()
                    Button { shiftMonth(1) } label: {
                        Image(systemName: "chevron.right").frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next month")
                }
                .foregroundStyle(StrandPalette.textSecondary)

                let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(Array(Self.weekdaySymbols().enumerated()), id: \.offset) { _, s in
                        Text(s)
                            .font(StrandFont.overline)
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                    ForEach(Array(Self.gridDays(for: month).enumerated()), id: \.offset) { _, day in
                        if let day { dayCell(day) } else { Color.clear.frame(height: 40) }
                    }
                }

                HStack(spacing: 14) {
                    legendDot(StrandPalette.accent, "Planned")
                    legendDot(StrandPalette.chargeColor, "Recorded")
                    Spacer()
                    Button("Today") {
                        month = Self.startOfMonth(Date())
                        selectedDay = today
                    }
                    .font(StrandFont.captionNumber)
                    .buttonStyle(.plain)
                    .foregroundStyle(StrandPalette.textSecondary)
                }
            }
        }
    }

    private func dayCell(_ day: String) -> some View {
        let selected = day == selectedDay
        let isToday = day == today
        let planned = plan.sessions(on: day)
        let hasRecorded = !(recorded[day] ?? []).isEmpty
        return Button {
            selectedDay = day
        } label: {
            VStack(spacing: 3) {
                Text(String(Int(day.suffix(2)) ?? 0))
                    .font(StrandFont.bodyNumber)
                    .foregroundStyle(selected ? StrandPalette.goldDeepText : StrandPalette.textPrimary)
                HStack(spacing: 3) {
                    if !planned.isEmpty {
                        Circle()
                            .fill(planned.allSatisfy(\.done) ? StrandPalette.textTertiary : StrandPalette.accent)
                            .frame(width: 5, height: 5)
                    }
                    if hasRecorded {
                        Circle().fill(StrandPalette.chargeColor).frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(selected ? StrandPalette.accent : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isToday && !selected ? StrandPalette.focusRing : Color.clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(day)\(planned.isEmpty ? "" : ", \(planned.count) planned")\(hasRecorded ? ", workout recorded" : "")")
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textTertiary)
        }
    }

    // MARK: Selected day

    private var dayCard: some View {
        StrandCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(Self.dayTitle(selectedDay))
                        .font(StrandFont.headline)
                        .foregroundStyle(StrandPalette.textPrimary)
                    Spacer()
                    Button {
                        editing = PlannedWorkout(day: selectedDay, title: "")
                    } label: {
                        Label("Add", systemImage: "plus")
                            .font(StrandFont.captionNumber)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(StrandPalette.surfaceInset, in: Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(StrandPalette.textPrimary)
                    .accessibilityLabel("Add a session on \(selectedDay)")
                }

                let done = recorded[selectedDay] ?? []
                let planned = plan.sessions(on: selectedDay)
                if done.isEmpty && planned.isEmpty {
                    Text(selectedDay < today ? "Nothing recorded or planned." : "Nothing planned yet. Add a session or ask Coach.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
                ForEach(Array(done.enumerated()), id: \.offset) { _, w in
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(StrandPalette.chargeColor)
                        Text(Self.recordedLine(w))
                            .font(StrandFont.subhead)
                            .foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                ForEach(planned) { s in plannedRow(s) }
            }
        }
    }

    private func plannedRow(_ s: PlannedWorkout) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button { plan.toggleDone(s.id) } label: {
                Image(systemName: s.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(s.done ? StrandPalette.chargeColor : StrandPalette.textTertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(s.done ? "Mark not done" : "Mark done")

            Button { editing = s } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title)
                        .font(StrandFont.body)
                        .foregroundStyle(StrandPalette.textPrimary)
                        .strikethrough(s.done)
                    Text("\(s.startLabel) · \(s.minutes) min\(s.fromCoach ? " · from Coach" : "")\(google.isInGoogle(s) ? " · in Google" : (s.calendarEventId != nil ? " · in calendar" : ""))")
                        .font(StrandFont.captionNumber)
                        .foregroundStyle(StrandPalette.textTertiary)
                    if !s.detail.isEmpty {
                        Text(s.detail)
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit \(s.title)")
        }
    }

    // MARK: Coach

    private var latestReply: String? {
        coach.messages.last(where: { $0.role == .assistant })?.text
    }

    private var proposed: [PlannedWorkout] {
        guard let text = latestReply else { return [] }
        return WorkoutPlanStore.parseCoachPlan(text).filter { !plan.contains($0) }
    }

    private var coachCard: some View {
        StrandCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("PLAN WITH COACH")
                    .font(StrandFont.overline)
                    .tracking(StrandFont.overlineTracking)
                    .foregroundStyle(StrandPalette.textTertiary)

                if coach.sending {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Coach is looking over your training…")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textSecondary)
                    }
                } else if let reply = latestReply {
                    ScrollView {
                        Markdown(reply)
                            .markdownTheme(.strand)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxHeight: 260)
                } else {
                    Text("Tell Coach what you're training for and which days you can train. It reads your recent workouts, recovery and sleep, and suggests sessions you can add here with one tap.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !proposed.isEmpty && !coach.sending {
                    Divider().overlay(StrandPalette.hairline)
                    Text("Suggested sessions")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textPrimary)
                    ForEach(proposed) { s in
                        Text("\(Self.shortDay(s.day)) \(s.startLabel) · \(s.title) · \(s.minutes) min")
                            .font(StrandFont.captionNumber)
                            .foregroundStyle(StrandPalette.textSecondary)
                    }
                    Button {
                        let n = plan.addFromCoach(proposed)
                        addedNote = "Added \(n) session\(n == 1 ? "" : "s") to your plan."
                        if let first = proposed.first?.day { jump(to: first) }
                    } label: {
                        Text("Add all to plan")
                            .font(StrandFont.subhead)
                            .foregroundStyle(StrandPalette.goldDeepText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(StrandPalette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(LiquidPressStyle())
                }
                if let addedNote {
                    Text(addedNote).font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textTertiary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.planningPrompts, id: \.self) { prompt in
                            Button { onPrompt(prompt) } label: {
                                Text(prompt)
                                    .font(StrandFont.captionNumber)
                                    .foregroundStyle(StrandPalette.textSecondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(StrandPalette.surfaceInset, in: Capsule(style: .continuous))
                                    .overlay(Capsule(style: .continuous).strokeBorder(StrandPalette.hairline, lineWidth: 1))
                            }
                            .buttonStyle(LiquidPressStyle())
                            .disabled(coach.sending)
                            .accessibilityLabel("Planning prompt: \(prompt)")
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
    }

    // MARK: Google Calendar (12.2.6)

    private var googleSwitch: Binding<Bool> {
        Binding(
            get: { google.enabled },
            set: { on in
                Task {
                    if on { await google.turnOn(plan: plan) } else { await google.turnOff() }
                }
            })
    }

    private var googleCard: some View {
        StrandCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: googleSwitch) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sync with Google Calendar")
                            .font(StrandFont.headline)
                            .foregroundStyle(StrandPalette.textPrimary)
                        Text(google.enabled
                             ? "On\(google.email.map { " · \($0)" } ?? ""). Your plan updates live in the \"NOOP Training\" calendar."
                             : "Sign in with Google and Coach's plan is built live in your Google Calendar.")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(StrandPalette.accent)
                .disabled(google.busy || (!google.enabled && !google.hasClientID))
                .accessibilityLabel("Sync with Google Calendar")

                if google.busy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Talking to Google…")
                            .font(StrandFont.captionNumber)
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                }

                if !google.enabled && !google.hasClientID {
                    Text("One-time setup: paste the Google OAuth client ID for this app (an iOS client from Google Cloud with the Calendar API turned on).")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    TextField("123-abc.apps.googleusercontent.com", text: $pastedClientID)
                        .font(StrandFont.captionNumber)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }

                if google.enabled {
                    Toggle(isOn: $shareBusyTimes) {
                        Text("Let Coach see when I'm busy (times only, never event names)")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textSecondary)
                    }
                    .tint(StrandPalette.accent)
                    HStack {
                        Button {
                            google.scheduleSync(plan)
                        } label: {
                            Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
                                .font(StrandFont.captionNumber)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .disabled(google.busy)
                        Spacer()
                        if let t = google.lastSynced {
                            Text("Synced \(t, style: .time)")
                                .font(StrandFont.captionNumber)
                                .foregroundStyle(StrandPalette.textTertiary)
                        }
                    }
                }

                if let msg = google.lastMessage {
                    Text(msg)
                        .font(StrandFont.captionNumber)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: NOOP calendar (iOS)

    #if os(iOS)
    private var calendarCard: some View {
        StrandCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("NOOP CALENDAR")
                    .font(StrandFont.overline)
                    .tracking(StrandFont.overlineTracking)
                    .foregroundStyle(StrandPalette.textTertiary)

                if !calendarSync.authorized {
                    Text(calendarSync.denied
                         ? "Calendar access is off. Turn it on in Settings → NOOP → Calendars to send your plan to a NOOP calendar."
                         : "Send your plan to a \"NOOP\" calendar in your Google (or iCloud) account, so it shows in Google Calendar and can be shared from there. Add your Google account first in iPhone Settings → Calendar → Accounts.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !calendarSync.denied {
                        Button("Allow calendar access") { Task { await calendarSync.requestAccess() } }
                            .font(StrandFont.subhead)
                    }
                } else if let cal = calendarSync.noopCalendar {
                    Text("Linked to \"NOOP\" in \(cal.source.title).")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                    Button {
                        calendarSync.sync(plan, today: today)
                    } label: {
                        Label("Send plan to calendar", systemImage: "calendar.badge.plus")
                            .font(StrandFont.subhead)
                    }
                    Toggle(isOn: $shareBusyTimes) {
                        Text("Let Coach see when I'm busy (times only, never event names)")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textSecondary)
                    }
                    .tint(StrandPalette.accent)
                } else {
                    Text("Pick the account to make the NOOP calendar in:")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                    ForEach(calendarSync.writableSources, id: \.sourceIdentifier) { source in
                        Button {
                            calendarSync.ensureCalendar(in: source)
                        } label: {
                            Label(source.title, systemImage: "calendar")
                                .font(StrandFont.subhead)
                        }
                    }
                    if calendarSync.writableSources.isEmpty {
                        Text("No calendar accounts found on this iPhone.")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                }
                if let msg = calendarSync.lastMessage {
                    Text(msg).font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textTertiary)
                }
            }
            .foregroundStyle(StrandPalette.textPrimary)
        }
        .onAppear { calendarSync.refreshStatus() }
    }
    #endif

    // MARK: Data

    private func loadRecorded() async {
        let rows = await repo.workoutRows(days: 120)
        var byDay: [String: [WorkoutRow]] = [:]
        for w in rows {
            byDay[Repository.dayString(Date(timeIntervalSince1970: TimeInterval(w.startTs))), default: []].append(w)
        }
        recorded = byDay
    }

    private func shiftMonth(_ by: Int) {
        if let m = Calendar.current.date(byAdding: .month, value: by, to: month) { month = Self.startOfMonth(m) }
    }

    private func jump(to day: String) {
        selectedDay = day
        if let d = NoopDayParse.date(day) { month = Self.startOfMonth(d) }
    }

    // MARK: Formatting

    static func startOfMonth(_ d: Date) -> Date {
        let c = Calendar.current
        return c.date(from: c.dateComponents([.year, .month], from: d)) ?? d
    }

    static func monthTitle(_ d: Date) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return f.string(from: d)
    }

    static func weekdaySymbols() -> [String] {
        let c = Calendar.current
        let s = c.veryShortStandaloneWeekdaySymbols
        let first = c.firstWeekday - 1
        return Array(s[first...] + s[..<first])
    }

    /// The month's days as day keys, padded with nils so the first lands under its weekday.
    static func gridDays(for month: Date) -> [String?] {
        let c = Calendar.current
        guard let range = c.range(of: .day, in: .month, for: month) else { return [] }
        let lead = (c.component(.weekday, from: month) - c.firstWeekday + 7) % 7
        var out: [String?] = Array(repeating: nil, count: lead)
        for day in range {
            if let d = c.date(byAdding: .day, value: day - 1, to: month) { out.append(Repository.dayString(d)) }
        }
        return out
    }

    static func dayTitle(_ day: String) -> String {
        guard let d = NoopDayParse.date(day) else { return day }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEE MMM d")
        return f.string(from: d)
    }

    static func shortDay(_ day: String) -> String {
        guard let d = NoopDayParse.date(day) else { return day }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return f.string(from: d)
    }

    static func recordedLine(_ w: WorkoutRow) -> String {
        var parts = [w.sport]
        if let dur = w.durationS { parts.append("\(Int((dur / 60).rounded())) min") }
        if let s = w.strain { parts.append("effort \(String(format: "%.1f", s))") }
        if let hr = w.avgHr { parts.append("avg HR \(hr)") }
        return parts.joined(separator: " · ")
    }
}

/// Parses a `yyyy-MM-dd` day key back into local midnight.
enum NoopDayParse {
    static func date(_ day: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: day)
    }
}

/// Add / edit one planned session.
struct PlannedWorkoutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var session: PlannedWorkout
    let isNew: Bool
    var onSave: (PlannedWorkout) -> Void
    var onDelete: (UUID) -> Void

    @State private var date = Date()
    @State private var time = Date()

    var body: some View {
        NavigationStack {
            Form {
                TextField("Session (e.g. Easy run, Upper body)", text: $session.title)
                DatePicker("Day", selection: $date, displayedComponents: .date)
                DatePicker("Start", selection: $time, displayedComponents: .hourAndMinute)
                Stepper("\(session.minutes) min", value: $session.minutes, in: 5...600, step: 5)
                TextField("Details (intervals, paces, sets)", text: $session.detail, axis: .vertical)
                    .lineLimit(2...6)
                Toggle("Done", isOn: $session.done)
                if !isNew {
                    Button("Delete session", role: .destructive) {
                        onDelete(session.id)
                        dismiss()
                    }
                }
            }
            .navigationTitle(isNew ? "New session" : "Edit session")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var s = session
                        s.title = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        s.day = Repository.dayString(date)
                        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
                        s.startMinute = (c.hour ?? 7) * 60 + (c.minute ?? 0)
                        onSave(s)
                        dismiss()
                    }
                    .disabled(session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                date = NoopDayParse.date(session.day) ?? Date()
                time = Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(session.startMinute) * 60)
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 380)
        #endif
    }
}
