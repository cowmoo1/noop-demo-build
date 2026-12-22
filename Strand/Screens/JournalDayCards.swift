import SwiftUI
import StrandDesign

// MARK: - The rest of the day's journal (12.2.9)
//
// Supplements, meals and the Coach, for the day the journal is showing. The two logs are the same stores
// the Coach composer opens, so ticking a dose here ticks it there.

struct JournalSupplementsCard: View {
    let day: String
    @ObservedObject private var store = SupplementStore.shared
    @State private var showingLog = false

    var body: some View {
        let list = store.supplements.filter { store.isInList($0, on: day) }
        let totals = store.dayTotals(day)
        NoopCard {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                header(taken: totals.taken, planned: totals.planned)
                if list.isEmpty {
                    Text("Add what you take once, then tick it off here each day.")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 0) { ForEach(list) { row($0) } }
                }
                HStack(spacing: NoopMetrics.space2) {
                    if totals.planned > 0, totals.taken < totals.planned {
                        Button("Take all") { store.completeDay(day) }
                            .buttonStyle(NoopButtonStyle(.secondary))
                    }
                    Button(list.isEmpty ? "Add supplements" : "Edit list") { showingLog = true }
                        .buttonStyle(NoopButtonStyle(.tertiary))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showingLog) { SupplementLogView(initialDay: day) }
    }

    private func header(taken: Int, planned: Int) -> some View {
        HStack {
            Label("Supplements", systemImage: "pills.fill")
                .font(StrandFont.headline)
                .foregroundStyle(StrandPalette.textPrimary)
            Spacer()
            if planned > 0 {
                Text("\(taken) of \(planned) taken")
                    .font(StrandFont.caption)
                    .foregroundStyle(taken >= planned ? StrandPalette.accent : StrandPalette.textSecondary)
            }
        }
    }

    private func row(_ supplement: Supplement) -> some View {
        let done = store.isComplete(supplement, day: day)
        let taken = store.dosesTaken(supplement, day: day)
        let plan = store.plan(for: supplement, day: day)
        return Button { store.toggle(supplement, day: day) } label: {
            HStack(spacing: NoopMetrics.space3) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(StrandFont.headline)
                    .foregroundStyle(done ? StrandPalette.accent : StrandPalette.textTertiary)
                Text(supplement.name)
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if plan > 1 {
                    Text("\(taken)/\(plan)")
                        .font(StrandFont.caption)
                        .foregroundStyle(StrandPalette.textSecondary)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(supplement.name)
        .accessibilityValue(done ? Text("Taken") : Text("\(taken) of \(plan) taken"))
    }
}

struct JournalMealsCard: View {
    let day: String
    @EnvironmentObject private var coach: AICoachEngine
    @EnvironmentObject private var repo: Repository
    @ObservedObject private var store = FoodLogStore.shared
    @State private var showingLog = false
    @State private var draft = ""

    private var isToday: Bool { day == Repository.dayString(Date()) }

    var body: some View {
        let entries = Array(store.entriesOn(day: day).reversed())
        let totals = FoodLogMath.totals(entries)
        NoopCard {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                HStack {
                    Label("Meals", systemImage: "fork.knife")
                        .font(StrandFont.headline)
                        .foregroundStyle(StrandPalette.textPrimary)
                    Spacer()
                    if entries.contains(where: { !$0.isPending }) {
                        Text(totals.hasProtein
                             ? "\(Int(totals.kcal.rounded())) kcal · \(Int(totals.proteinG.rounded())) g protein"
                             : "\(Int(totals.kcal.rounded())) kcal")
                            .font(StrandFont.caption)
                            .foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                if entries.isEmpty {
                    Text(isToday ? "Nothing logged yet today." : "Nothing logged this day.")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                }
                ForEach(entries) { row($0) }
                // A quick note is stamped with the time it is saved, so it is only offered for today.
                if isToday {
                    HStack(spacing: NoopMetrics.space2) {
                        TextField("What did you eat?", text: $draft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(add)
                        Button("Add", action: add)
                            .buttonStyle(NoopButtonStyle(.secondary))
                            .disabled(trimmed.isEmpty)
                    }
                }
                if let problem = store.lastProblem {
                    Text(problem)
                        .font(StrandFont.caption)
                        .foregroundStyle(StrandPalette.statusWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Open food log") { showingLog = true }
                    .buttonStyle(NoopButtonStyle(.tertiary))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showingLog) {
            FoodLogView().environmentObject(coach).environmentObject(repo)
        }
    }

    private func row(_ entry: FoodEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: NoopMetrics.space3) {
            Text(entry.at, style: .time)
                .font(StrandFont.caption)
                .foregroundStyle(StrandPalette.textTertiary)
            Text(entry.name)
                .font(StrandFont.subhead)
                .foregroundStyle(StrandPalette.textPrimary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if store.estimating.contains(entry.id) {
                ProgressView().controlSize(.small)
            } else {
                Text(entry.isPending ? "No numbers yet" : "\(Int(entry.kcal.rounded())) kcal")
                    .font(StrandFont.caption)
                    .foregroundStyle(StrandPalette.textSecondary)
            }
        }
    }

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func add() {
        guard !trimmed.isEmpty else { return }
        store.save(note: trimmed, photoBase64: nil, scaleGrams: nil, coach: coach, repo: repo)
        draft = ""
    }
}

/// Hands the day to the Coach, and says whether the Coach can see the answers.
struct JournalCoachCard: View {
    let day: String
    @EnvironmentObject private var coach: AICoachEngine
    @EnvironmentObject private var router: NavRouter
    @AppStorage("noop.coachEnabled") private var coachEnabled = true
    @AppStorage(AICoachEngine.journalKey) private var shareJournal = true

    var body: some View {
        if coachEnabled {
            NoopCard(tint: StrandPalette.chargeColor) {
                VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                    Label("Go over it with Coach", systemImage: "sparkles")
                        .font(StrandFont.headline)
                        .foregroundStyle(StrandPalette.textPrimary)
                    Text("Coach reads this day's journal, supplements and meals next to your charge and rest.")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle(isOn: $shareJournal) {
                        Text("Share journal answers with Coach")
                            .font(StrandFont.subhead)
                            .foregroundStyle(StrandPalette.textPrimary)
                    }
                    .toggleStyle(.switch)
                    .tint(StrandPalette.accent)
                    if !coach.dataConsent {
                        Text("Coach can't see your data yet. Turn on \"Let the coach use my data\" in Coach settings.")
                            .font(StrandFont.caption)
                            .foregroundStyle(StrandPalette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Ask Coach about this day") {
                        coach.pendingPrompt = String(localized: "Go over my journal, supplements and meals for \(day). What stands out next to my charge and rest, and what is one thing to do differently tomorrow?")
                        router.openCoach()
                    }
                    .buttonStyle(NoopButtonStyle(.primary, fullWidth: true))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
