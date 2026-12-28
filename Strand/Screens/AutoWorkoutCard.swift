import SwiftUI
import StrandDesign
import StrandAnalytics

// MARK: - Auto-detected workout prompt (Today screen)
//
// A single, dismissible Today card that appears ONLY when the "Auto-detect workouts"
// toggle is on (the default) and `Repository.autoDetectCandidate()` finds a recent sustained-elevated HR
// window that isn't already saved and wasn't previously dismissed.
//
// It only ever SUGGESTS: tapping Save creates a manual-style "Workout" for the window (via the
// same manual-save path the edit sheet uses); the X dismisses it durably so it never re-prompts.
// Nothing is created automatically. Design-Reset compliant — a flat NoopCard using NoopMetrics /
// StrandPalette / StrandFont, no gold, matching the other Today cards.

struct AutoWorkoutCard: View {

    @EnvironmentObject var repo: Repository

    /// Whether the toggle is on. Read here too so the card disappears the instant it's switched off.
    @AppStorage(PuffinExperiment.autoDetectWorkoutsKey) private var autoDetectEnabled = true

    /// The current suggestion, loaded in `.task`. nil → nothing to show.
    @State private var candidate: DetectedWorkout?
    /// Hide immediately on Save/X without waiting for the next reload (avoids a flash of the old card).
    @State private var handledThisSession = false
    /// Guards the Save button while the write is in flight.
    @State private var saving = false
    /// Today's longest stretch without heart rate, shown when there is no suggestion to show.
    @State private var missing: MissingHeartRate?
    /// Bumped to look again. Only `request` does that, so a scan is never cancelled by a change that the
    /// gate then declines to look at.
    @State private var rescan = 0
    @State private var gate = AutoWorkoutScanGate()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        AlwaysMounted {
            if autoDetectEnabled, !handledThisSession, let w = candidate {
                card(for: w)
            } else if autoDetectEnabled, let missing {
                Text(missingText(missing))
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // Re-scan when a daily figure changes, a history sync ends, the app comes back, or the toggle flips,
        // as often as `AutoWorkoutScanGate` allows. refreshSeq alone is not enough: new heart rate need not
        // change a daily figure, and a session seen within ten minutes of ending is held back, so something
        // has to look again later.
        .task(id: AutoWorkoutLoadKey(rescan: rescan, enabled: autoDetectEnabled)) {
            // The first run, and a flipped switch, arrive here without a request.
            if rescan == 0, !gate.shouldScan(.opened, onScreen: scenePhase != .background) { return }
            await reload()
        }
        .onChangeCompat(of: repo.refreshSeq) { _ in request(.newData) }
        .onReceive(repo.historySyncEnded) { request(.newData) }
        .onChangeCompat(of: scenePhase) { phase in if phase == .active { request(.returned) } }
    }

    private func request(_ reason: AutoWorkoutScanGate.Reason) {
        if gate.shouldScan(reason, onScreen: scenePhase != .background || reason == .returned) { rescan += 1 }
    }

    @ViewBuilder
    private func card(for w: DetectedWorkout) -> some View {
        NoopCard(tint: StrandPalette.accent) {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                HStack(spacing: NoopMetrics.space2) {
                    Image(systemName: "figure.run")
                        .font(.system(size: 18))
                        .foregroundStyle(StrandPalette.accent)
                        .accessibilityHidden(true)
                    Text("Looks like a workout")
                        .font(StrandFont.headline)
                        .foregroundStyle(StrandPalette.textPrimary)
                    Spacer()
                    Button {
                        dismiss(w)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(StrandPalette.textTertiary)
                            .padding(NoopMetrics.space1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss this workout suggestion")
                }

                Text(promptText(w))
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: NoopMetrics.space3) {
                    Button {
                        save(w)
                    } label: {
                        Label("Save it", systemImage: "checkmark")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(StrandPalette.accent)
                    .disabled(saving)

                    Button("Not a workout") { dismiss(w) }
                        .buttonStyle(.bordered)
                        .disabled(saving)
                    Spacer()
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// "Looks like a workout [yesterday ]around 14:05–14:32 (avg HR 148, 27 min). Save it?"
    /// Three whole-phrase variants (today / yesterday / dated, #719) so translators see complete
    /// sentences rather than a stitched day-label fragment.
    private func promptText(_ w: DetectedWorkout) -> String {
        let startDate = Date(timeIntervalSince1970: TimeInterval(w.startSec))
        let start = Self.timeFmt.string(from: startDate)
        let end = Self.timeFmt.string(from: Date(timeIntervalSince1970: TimeInterval(w.endSec)))
        let cal = Calendar.current
        if cal.isDateInToday(startDate) {
            return String(localized: "Looks like a workout around \(start)-\(end) (avg HR \(w.avgBpm), \(w.durationMin) min). Save it?")
        }
        if cal.isDateInYesterday(startDate) {
            return String(localized: "Looks like a workout yesterday around \(start)-\(end) (avg HR \(w.avgBpm), \(w.durationMin) min). Save it?")
        }
        return String(localized: "Looks like a workout on \(Self.dateFmt.string(from: startDate)) around \(start)-\(end) (avg HR \(w.avgBpm), \(w.durationMin) min). Save it?")
    }

    private func missingText(_ gap: MissingHeartRate) -> String {
        let start = Self.timeFmt.string(from: Date(timeIntervalSince1970: TimeInterval(gap.start)))
        let end = Self.timeFmt.string(from: Date(timeIntervalSince1970: TimeInterval(gap.end)))
        return String(localized: "No heart rate for \(start)-\(end) today, so NOOP can't spot a workout then. It checks again after each strap sync.")
    }

    private func reload() async {
        guard autoDetectEnabled else { candidate = nil; missing = nil; return }
        let next = await repo.autoDetectCandidate()
        let gap = await repo.missingHeartRateToday()
        // A newer scan has replaced this one: its answer is the one to show.
        guard !Task.isCancelled else { return }
        missing = gap.map { MissingHeartRate(start: $0.start, end: $0.end) }
        // A fresh scan resets the session guard so a NEW window can surface after one is handled.
        if next != candidate { handledThisSession = false }
        candidate = next
    }

    private func save(_ w: DetectedWorkout) {
        saving = true
        handledThisSession = true
        Task {
            _ = await repo.saveDetectedWorkout(w)
            await repo.refresh()   // surfaces the new workout + drops it from re-suggestion
            saving = false
            request(.acted)   // another session may be waiting behind this one
        }
    }

    private func dismiss(_ w: DetectedWorkout) {
        repo.dismissDetectedSuggestion(w)
        handledThisSession = true
        candidate = nil
        request(.acted)
    }

    /// HH:mm in the user's locale/timezone.
    /// #1821: routed through AppClock so the Clock format setting reaches this label. Was a `static
    /// let`, which would have frozen the reader's choice at first use until the app relaunched.
    private static var timeFmt: DateFormatter { AppClock.hourMinuteFormatter() }

    /// Localized medium date ("Jun 23, 2026") for a bout older than yesterday.
    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLanguage.activeLocale
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()
}

/// Holds content that may be nothing at all, while staying a real view itself.
///
/// A `Group` passes its modifiers on to its children. A card that starts out empty has none, so a `.task`
/// hung on that `Group` has nothing to run on, and the load that would fill the card never happens. The
/// zero-height anchor here is always present, so the modifiers always have a view.
struct AlwaysMounted<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0).accessibilityHidden(true)
            content
        }
    }
}

private struct MissingHeartRate: Equatable {
    let start: Int
    let end: Int
}

/// Reload key: a scan the gate let through (rescan), or a toggle flip.
private struct AutoWorkoutLoadKey: Equatable {
    let rescan: Int
    let enabled: Bool
}
