import SwiftUI
import MarkdownUI
import StrandDesign
import WhoopStore

/// 12.2.3: the Coach's schedule mode. Opened from the calendar button in the Coach composer, it takes
/// the transcript's place on screen: a month calendar of planned sessions (accent dots) and recorded
/// workouts (green dots), the selected day's detail, the Coach's latest reply, and (iOS) the NOOP calendar link that copies the plan into an account the
/// iPhone already holds, such as Google.
///
/// The conversation itself still goes through the shared composer and `AICoachEngine.send`; schedule mode
/// only changes what the Coach is given (see `AICoachEngine.buildFullContext`).
///
/// 12.2.9: what the Coach suggests sits on the calendar itself (hollow dots, then the day's card) and each
/// one is accepted, changed or declined there. A planned session can be dragged to another day, any day can
/// be handed to the Coach, and the outlook card shows where the plan is heading.
struct CoachScheduleView: View {
    @EnvironmentObject var coach: AICoachEngine
    @EnvironmentObject var repo: Repository
    @ObservedObject private var plan = WorkoutPlanStore.shared
    @ObservedObject private var google = GoogleCalendarSync.shared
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
    /// The suggestion open in the editor, so saving it counts as an answer to the Coach.
    @State private var editingSuggestion: CoachPlanSuggestion?
    @State private var dropDay: String?
    @State private var projection: TrainingProjection?
    @State private var recordedMinutes: [String: Int] = [:]

    private var today: String { Repository.dayString(Date()) }

