import SwiftUI
import StrandDesign

// MARK: - Coach connections (12.2.6)
//
// One card per app the Coach can be connected to. More › Coach (`CoachSettingsView`) lists all of them;
// the training calendar (`CoachScheduleView`) reuses the calendar ones, so a switch means the same thing
// and shows the same state in both places.

/// Google Calendar: sign in, then the plan is kept up to date in a "NOOP Training" calendar.
struct CoachGoogleCalendarCard: View {
    @ObservedObject private var plan = WorkoutPlanStore.shared
    @ObservedObject private var google = GoogleCalendarSync.shared
    @AppStorage(GoogleCalendarSync.shareBusyKey) private var shareBusyTimes = false
    @AppStorage(GoogleCalendarSync.clientIdKey) private var pastedClientID = ""

    private var googleSwitch: Binding<Bool> {
        Binding(
            get: { google.enabled },
            set: { on in
                Task {
                    if on { await google.turnOn(plan: plan) } else { await google.turnOff() }
                }
            })
    }

    var body: some View {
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
                .disabled(google.busy)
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
                    // 12.2.7: signing in is just the switch above. The client ID is a one-time
                    // developer step, so it lives behind a closed disclosure instead of in the way.
                    DisclosureGroup("This build isn't set up for Google yet") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Paste the Google client ID for this app once (an iOS client from Google Cloud with the Calendar API turned on). After that, the switch above is all you need.")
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
                        .padding(.top, 4)
                    }
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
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
        .onAppear { google.startWatching(plan) }
    }
}

#if os(iOS)
/// Apple Calendar: the plan is kept up to date in a "NOOP" calendar on the iPhone (iCloud or any other
/// account the Calendar app holds), through EventKit.
struct CoachAppleCalendarCard: View {
    @ObservedObject private var plan = WorkoutPlanStore.shared
    @ObservedObject private var apple = NoopCalendarSync.shared
    @AppStorage(NoopCalendarSync.shareBusyKey) private var shareBusyTimes = false

    private var isOn: Bool { apple.enabled && apple.authorized }

    private var syncSwitch: Binding<Bool> {
        Binding(
            get: { isOn },
            set: { on in
                if on { Task { await apple.turnOn(plan: plan) } } else { apple.turnOff() }
            })
    }

    private var subtitle: String {
        if isOn, let cal = apple.noopCalendar {
            return "On · \(cal.source.title). Your plan updates live in the \"NOOP\" calendar."
        }
        if isOn { return "Almost there: pick where to keep the \"NOOP\" calendar." }
        return "Coach's plan goes into a \"NOOP\" calendar in the iPhone's Calendar app."
    }

    var body: some View {
        StrandCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: syncSwitch) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sync with Apple Calendar")
                            .font(StrandFont.headline)
                            .foregroundStyle(StrandPalette.textPrimary)
                        Text(subtitle)
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(StrandPalette.accent)
                .accessibilityLabel("Sync with Apple Calendar")

                if isOn {
                    if apple.noopCalendar == nil { accountPicker } else { linkedControls }
                }
                if let msg = apple.lastMessage {
                    Text(msg)
                        .font(StrandFont.captionNumber)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear {
            apple.refreshStatus()
            apple.startWatching(plan)
        }
    }

    @ViewBuilder private var accountPicker: some View {
        ForEach(apple.writableSources, id: \.sourceIdentifier) { source in
            Button {
                if apple.ensureCalendar(in: source) != nil {
                    apple.sync(plan, today: Repository.dayString(Date()))
                }
            } label: {
                Label(source.title, systemImage: "calendar").font(StrandFont.subhead)
            }
            .buttonStyle(.plain)
            .foregroundStyle(StrandPalette.accent)
        }
        if apple.writableSources.isEmpty {
            Text("No calendar accounts found on this iPhone.")
                .font(StrandFont.footnote)
                .foregroundStyle(StrandPalette.textTertiary)
        }
    }

    @ViewBuilder private var linkedControls: some View {
        Toggle(isOn: $shareBusyTimes) {
            Text("Let Coach see when I'm busy (times only, never event names)")
                .font(StrandFont.footnote)
                .foregroundStyle(StrandPalette.textSecondary)
        }
        .tint(StrandPalette.accent)
        HStack {
            Button {
                apple.sync(plan, today: Repository.dayString(Date()))
            } label: {
                Label("Sync now", systemImage: "arrow.triangle.2.circlepath").font(StrandFont.captionNumber)
            }
            .buttonStyle(.plain)
            .foregroundStyle(StrandPalette.textSecondary)
            Spacer()
            if let t = apple.lastSynced {
                Text("Synced \(t, style: .time)")
                    .font(StrandFont.captionNumber)
                    .foregroundStyle(StrandPalette.textTertiary)
            }
        }
    }
}
#endif

/// Apple Health: lets the Coach read a 30-day summary of the Apple Health numbers NOOP already holds.
/// On iPhone, turning it on also asks for Health access when this install is able to have it.
struct CoachAppleHealthCard: View {
    @EnvironmentObject private var coach: AICoachEngine
    @AppStorage(AICoachEngine.appleHealthKey) private var shareHealth = false
    #if os(iOS)
    @EnvironmentObject private var health: HealthKitBridge
    @EnvironmentObject private var model: AppModel
    #endif

    private var shareSwitch: Binding<Bool> {
        Binding(
            get: { shareHealth },
            set: { on in
                shareHealth = on
                #if os(iOS)
                if on && (health.auth == .unknown || health.auth == .denied) {
                    Task {
                        await health.requestAuthorization()
                        guard health.auth == .authorized else { return }
                        await HealthSyncRefreshCoordinator.run(
                            sync: { await health.sync() },
                            refresh: { await model.refreshAfterAppleHealthSync(authorized: true) })
                    }
                }
                #endif
            })
    }

    private var status: String? {
        if shareHealth && !coach.dataConsent {
            return "Nothing is shared yet: turn on \"Let the coach use my data\" too."
        }
        #if os(iOS)
        switch health.auth {
        case .authorized:
            return health.syncing ? "Apple Health is connected. Syncing…" : "Apple Health is connected."
        case .entitlementMissing:
            return "This install isn't allowed to read Apple Health directly. Coach uses what you import instead: a Health export in More → Data Sources."
        case .unavailable:
            return "Apple Health isn't available on this device."
        case .denied:
            return "Health access is off. Turn it on in the Health app under your profile → Apps → NOOP."
        case .unknown:
            return nil
        }
        #else
        return nil
        #endif
    }

    var body: some View {
        StrandCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: shareSwitch) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Share Apple Health with Coach")
                            .font(StrandFont.headline)
                            .foregroundStyle(StrandPalette.textPrimary)
                        Text("Coach sees a 30-day summary: steps, energy, heart rate, HRV, sleep, VO2 max, weight and body fat. Averages and the latest day only.")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(StrandPalette.accent)
                .accessibilityLabel("Share Apple Health with Coach")
                if let status {
                    Text(status)
                        .font(StrandFont.captionNumber)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
