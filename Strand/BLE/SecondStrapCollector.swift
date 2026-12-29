import Combine
import CoreBluetooth
import Foundation
import WhoopProtocol
import WhoopStore
#if os(iOS)
import UIKit
#endif

/// When a second WHOOP is due for a visit. Pure, so it is unit-testable without a radio.
enum SecondStrapPolicy {
    /// How long after a completed collection before the same strap is visited again.
    static let interval: TimeInterval = 3 * 60 * 60
    /// How long after a visit that did not complete (or found nothing) before trying again.
    static let retry: TimeInterval = 30 * 60

    /// The strap to visit now, or nil. The one waiting longest since its last completed collection wins.
    static func due(ids: [String], now: Date,
                    collected: [String: Date], attempted: [String: Date]) -> String? {
        ids.filter { id in
            if let c = collected[id], now.timeIntervalSince(c) < interval { return false }
            if let a = attempted[id], now.timeIntervalSince(a) < retry { return false }
            return true
        }
        .sorted { a, b in
            let da = collected[a] ?? .distantPast, db = collected[b] ?? .distantPast
            return da == db ? a < b : da < db
        }
        .first
    }
}

/// What one strap last handed over, kept on the phone so it survives app restarts.
struct StrapLoadReceipt: Codable, Equatable {
    var at: Date
    var pieces: Int
    var newReadings: Int
    /// Newest strap timestamp ever stored from this strap (unix seconds).
    var through: Int?

    /// Chunks closer together than this belong to the same load.
    static let sameLoadGap: TimeInterval = 10 * 60

    /// The receipt after one more chunk.
    static func adding(to old: StrapLoadReceipt?, newReadings: Int, through: Int?, now: Date) -> StrapLoadReceipt {
        let same = old.map { now.timeIntervalSince($0.at) < sameLoadGap } ?? false
        return StrapLoadReceipt(at: now,
                                pieces: (same ? old?.pieces ?? 0 : 0) + 1,
                                newReadings: (same ? old?.newReadings ?? 0 : 0) + newReadings,
                                through: [old?.through, through].compactMap { $0 }.max())
    }

    var summary: String {
        let time = Date.FormatStyle().month().day().hour().minute()
        var text = "Last load \(at.formatted(time)): \(pieces) pieces, \(newReadings) new readings"
        if let through {
            text += ". Saved up to \(Date(timeIntervalSince1970: TimeInterval(through)).formatted(time))"
        }
        return text
    }

    /// Keyed by the device row the readings are filed under, not the Bluetooth id: two rows can end up
    /// pinned to one Bluetooth id, and then a per-Bluetooth receipt showed the same load on both.
    static func key(deviceId: String) -> String { "strapLoadReceipt.device.\(deviceId)" }

    static func load(deviceId: String, from defaults: UserDefaults = .standard) -> StrapLoadReceipt? {
        defaults.data(forKey: key(deviceId: deviceId)).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    func save(deviceId: String, to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key(deviceId: deviceId))
    }
}

/// Two paired straps pinned to the same Bluetooth id are really one strap: NOOP cannot visit the
/// "other" one (it is the one already connected) and its readings land under the main row.
enum StrapPinClash {
    static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return a.caseInsensitiveCompare(b) == .orderedSame
    }
}

/// Collects the stored history of every paired WHOOP that is NOT the active one.
///
/// NOOP drives one live strap at a time, so this takes turns: when the main strap is connected and idle,
/// it briefly disconnects, connects to the other strap, lets the normal offload run (stored under that
/// strap's own device id), and reconnects to the main strap. The registry's active device never changes,
/// so if the app is killed mid-visit the next launch goes straight back to the main strap.
@MainActor
final class SecondStrapCollector: ObservableObject {

