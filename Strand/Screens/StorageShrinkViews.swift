#if os(iOS)
import SwiftUI
import StrandDesign
import WhoopStore

/// Settings → Backup & restore: offers to shrink a large database, and says what to do once asked.
/// Shows nothing for a small store or one that is already compact.
struct StorageShrinkRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var shrink = StorageShrink.shared
    /// Screenshot harness only.
    var demoBytes: Int64?

    @State private var bytes: Int64?
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space3) {
            if let bytes {
                let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                Text("Shrink database")
                    .font(StrandFont.headline)
                    .foregroundStyle(StrandPalette.textPrimary)
                if shrink.requested {
                    Text("Ready. Swipe NOOP away in the app switcher, open it again and leave it on screen until it says it's done.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Don't shrink") { shrink.cancelRequest() }
                        .buttonStyle(NoopButtonStyle(.secondary, fullWidth: true))
                } else {
                    Text("NOOP's database is \(size). Storing the same readings more tightly makes it about 40% smaller. Nothing is deleted.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Shrink database…") { confirming = true }
                        .buttonStyle(NoopButtonStyle(.secondary, fullWidth: true))
                }
            }
        }
        .task {
            if let demoBytes { bytes = demoBytes; return }
            guard let store = await model.repo.storeHandle(), (try? await store.canShrink()) == true,
                  let size = await store.databaseFileSizeBytes(), size >= StorageShrink.worthwhileBytes else { return }
            bytes = size
        }
        .confirmationDialog("Shrink the database?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Shrink next time NOOP opens") { shrink.request() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Make a backup first. NOOP builds a smaller copy, checks every reading against the original, and only then replaces it. It takes a few minutes and can't sync your strap meanwhile. The strap keeps its own history and catches up after.")
        }
    }
}

/// Covers NOOP while the store is being rewritten.
struct StorageShrinkProgressView: View {
    let done: Double

    var body: some View {
        VStack(spacing: NoopMetrics.space4) {
            Text("Shrinking the database")
                .font(StrandFont.title2)
                .foregroundStyle(StrandPalette.textPrimary)
            ProgressView(value: min(max(done, 0), 1))
                .tint(StrandPalette.accent)
            Text("Keep NOOP open and on screen. Your readings stay safe if you leave: it stops, and nothing changes.")
                .font(StrandFont.subhead)
                .foregroundStyle(StrandPalette.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(NoopMetrics.screenPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(StrandPalette.surfaceBase.ignoresSafeArea())
        .accessibilityElement(children: .combine)
    }
}

/// The words for how it ended.
enum StorageShrinkResult {
    static func isResult(_ phase: StorageShrink.Phase) -> Bool {
        switch phase {
        case .finished, .failed: return true
        case .idle, .running: return false
        }
    }

    static func title(_ phase: StorageShrink.Phase) -> String {
        if case .finished = phase { return String(localized: "Database shrunk") }
        return String(localized: "Database not shrunk")
    }

    static func message(_ phase: StorageShrink.Phase) -> String {
        switch phase {
        case .finished(let before, let after):
            let b = ByteCountFormatter.string(fromByteCount: before, countStyle: .file)
            let a = ByteCountFormatter.string(fromByteCount: after, countStyle: .file)
            return String(localized: "It went from \(b) to \(a). Every reading was checked against the original.")
        case .failed(let why): return why
        case .idle, .running: return ""
        }
    }
}
#endif