    static let planningPrompts = [
        "Build my training week",
        "Plan a 4-week block with me",
        "Review my last 4 weeks of training",
        "Move today's session, I'm not recovered",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CoachGoogleCalendarCard()
            monthCard
            dayCard
            outlookCard
            coachCard
            #if os(iOS)
            if !google.enabled { CoachAppleCalendarCard() }
            #endif
        }
        .task {
            google.startWatching(plan)
            #if os(iOS)
            calendarSync.startWatching(plan)
            #endif
            await loadRecorded()
        }
        .sheet(item: $editing, onDismiss: { editingSuggestion = nil }) { session in
            PlannedWorkoutEditor(session: session,
                                 isNew: !plan.sessions.contains { $0.id == session.id }) { saved in
                plan.upsert(saved)
                if let s = editingSuggestion { plan.markHandled(s) }
                jump(to: saved.day)
            } onDelete: { id in
                removeSession(id)
            }
        }
        .onChangeCompat(of: plan.state) { _ in refreshProjection() }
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
                    if !suggestions.isEmpty {
                        HStack(spacing: 5) {
                            Circle().strokeBorder(StrandPalette.accent, lineWidth: 1).frame(width: 7, height: 7)
                            Text("Suggested").font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textTertiary)
                        }
                    }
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
        let suggested = suggestions.filter { $0.day == day }.count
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
                            .fill(selected ? StrandPalette.goldDeepText : planned.allSatisfy(\.done) ? StrandPalette.textTertiary : StrandPalette.accent)
                            .frame(width: 5, height: 5)
                    }
                    if suggested > 0 {
                        Circle()
                            .strokeBorder(selected ? StrandPalette.goldDeepText : StrandPalette.accent, lineWidth: 1)
                            .frame(width: 6, height: 6)
                    }
                    if hasRecorded {
                        Circle().fill(selected ? StrandPalette.goldDeepText : StrandPalette.chargeColor).frame(width: 5, height: 5)
                    }
                }
                .frame(height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? StrandPalette.accent : dropDay == day ? StrandPalette.surfaceInset : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder((isToday || dropDay == day) && !selected ? StrandPalette.focusRing : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: String.self) { items, _ in
            guard day >= today, let raw = items.first, let id = UUID(uuidString: raw),
                  plan.sessions.contains(where: { $0.id == id }) else { return false }
            plan.move(id, to: day)
            selectedDay = day
            return true
        } isTargeted: { over in
            if over { dropDay = day >= today ? day : nil } else if dropDay == day { dropDay = nil }
        }
        .accessibilityLabel("\(Self.dayTitle(day))\(planned.isEmpty ? "" : ", \(planned.count) planned")\(suggested == 0 ? "" : ", \(suggested) suggested by Coach")\(hasRecorded ? ", workout recorded" : "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                let offered = suggestions.filter { $0.day == selectedDay }
                if done.isEmpty && planned.isEmpty && offered.isEmpty {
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
                ForEach(offered) { suggestionRow($0) }
                if selectedDay >= today { dayPrompts(hasPlan: !planned.isEmpty) }
            }
        }
    }

    @ViewBuilder private func plannedRow(_ s: PlannedWorkout) -> some View {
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
        .draggable(s.id.uuidString)
        .contextMenu {
            if !s.done {
                if let next = TrainingProjection.day(max(s.day, today), plus: 1) {
                    Button { plan.move(s.id, to: next); jump(to: next) } label: {
                        Label("Move to \(Self.shortDay(next))", systemImage: "arrow.right")
                    }
                }
                Button { ask("Can you find a better day for \(s.title) on \(s.day)? Tell me why.") } label: {
                    Label("Ask Coach to move it", systemImage: "bubble.left")
                }
                .disabled(coach.sending)
            }
            Button(role: .destructive) { removeSession(s.id) } label: { Label("Delete", systemImage: "trash") }
        }
        if !s.done, s.day <= today, let match = TrainingProjection.recordedMatch(for: s, in: recorded[s.day] ?? []) {
            HStack(spacing: NoopMetrics.space2) {
                Text("Looks like you did this: \(Self.recordedLine(match))")
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Mark done") { plan.toggleDone(s.id) }
                    .buttonStyle(NoopButtonStyle(.secondary))
            }
        }
    }

    /// Something the Coach suggested for the selected day. Dashed until the wearer answers it.
    private func suggestionRow(_ s: CoachPlanSuggestion) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            Text("COACH SUGGESTS")
                .font(StrandFont.overline)
                .tracking(StrandFont.overlineTracking)
                .foregroundStyle(StrandPalette.textTertiary)
            Text(Self.suggestionTitle(s))
                .font(StrandFont.body)
                .foregroundStyle(StrandPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if case .add(let w) = s.change, !w.detail.isEmpty {
                Text(w.detail)
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: NoopMetrics.space2) {
                Button(Self.acceptLabel(s)) { accept(s) }
                    .buttonStyle(NoopButtonStyle(.primary))
                if let draft = Self.editable(s) {
                    Button("Change") {
                        editingSuggestion = s
                        editing = draft
                    }
                    .buttonStyle(NoopButtonStyle(.secondary))
                }
                Button("No thanks") { plan.decline(s) }
                    .buttonStyle(NoopButtonStyle(.tertiary))
            }
        }
        .padding(NoopMetrics.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(StrandPalette.accent, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }

    /// Hand the selected day to the Coach.
    private func dayPrompts(hasPlan: Bool) -> some View {
        let date = selectedDay
        let prompts: [(String, String)] = hasPlan
            ? [("Is this right for me?", "Look at what I have planned on \(date). Does it fit my recovery, sleep and recent training? Suggest a change if not."),
               ("Make it easier", "Suggest an easier version of what I have planned on \(date), and say what it swaps.")]
            : [("Suggest a session", "Suggest one session for \(date) that fits my recent training and the rest of my plan."),
               ("Should I rest?", "Should \(date) be a rest day? Look at my recovery, sleep and the days around it.")]
        return HStack(spacing: NoopMetrics.space2) {
            ForEach(prompts, id: \.0) { label, prompt in
                Button { ask(prompt) } label: { promptChip(label) }
                    .buttonStyle(LiquidPressStyle())
                    .disabled(coach.sending)
                    .accessibilityHint("Asks Coach about this day")
            }
        }
    }

    // MARK: Outlook

    @ViewBuilder private var outlookCard: some View {
        if let p = projection, p.weeks.contains(where: { $0.minutes > 0 }) {
            StrandCard(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("WHERE YOUR PLAN IS HEADING")
                        .font(StrandFont.overline)
                        .tracking(StrandFont.overlineTracking)
                        .foregroundStyle(StrandPalette.textTertiary)
                    Text(Self.outlookLine(p))
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    outlookBars(p)
                    Text("Training time in 7-day blocks: recorded behind, planned ahead. Arithmetic on your sessions, not a prediction of fitness or a medical limit.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        ask(p.firstSteep == nil
                            ? "Look at where my plan is heading over the next 4 weeks and suggest what to add, move or drop."
                            : "My plan steps up quickly around \(p.firstSteep?.start ?? today). Suggest how to spread it out.")
                    } label: {
                        Text(p.firstSteep == nil ? "Shape the next 4 weeks with Coach" : "Ask Coach to even it out")
                    }
                    .buttonStyle(NoopButtonStyle(.secondary, fullWidth: true))
                    .disabled(coach.sending)
                }
            }
        }
    }

    private func outlookBars(_ p: TrainingProjection) -> some View {
        let top = CGFloat(max(1, p.weeks.map(\.minutes).max() ?? 1))
        return HStack(alignment: .bottom, spacing: 6) {
            ForEach(p.weeks) { w in
                VStack(spacing: 4) {
                    Text("\(w.minutes)")
                        .font(StrandFont.captionNumber)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(!w.ahead ? StrandPalette.chargeColor
                              : w.step == .steep ? StrandPalette.statusWarning : StrandPalette.accent)
                        .frame(height: max(3, 64 * CGFloat(w.minutes) / top))
                    Text(Self.blockLabel(w.start))
                        .font(StrandFont.captionNumber)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("7 days from \(Self.shortDay(w.start)): \(w.minutes) minutes \(w.ahead ? "planned" : "recorded")\(w.step == .steep ? ", a big step up" : "")")
            }
        }
        .frame(height: 104, alignment: .bottom)
    }

    static func outlookLine(_ p: TrainingProjection) -> String {
        guard p.usual >= TrainingProjection.minimumUsual else {
            return "Not enough recorded training in the last 28 days to compare your plan with yet."
        }
        if let w = p.firstSteep {
            return "The 7 days from \(shortDay(w.start)) hold \(w.minutes) min, a big step up from the weeks before. Consider spreading it out."
        }
        let next = p.ahead.first?.minutes ?? 0
        if next == 0 { return "You usually train about \(p.usual) min a week. Nothing is planned for the next 7 days." }
        return "\(next) min planned over the next 7 days. You usually do about \(p.usual)."
    }

    static func blockLabel(_ day: String) -> String {
        guard let d = NoopDayParse.date(day) else { return day }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("M/d")
        return f.string(from: d)
    }

    // MARK: Coach

    private var latestReply: String? {
        coach.messages.last(where: { $0.role == .assistant })?.text
    }

    private var suggestions: [CoachPlanSuggestion] {
        guard !coach.sending, let reply = coach.messages.last(where: { $0.role == .assistant }) else { return [] }
        return CoachPlanSuggestion.parse(reply.text, plan: plan.sessions, today: today, source: reply.id.uuidString).filter { !plan.isHandled($0) }
    }

    private func accept(_ s: CoachPlanSuggestion) {
        #if os(iOS)
        if case .remove(let session) = s.change { calendarSync.removeEvent(id: session.calendarEventId) }
        #endif
        plan.accept(s)
    }

    private func removeSession(_ id: UUID) {
        #if os(iOS)
        calendarSync.removeEvent(id: plan.sessions.first { $0.id == id }?.calendarEventId)
        #endif
        plan.remove(id)
    }

    private func ask(_ prompt: String) {
        addedNote = nil
        onPrompt(prompt)
    }

    static func suggestionTitle(_ s: CoachPlanSuggestion) -> String {
        switch s.change {
        case .add(let w): return "\(w.startLabel) · \(w.title) · \(w.minutes) min"
        case .move(let w, let day, let start):
            var to = w
            to.startMinute = start
            return "Move \(w.title) from \(shortDay(w.day)) \(w.startLabel) to \(shortDay(day)) \(to.startLabel)"
        case .remove(let w): return "Take \(w.title) off \(shortDay(w.day))"
        }
    }

    static func acceptLabel(_ s: CoachPlanSuggestion) -> String {
        switch s.change {
        case .add: return "Add"
        case .move: return "Move"
        case .remove: return "Remove"
        }
    }

    /// The session to open when the wearer wants a suggestion with a change of their own.
    static func editable(_ s: CoachPlanSuggestion) -> PlannedWorkout? {
        switch s.change {
        case .add(let w): return w
        case .move(var w, let day, let start):
            w.day = day
            w.startMinute = start
            return w
        case .remove: return nil
        }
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
                    Text("Tell Coach what you're training for and which days you can train. It reads your recent workouts, recovery and sleep, and suggests changes on your calendar. You accept, change or turn down each one.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let open = suggestions
                if !open.isEmpty {
                    Divider().overlay(StrandPalette.hairline)
                    Text(open.count == 1 ? "1 suggestion on your calendar" : "\(open.count) suggestions on your calendar")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textPrimary)
                    ForEach(open) { s in
                        Button { jump(to: s.day) } label: {
                            HStack(spacing: NoopMetrics.space2) {
                                Text("\(Self.shortDay(s.day)) · \(Self.suggestionTitle(s))")
                                    .font(StrandFont.captionNumber)
                                    .foregroundStyle(StrandPalette.textSecondary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(StrandFont.caption)
                                    .foregroundStyle(StrandPalette.textTertiary)
                            }
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows it on its day")
                    }
                    Button("Accept all") {
                        open.forEach(accept)
                        addedNote = open.count == 1 ? "Your plan is updated." : "\(open.count) changes made to your plan."
                        if let first = open.first?.day { jump(to: first) }
                    }
                    .buttonStyle(NoopButtonStyle(.primary, fullWidth: true))
                }
                if let addedNote {
                    Text(addedNote).font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textTertiary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.planningPrompts, id: \.self) { prompt in
                            Button { ask(prompt) } label: {
                                promptChip(prompt)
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

    private func promptChip(_ label: String) -> some View {
        Text(label)
            .font(StrandFont.captionNumber)
            .foregroundStyle(StrandPalette.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(StrandPalette.surfaceInset, in: Capsule(style: .continuous))
            .overlay(Capsule(style: .continuous).strokeBorder(StrandPalette.hairline, lineWidth: 1))
    }

    // MARK: Data

    private func loadRecorded() async {
        let rows = await repo.workoutRows(days: 120)
        var byDay: [String: [WorkoutRow]] = [:]
        for w in rows {
            byDay[Repository.dayString(Date(timeIntervalSince1970: TimeInterval(w.startTs))), default: []].append(w)
        }
        recorded = byDay
        recordedMinutes = TrainingProjection.recordedMinutes(rows, dayKey: Repository.dayString)
        refreshProjection()
    }

    private func refreshProjection() {
        projection = .make(recorded: recordedMinutes, plan: plan.sessions, today: today)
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