    /// What the Devices screen shows. nil while nothing is happening.
    @Published private(set) var activity: String?
    /// Outcome of the last "Collect now" or visit, in plain words.
    @Published private(set) var message: String?
    @Published var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.enabledKey) }
    }

    private static let enabledKey = "secondStrap.enabled"
    private static let interruptedKey = "secondStrap.interruptedMainUUID"
    private static func collectedKey(_ id: String) -> String { "secondStrap.collected.\(id)" }
    private static func attemptedKey(_ id: String) -> String { "secondStrap.attempted.\(id)" }

    private let ble: BLEManager
    private let live: LiveState
    private let registry: DeviceRegistry
    private let isBusy: () -> Bool
    /// Runs after a visit that reached the strap, once the main strap has the link back.
    private let visited: () async -> Void
    private let finder = StrapFinder()
    private var visit: Task<Void, Never>?
    private var readySince: Date?
    private var cancellables: Set<AnyCancellable> = []

    init(ble: BLEManager, live: LiveState, registry: DeviceRegistry, isBusy: @escaping () -> Bool,
         visited: @escaping () async -> Void = {}) {
        self.visited = visited
        self.ble = ble
        self.live = live
        self.registry = registry
        self.isBusy = isBusy
        self.enabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    func start() {
        // A visit cut off by the app being killed leaves the "last strap" pointer on the second strap.
        if let main = UserDefaults.standard.string(forKey: Self.interruptedKey) {
            UserDefaults.standard.set(main, forKey: BLEManager.lastConnectedPeripheralKey)
            UserDefaults.standard.removeObject(forKey: Self.interruptedKey)
        }
        Timer.publish(every: 60, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.tick() }
            .store(in: &cancellables)
        // Timers stop while iOS has the app suspended, but the main strap's readings keep waking it.
        live.objectWillChange
            .throttle(for: .seconds(60), scheduler: DispatchQueue.main, latest: false)
            .sink { [weak self] _ in self?.tick() }
            .store(in: &cancellables)
    }

    /// Straps that get collected: paired WHOOPs, other than the active one, that NOOP can target.
    var others: [PairedDevice] {
        registry.devices.filter {
            $0.status != .archived && $0.id != registry.activeDeviceId
                && SourceCoordinator.isWhoop($0) && $0.peripheralId != nil
                && !StrapPinClash.same($0.peripheralId, mainStrap?.peripheralId)
        }
    }

    /// Paired straps pinned to the same Bluetooth id as the main strap. They cannot be collected.
    var clashing: [PairedDevice] {
        guard let main = mainStrap else { return [] }
        return registry.devices.filter {
            $0.status != .archived && $0.id != main.id && SourceCoordinator.isWhoop($0)
                && StrapPinClash.same($0.peripheralId, main.peripheralId)
        }
    }

    func lastCollected(_ id: String) -> Date? {
        UserDefaults.standard.object(forKey: Self.collectedKey(id)) as? Date
    }

    var mainStrap: PairedDevice? {
        registry.devices.first {
            $0.id == registry.activeDeviceId && SourceCoordinator.isWhoop($0) && $0.peripheralId != nil
        }
    }

    /// Why a visit cannot start right now, or nil when it can.
    private var blocker: String? {
        if visit != nil { return "Already collecting." }
        // Without the main strap's own id recorded, connecting another strap would be taken for it.
        if mainStrap == nil { return "Connect your main strap once first." }
        if !live.connected || !live.bonded { return "Your main strap needs to be connected." }
        if live.backfilling { return "Your main strap is still syncing. Try again shortly." }
        if ble.isPresentingStrapScan { return "Finish adding a device first." }
        if isBusy() { return "Not during a workout." }
        return nil
    }

    private func tick() {
        guard enabled, blocker == nil else { readySince = nil; return }
        let now = Date()
        // Wait until the main strap has been quiet for a moment, so a sync that is about to continue can.
        guard let since = readySince else { readySince = now; return }
        guard now.timeIntervalSince(since) >= 45 else { return }
        let defaults = UserDefaults.standard
        let ids = others.map(\.id)
        let collected = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            lastCollected(id).map { (id, $0) }
        })
        let attempted = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            (defaults.object(forKey: Self.attemptedKey(id)) as? Date).map { (id, $0) }
        })
        guard let id = SecondStrapPolicy.due(ids: ids, now: now,
                                             collected: collected, attempted: attempted),
              let strap = others.first(where: { $0.id == id }) else { return }
        begin(strap)
    }

    /// "Collect now": skips the schedule, not the safety checks.
    func collectNow() {
        if let blocker { message = blocker; return }
        guard let strap = others.min(by: {
            (lastCollected($0.id) ?? .distantPast) < (lastCollected($1.id) ?? .distantPast)
        }) else {
            message = "No other strap to collect from."
            return
        }
        begin(strap)
    }

    private func begin(_ strap: PairedDevice) {
        readySince = nil
        message = nil
        visit = Task { [weak self] in
            await self?.run(strap)
            self?.activity = nil
            self?.visit = nil
        }
    }

    private static func model(of device: PairedDevice) -> WhoopModel {
        // The seeded row can still say just "WHOOP"; then use the family NOOP last used.
        let label = device.model.uppercased()
        if label.contains("4.0") { return .whoop4 }
        if label.contains("5") || label.contains("MG") { return .whoop5mg }
        return .persisted
    }

    private func run(_ strap: PairedDevice) async {
        guard let uuidString = strap.peripheralId, let uuid = UUID(uuidString: uuidString) else { return }
        let name = strap.displayName
        UserDefaults.standard.set(Date(), forKey: Self.attemptedKey(strap.id))

        // Look for it BEFORE letting go of the main strap, so an out-of-range strap costs nothing.
        activity = "Looking for \(name)…"
        let found = await finder.find(uuid, service: Self.model(of: strap).scanService, timeout: 20)
        guard found else {
            message = "\(name) wasn't found nearby."
            note("not found nearby")
            return
        }
        // Things can change during the scan.
        guard let main = mainStrap, main.id != strap.id, let mainUUID = main.peripheralId,
              !StrapPinClash.same(mainUUID, uuidString),
              live.connected, !live.backfilling, !ble.isPresentingStrapScan, !isBusy() else { return }

        activity = "Collecting from \(name)…"
        UserDefaults.standard.set(mainUUID, forKey: Self.interruptedKey)
        defer { UserDefaults.standard.removeObject(forKey: Self.interruptedKey) }

        var connectedAt: Date?
        #if os(iOS)
        var background = UIBackgroundTaskIdentifier.invalid
        let endBackground = {
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            background = .invalid
        }
        background = UIApplication.shared.beginBackgroundTask(withName: "second-strap") { [weak self] in
            // Out of background time with nothing connected yet: nothing would wake us, so go back now.
            if connectedAt == nil {
                self?.ble.returnFromStrapVisitNow(peripheralId: mainUUID, deviceId: main.id,
                                                  model: Self.model(of: main))
            }
            endBackground()
        }
        defer { endBackground() }
        #endif

        let syncedBefore = live.lastSyncedAt
        guard await ble.beginStrapVisit(peripheralId: uuidString, deviceId: strap.id,
                                        model: Self.model(of: strap)) else { return }

        let started = Date()
        var sawSync = false
        var quietSince: Date?
        var completed = false
        // `visitingSecondStrap` goes false if the user switches or disconnects straps mid-visit.
        while ble.visitingSecondStrap {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let now = Date()
            if connectedAt == nil, live.connected,
               ble.connectedPeripheralUUID?.caseInsensitiveCompare(uuidString) == .orderedSame {
                connectedAt = now
            }
            if live.lastSyncedAt != syncedBefore { completed = true }
            if live.backfilling {
                sawSync = true
                quietSince = nil
            } else if sawSync {
                let since = quietSince ?? now
                quietSince = since
                if now.timeIntervalSince(since) >= 12 { break }   // allows an auto-continue to re-start
            }
            if connectedAt == nil, now.timeIntervalSince(started) > 45 { break }
            if let connectedAt, !sawSync, now.timeIntervalSince(connectedAt) > 90 { break }
            if now.timeIntervalSince(started) > 600 || ble.isPresentingStrapScan { break }
        }

        let interrupted = !ble.visitingSecondStrap
        // Still loading when time ran out: there is more on the strap, so come back soon.
        if live.backfilling { completed = false }
        await ble.endStrapVisit(peripheralId: mainUUID, deviceId: main.id, model: Self.model(of: main))
        // The visit's connect is not a connect of the active row, so nothing else stamps this strap as seen:
        // without this the Devices card kept the pairing-day "Last seen" while its history kept arriving.
        if connectedAt != nil {
            registry.touchLastSeen(strap.id)
            await visited()
        }

        if completed {
            UserDefaults.standard.set(Date(), forKey: Self.collectedKey(strap.id))
            message = "Collected from \(name)."
            note("collected")
        } else if interrupted {
            message = "Collection from \(name) was stopped."
            note("visit stopped early")
        } else if connectedAt == nil {
            message = "Couldn't connect to \(name)."
            note("found, but it did not connect")
        } else {
            message = "\(name) didn't finish. NOOP will try again."
            note("did not finish, will try again")
        }
    }

    /// How a visit went, in the strap log. The screen only holds the last one, and without the strap's name
    /// because logs get shared.
    private func note(_ outcome: String) {
        live.append(log: "[\(AppModel.logTimeFormatter.string(from: Date()))] Second strap: \(outcome)")
    }
}

/// Answers "is that strap advertising nearby?" on its own central, leaving the live link alone.
private final class StrapFinder: NSObject {
    private var central: CBCentralManager?
    private var target: UUID?
    private var service: CBUUID?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var generation = 0

    @MainActor
    func find(_ id: UUID, service: CBUUID, timeout: TimeInterval) async -> Bool {
        guard continuation == nil else { return false }
        target = id
        self.service = service
        generation += 1
        let mine = generation
        return await withCheckedContinuation { c in
            continuation = c
            if let central {
                scan(central)
            } else {
                central = CBCentralManager(delegate: self, queue: .main)   // scans once powered on
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, self.generation == mine else { return }
                self.finish(false)
            }
        }
    }

    private func scan(_ central: CBCentralManager) {
        guard central.state == .poweredOn, let service, continuation != nil else { return }
        central.scanForPeripherals(withServices: [service], options: nil)
    }

    private func finish(_ found: Bool) {
        guard let c = continuation else { return }
        continuation = nil
        if central?.state == .poweredOn { central?.stopScan() }
        c.resume(returning: found)
    }
}

extension StrapFinder: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        scan(central)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        if peripheral.identifier == target { finish(true) }
    }
}
