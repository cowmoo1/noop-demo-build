import Foundation
import StrandDesign
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// What the backup that is running right now is doing, for whichever screen is showing it.
///
/// One backup at a time: the daily catch-up and a tap on "Back up now" used to be able to run together,
/// each copying a multi-gigabyte database, and neither said how far along it was.
@MainActor
final class BackupProgress: ObservableObject {
    static let shared = BackupProgress()

    enum Stage: Equatable {
        case preparing, copying, compressing, saving

        var label: String {
            switch self {
            case .preparing: return String(localized: "Getting ready")
            case .copying: return String(localized: "Copying your data")
            case .compressing: return String(localized: "Compressing and checking")
            case .saving: return String(localized: "Saving the file")
            }
        }

        /// This stage's slice of the whole bar.
        var span: ClosedRange<Double> {
            switch self {
            case .preparing: return 0...0.02
            case .copying: return 0.02...0.17
            case .compressing: return 0.17...0.92
            case .saving: return 0.92...1
            }
        }
    }

    struct State: Equatable {
        var stage: Stage
        /// Whole-backup fraction, 0...1. Never moves backwards within one backup.
        var fraction: Double
    }

    /// nil when no backup is running.
    @Published private(set) var state: State?

    var isRunning: Bool { state != nil }

    /// Claim the single backup slot. False when another backup already holds it.
    func begin() -> Bool {
        guard state == nil else { return false }
        state = State(stage: .preparing, fraction: 0)
        ScreenIdle.hold(.backup, true)
        #if os(iOS)
        // Asks iOS for time to finish if the person switches apps part-way. It is a request, not a promise.
        background = UIApplication.shared.beginBackgroundTask(withName: "noop.backup") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
        #endif
        return true
    }

    func end() {
        state = nil
        ScreenIdle.hold(.backup, false)
        #if os(iOS)
        endBackgroundTask()
        #endif
    }

    func update(_ stage: Stage, _ within: Double) {
        guard let current = state else { return }
        state = Self.advance(current, to: stage, within: within)
    }

    /// Pure: fold a stage-local fraction into the whole bar, never backwards.
    nonisolated static func advance(_ current: State, to stage: Stage, within: Double) -> State {
        let span = stage.span
        let local = min(max(within.isFinite ? within : 0, 0), 1)
        let whole = span.lowerBound + (span.upperBound - span.lowerBound) * local
        return State(stage: stage, fraction: max(current.fraction, whole))
    }

    /// A reporter a background writer can call as often as it likes: only whole-percent steps reach the UI.
    nonisolated static func reporter() -> @Sendable (Stage, Double) -> Void {
        let gate = Gate()
        return { stage, within in
            guard gate.shouldPass(stage, within) else { return }
            Task { @MainActor in BackupProgress.shared.update(stage, within) }
        }
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var stage: Stage?
        private var percent = -1

        func shouldPass(_ stage: Stage, _ within: Double) -> Bool {
            lock.lock(); defer { lock.unlock() }
            let p = Int((min(max(within, 0), 1) * 100).rounded(.down))
            if stage == self.stage, p == percent { return false }
            self.stage = stage
            percent = p
            return true
        }
    }

    #if os(iOS)
    private var background: UIBackgroundTaskIdentifier = .invalid

    private func endBackgroundTask() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }
    #endif
}

/// The running backup's bar, percentage and stage. Draws nothing when no backup is running, unless
/// `otherWork` says the screen is busy with something that has no percentage, which gets a spinner.
struct BackupProgressRow: View {
    var otherWork = false
    @ObservedObject private var progress = BackupProgress.shared

    var body: some View {
        if let state = progress.state {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(state.stage.label)
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    Spacer(minLength: 8)
                    Text(verbatim: "\(Int((state.fraction * 100).rounded(.down)))%")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textPrimary)
                        .monospacedDigit()
                }
                ProgressView(value: state.fraction)
                    .tint(StrandPalette.accent)
                Text("Keep NOOP open until this finishes.")
                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Backup in progress"))
            .accessibilityValue(Text(verbatim: "\(state.stage.label), \(Int(state.fraction * 100))%"))
        } else if otherWork {
            HStack(spacing: NoopMetrics.space2) {
                ProgressView().controlSize(.small)
                Text("Working…")
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textSecondary)
            }
        }
    }
}
