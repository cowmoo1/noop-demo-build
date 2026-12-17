import SwiftUI
import Combine
import StrandDesign
import WhoopProtocol
import StrandAnalytics

// MARK: - Live active calories (12.2.5)
//
// The Today calories tile read the day's STORED estimate, which only changes when an analysis
// pass runs, so with the app open and the strap streaming the number sat still. This adds a live
// top-up: while the strap streams heart rate, each reading is kept in memory and run through the
// same heart-rate energy model the stored number uses (`Calories.estimateDayEnergy`, active part
// only). The tile shows stored + live. When a refresh brings new stored data (`repo.refreshSeq`
// changes) the live part resets to 0, because the stored number now already contains those minutes.

@MainActor
final class LiveCaloriesTracker: ObservableObject {
    static let shared = LiveCaloriesTracker()

    /// Active kcal gathered from live heart rate since the last stored refresh. Published at most
    /// every `publishEveryS` seconds so the Today screen is not redrawn once per heartbeat.
    @Published private(set) var extraKcal: Double = 0
    @Published private(set) var lastUpdate: Date?

    private var samples: [HRSample] = []
    private var lastPublish = Date.distantPast
    private let publishEveryS: TimeInterval = 10
    private let maxSamples = 6 * 60 * 60   // 6 h at 1 Hz; older readings are dropped

    /// Feed one live reading. Readings under 30 or over 230 bpm are ignored as sensor noise.
    func add(bpm: Int, profile: ProfileStore, restingHR: Int?, now: Date = Date()) {
        guard bpm >= 30, bpm <= 230 else { return }
        let ts = Int(now.timeIntervalSince1970)
        if let last = samples.last, last.ts == ts { return }
        samples.append(HRSample(ts: ts, bpm: bpm))
        if samples.count > maxSamples { samples.removeFirst(samples.count - maxSamples) }
        guard now.timeIntervalSince(lastPublish) >= publishEveryS else { return }
        lastPublish = now
        let up = UserProfile(weightKg: profile.weightKg, heightCm: profile.heightCm,
                             age: Double(profile.age), sex: profile.sex)
        let e = Calories.estimateDayEnergy(samples, profile: up, hrmax: Double(profile.hrMax),
                                           restingHR: restingHR.map(Double.init))
        extraKcal = max(0, e.activeKcal)
        lastUpdate = now
    }

    /// Stored data now covers these readings: drop them so nothing is counted twice.
    func resetAfterStoredRefresh() {
        samples.removeAll(keepingCapacity: true)
        extraKcal = 0
        lastPublish = .distantPast
    }
}

/// Invisible view that watches the live heart rate and feeds the tracker. Kept separate so only
/// this tiny view redraws on every heartbeat, not the whole Today screen.
struct LiveCaloriesFeeder: View {
    @EnvironmentObject private var live: LiveState
    @EnvironmentObject private var profile: ProfileStore
    let restingHR: Int?
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChangeCompat(of: live.heartRate) { hr in
                guard live.connected, let hr, hr > 0 else { return }
                LiveCaloriesTracker.shared.add(bpm: hr, profile: profile, restingHR: restingHR)
            }
    }
}
