import Foundation
import SwiftUI
import WhoopStore
#if os(iOS)
import UIKit
#endif

/// Runs `CompactStorage` once, when asked, before anything opens the store.
///
/// Asked for in Settings and done at the next full start of NOOP, because the store file can only be replaced
/// while nothing holds it open. Only with NOOP on screen: iOS also starts the app in the background to talk to
/// the strap, where minutes of work would be cut off. Leaving NOOP partway stops it with the store unchanged.
@MainActor
final class StorageShrink: ObservableObject {
    static let shared = StorageShrink()

    enum Phase: Equatable {
        case idle
        case running(Double)
        case finished(before: Int64, after: Int64)
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published private(set) var requested = UserDefaults.standard.bool(forKey: StorageShrink.requestedKey)

    nonisolated static let requestedKey = "storage.shrinkRequested"
    nonisolated static let attemptsKey = "storage.shrinkAttempts"
    /// Below this the saving is not worth asking anyone to restart NOOP for.
    nonisolated static let worthwhileBytes: Int64 = 200_000_000
    nonisolated static let maxAttempts = 3

    func request() { setRequested(true) }
    func cancelRequest() { setRequested(false) }

    private func setRequested(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.requestedKey)
        UserDefaults.standard.removeObject(forKey: Self.attemptsKey)
        requested = on
    }

    /// Whether another attempt may start. Counted before the work, so an attempt that is killed still counts
    /// and a store that cannot be shrunk does not hold up every start.
    nonisolated static func claimAttempt(_ defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: requestedKey) else { return false }
        let made = defaults.integer(forKey: attemptsKey)
        guard made < maxAttempts else { return false }
        defaults.set(made + 1, forKey: attemptsKey)
        return true
    }

    #if os(iOS)
    /// Call once, before the first store open.
    func install() {
        WhoopStore.beforeFirstOpen = { path in StorageShrink.runIfRequested(at: path) }
    }

    /// Off the main thread, with every opener of the store waiting behind it. True when the file was replaced.
    nonisolated private static func runIfRequested(at path: String) -> Bool {
        guard UserDefaults.standard.bool(forKey: requestedKey), waitUntilOnScreen() else { return false }
        guard claimAttempt() else {
            onMainLater {
                shared.setRequested(false)
                shared.phase = .failed(String(localized: "NOOP was closed before it could finish, \(maxAttempts) times. Your data is unchanged. You can start again in Settings → Backup & restore."))
            }
            return false
        }

        let away = AwayFlag()
        let observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in away.set() }
        // Time to stop cleanly if NOOP is left partway.
        let grace = onMain { () -> UIBackgroundTaskIdentifier in
            shared.phase = .running(0)
            UIApplication.shared.isIdleTimerDisabled = true
            return UIApplication.shared.beginBackgroundTask(withName: "noop.shrink")
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            onMainLater {
                UIApplication.shared.isIdleTimerDisabled = false
                if grace != .invalid { UIApplication.shared.endBackgroundTask(grace) }
            }
        }

        var shown = 0.0
        do {
            let report = try CompactStorage.rebuild(at: path, keepGoing: { !away.isSet }) { done in
                guard done - shown >= 0.01 || done >= 1 else { return }
                shown = done
                onMainLater { if case .running = shared.phase { shared.phase = .running(done) } }
            }
            NSLog("StorageShrink: %lld -> %lld bytes, %d rows, %.1f s",
                  report.bytesBefore, report.bytesAfter, report.rows, report.seconds)
            onMainLater {
                shared.setRequested(false)
                shared.phase = .finished(before: report.bytesBefore, after: report.bytesAfter)
            }
            return true
        } catch {
            NSLog("StorageShrink: %@", "\(error)")
            onMainLater {
                if case CompactStorage.Failure.stopped = error {
                    // Still asked for: the next full start tries again.
                    shared.phase = .failed(String(localized: "NOOP left the screen before it finished, so it stopped. Your data is unchanged. Close NOOP fully and open it to try again."))
                } else {
                    shared.setRequested(false)
                    shared.phase = .failed(message(for: error))
                }
            }
            return false
        }
    }

    /// Never called on the main thread: the store's opener runs off it.
    nonisolated private static func onMain<T: Sendable>(_ body: @MainActor () -> T) -> T {
        DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }

    nonisolated private static func onMainLater(_ body: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }

    /// A normal launch is briefly inactive before it is on screen; a background one stays in the background.
    nonisolated private static func waitUntilOnScreen() -> Bool {
        for _ in 0..<50 {
            switch onMain({ UIApplication.shared.applicationState }) {
            case .active: return true
            case .background: return false
            default: Thread.sleep(forTimeInterval: 0.1)
            }
        }
        return false
    }
    #endif

    nonisolated static func message(for error: Error) -> String {
        if case CompactStorage.Failure.notEnoughSpace(let needed, let free) = error {
            let n = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
            let f = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            return String(localized: "It needs about \(n) free for a few minutes, and this device has \(f). Your data is unchanged.")
        }
        return String(localized: "It stopped, and your data is unchanged. \(error.localizedDescription)")
    }
}

/// Set on the main thread, read from the copying one.
private final class AwayFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var away = false
    func set() { lock.lock(); away = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return away }
}
