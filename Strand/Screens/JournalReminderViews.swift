import SwiftUI
import StrandDesign

// MARK: - Journal reminders on screen (12.2.9)
//
// The morning banner both shells pin to the bottom edge, and the time controls Settings and the journal
// share. The rules live in `JournalReminderPlan`, the state in `JournalReminders`.

/// "Fill in yesterday's journal", shown the first time NOOP is opened in the morning.
struct JournalMorningBanner: View {
    let day: String
    @EnvironmentObject private var router: NavRouter

    private var daysBack: Int {
        JournalReminderPlan.daysBack(day: day, now: Date(), key: Repository.localDayKey) ?? 0
    }

    var body: some View {
        let back = daysBack
        HStack(spacing: NoopMetrics.space3) {
            Image(systemName: "square.and.pencil")
                .font(StrandFont.headline)
                .foregroundStyle(StrandPalette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(back == 0 ? "Start today's journal" : "Fill in yesterday's journal")
                    .font(StrandFont.subhead.weight(.semibold))
                    .foregroundStyle(StrandPalette.textPrimary)
                Text("Habits, supplements and meals")
                    .font(StrandFont.caption)
                    .foregroundStyle(StrandPalette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open") {
                JournalReminders.shared.markMorningHandled()
                router.openJournal(day: back)
            }
            .buttonStyle(NoopButtonStyle(.primary))
            Button { JournalReminders.shared.markMorningHandled() } label: {
                Image(systemName: "xmark")
                    .font(StrandFont.caption.weight(.semibold))
                    .foregroundStyle(StrandPalette.textSecondary)
                    .frame(width: 32, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Not now")
        }
        .padding(.leading, NoopMetrics.space4)
        .padding(.trailing, NoopMetrics.space2)
        .padding(.vertical, NoopMetrics.space2)
        .background(StrandPalette.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: NoopMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: NoopMetrics.cardRadius, style: .continuous)
            .strokeBorder(StrandPalette.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// Switches and times for both reminders.
struct JournalReminderControls: View {
    @ObservedObject private var reminders = JournalReminders.shared

    var body: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space3) {
            row("Morning reminder", detail: "A banner the first time you open NOOP after this time.",
                isOn: $reminders.morningEnabled,
                time: minuteBinding({ reminders.morningMinute }, { reminders.morningMinute = $0 }))
            row("Before-bed reminder",
                detail: reminders.eveningMinute == nil
                    ? "A notification that follows your wind-down time." : "A notification at the time you picked.",
                isOn: $reminders.eveningEnabled,
                time: minuteBinding({ reminders.tonightMinute }, { reminders.eveningMinute = $0 }))
            if reminders.eveningEnabled, reminders.eveningMinute != nil {
                Button("Follow my wind-down time") { reminders.eveningMinute = nil }
                    .buttonStyle(NoopButtonStyle(.tertiary))
            }
            if reminders.eveningEnabled, reminders.permission == .denied {
                HStack(spacing: NoopMetrics.space2) {
                    Image(systemName: "bell.slash.fill")
                        .foregroundStyle(StrandPalette.statusWarning)
                        .accessibilityHidden(true)
                    Text("Notifications are off for NOOP, so the before-bed reminder can't show.")
                        .font(StrandFont.caption)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Open Settings") { JournalReminders.openNotificationSettings() }
                        .buttonStyle(NoopButtonStyle(.secondary))
                }
            }
        }
    }

    private func row(_ title: LocalizedStringKey, detail: LocalizedStringKey, isOn: Binding<Bool>,
                     time: Binding<Date>) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space1) {
            Toggle(isOn: isOn) {
                Text(title).font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
            }
            .toggleStyle(.switch)
            .tint(StrandPalette.accent)
            HStack(spacing: NoopMetrics.space2) {
                Text(detail)
                    .font(StrandFont.caption)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isOn.wrappedValue {
                    DatePicker("", selection: time, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .accessibilityLabel(Text(title))
                }
            }
        }
    }

    private func minuteBinding(_ get: @escaping () -> Int, _ set: @escaping (Int) -> Void) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(from: DateComponents(hour: get() / 60, minute: get() % 60)) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                set((c.hour ?? 0) * 60 + (c.minute ?? 0))
            }
        )
    }
}
