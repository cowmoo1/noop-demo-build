import Foundation

/// The large NOOP widget's layout choice (12.2.4), set in Settings › Widget and read by the widget.
///
/// Stored in the shared App Group next to `WidgetSnapshot`, so the extension sees the same choice the
/// app saved. Plain Foundation so it compiles into both the app and the widget extension.
public enum WidgetLayoutTemplate: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Charge · Effort · Rest rings, then two rows of four stats.
    case rings
    /// A 3 × 3 grid of tiles, each with a fill bar where the metric has a scale.
    case grid
    /// One hero metric as a big ring or number, then six tiles.
    case focus
    /// A row of four stats, a heart-rate or stress chart, and four more stats.
    case trend

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rings: return "Rings + stats"
        case .grid: return "Tile grid"
        case .focus: return "Focus"
        case .trend: return "Trend"
        }
    }

    public var blurb: String {
        switch self {
        case .rings: return "Charge, Effort and Rest rings with eight stats underneath."
        case .grid: return "Nine tiles in a 3 × 3 grid. Pick what goes in each one."
        case .focus: return "One big metric on top, six smaller ones below."
        case .trend: return "A heart-rate or stress chart between two rows of stats."
        }
    }

    public var icon: String {
        switch self {
        case .rings: return "circle.circle"
        case .grid: return "square.grid.3x3"
        case .focus: return "target"
        case .trend: return "waveform.path.ecg.rectangle"
        }
    }

    /// Names for each slot, in the order the widget draws them.
    public var slotNames: [String] {
        switch self {
        case .rings, .trend: return (1...8).map { $0 <= 4 ? "Top row \($0)" : "Bottom row \($0 - 4)" }
        case .grid: return (1...9).map { "Tile \($0)" }
        case .focus: return ["Big metric"] + (1...6).map { "Tile \($0)" }
        }
    }

    public var defaultSlots: [WidgetMetric] {
        switch self {
        case .rings:
            return [.hrv, .restingHr, .heartRate, .battery, .stress, .hrRange, .stressAvg, .updated]
        case .grid:
            return [.charge, .effort, .rest, .hrv, .restingHr, .heartRate, .stress, .battery, .updated]
        case .focus:
            return [.charge, .effort, .rest, .hrv, .restingHr, .heartRate, .battery]
        case .trend:
            return [.charge, .effort, .rest, .hrv, .restingHr, .heartRate, .stress, .battery]
        }
    }
}

/// One piece of data a widget slot can show. `.none` leaves the slot empty.
public enum WidgetMetric: String, CaseIterable, Codable, Sendable, Identifiable {
    case charge, effort, rest, hrv, restingHr, heartRate, battery, stress, stressAvg, hrRange, updated, none

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .charge: return "Charge"
        case .effort: return "Effort"
        case .rest: return "Rest"
        case .hrv: return "HRV"
        case .restingHr: return "Rest HR"
        case .heartRate: return "Heart rate"
        case .battery: return "Battery"
        case .stress: return "Stress now"
        case .stressAvg: return "Stress today"
        case .hrRange: return "HR range"
        case .updated: return "Updated"
        case .none: return "Empty"
        }
    }

    /// Short caption for a tight tile.
    public var shortTitle: String {
        switch self {
        case .heartRate: return "HR"
        case .stress: return "Stress"
        case .stressAvg: return "Stress avg"
        default: return title
        }
    }

    public var icon: String {
        switch self {
        case .charge: return "figure.mind.and.body"
        case .effort: return "figure.strengthtraining.traditional"
        case .rest: return "moon.fill"
        case .hrv: return "waveform.path.ecg"
        case .restingHr: return "heart"
        case .heartRate: return "heart.fill"
        case .battery: return "battery.50"
        case .stress, .stressAvg: return "brain.head.profile"
        case .hrRange: return "arrow.up.arrow.down"
        case .updated: return "clock"
        case .none: return "minus"
        }
    }

    /// What the widget prints for this metric: the value, its unit, and a 0…1 fill where the metric
    /// has a fixed scale (scores, battery, stress). `value == nil` means no data yet ("–").
    public struct Reading: Equatable, Sendable {
        public let value: String?
        public let unit: String?
        public let fraction: Double?
    }

    public func reading(_ snap: WidgetSnapshot, now: Date = Date()) -> Reading {
        switch self {
        case .charge:
            return Reading(value: snap.recovery.map(String.init), unit: "%",
                           fraction: snap.recovery.map { Double($0) / 100 })
        case .effort:
            return Reading(value: snap.effortDisplay ?? snap.effort.map(String.init), unit: nil,
                           fraction: snap.effort.map { Double($0) / 100 })
        case .rest:
            return Reading(value: snap.rest.map(String.init), unit: "%",
                           fraction: snap.rest.map { Double($0) / 100 })
        case .hrv:
            return Reading(value: snap.hrv.map(String.init), unit: "ms", fraction: nil)
        case .restingHr:
            return Reading(value: snap.restingHr.map(String.init), unit: "bpm", fraction: nil)
        case .heartRate:
            return Reading(value: snap.bpm.map(String.init), unit: "bpm", fraction: nil)
        case .battery:
            return Reading(value: snap.batteryPct.map(String.init), unit: "%",
                           fraction: snap.batteryPct.map { Double($0) / 100 })
        case .stress:
            let latest = snap.stressCurve(now: now).last(where: { $0.level != nil })?.level
            return Reading(value: latest.map(StressTrace.formatLevel), unit: "/ 3",
                           fraction: latest.map { $0 / StressTrace.domainMax })
        case .stressAvg:
            let mean = StressTrace.stats(snap.stressCurve(now: now))?.mean
            return Reading(value: mean.map(StressTrace.formatLevel), unit: "/ 3",
                           fraction: mean.map { $0 / StressTrace.domainMax })
        case .hrRange:
            let stats = HrTrace.stats(snap.hrSeries ?? [])
            return Reading(value: stats.map { "\($0.min)–\($0.max)" }, unit: "bpm", fraction: nil)
        case .updated:
            let minutes = max(0, Int(now.timeIntervalSince(snap.updated) / 60))
            let text: String
            if minutes < 1 { text = "now" }
            else if minutes < 60 { text = "\(minutes)m" }
            else if minutes < 48 * 60 { text = "\(minutes / 60)h" }
            else { text = "\(minutes / 1440)d" }
            return Reading(value: text, unit: minutes < 1 ? nil : "ago", fraction: nil)
        case .none:
            return Reading(value: nil, unit: nil, fraction: nil)
        }
    }
}

/// What the Trend layout's chart draws.
public enum WidgetChartSource: String, CaseIterable, Codable, Sendable, Identifiable {
    case heartRate, stress
    public var id: String { rawValue }
    public var title: String { self == .heartRate ? "Heart rate (last 3 h)" : "Stress (today)" }
}

/// The saved choice: which template, which metric in each slot of each template, and the chart.
/// Each template keeps its own slots, so switching layouts back and forth never loses a setup.
public struct WidgetLayoutConfig: Equatable, Sendable {
    public var template: WidgetLayoutTemplate
    public var slots: [WidgetLayoutTemplate: [WidgetMetric]]
    public var chart: WidgetChartSource

    public static let widgetKind = "NOOPWidget"
    static let templateKey = "widget.layout"
    static let chartKey = "widget.chart"
    static func slotsKey(_ t: WidgetLayoutTemplate) -> String { "widget.slots.\(t.rawValue)" }

    public static var standard: WidgetLayoutConfig {
        WidgetLayoutConfig(template: .rings,
                           slots: Dictionary(uniqueKeysWithValues: WidgetLayoutTemplate.allCases.map { ($0, $0.defaultSlots) }),
                           chart: .heartRate)
    }

    /// Slots for a template, always exactly `slotNames.count` long (padded with that template's defaults
    /// if an older save was shorter, trimmed if longer).
    public func metrics(for t: WidgetLayoutTemplate) -> [WidgetMetric] {
        let saved = slots[t] ?? []
        let defaults = t.defaultSlots
        return (0..<defaults.count).map { $0 < saved.count ? saved[$0] : defaults[$0] }
    }

    public mutating func set(_ metric: WidgetMetric, slot: Int, in t: WidgetLayoutTemplate) {
        var current = metrics(for: t)
        guard current.indices.contains(slot) else { return }
        current[slot] = metric
        slots[t] = current
    }

    public mutating func reset(_ t: WidgetLayoutTemplate) { slots[t] = t.defaultSlots }

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: WidgetSnapshot.suiteName) ?? .standard
    }

    public static func load() -> WidgetLayoutConfig {
        let d = defaults
        var config = standard
        if let raw = d.string(forKey: templateKey), let t = WidgetLayoutTemplate(rawValue: raw) {
            config.template = t
        }
        if let raw = d.string(forKey: chartKey), let c = WidgetChartSource(rawValue: raw) {
            config.chart = c
        }
        for t in WidgetLayoutTemplate.allCases {
            if let raws = d.stringArray(forKey: slotsKey(t)) {
                config.slots[t] = raws.map { WidgetMetric(rawValue: $0) ?? .none }
            }
        }
        return config
    }

    public func save() {
        let d = Self.defaults
        d.set(template.rawValue, forKey: Self.templateKey)
        d.set(chart.rawValue, forKey: Self.chartKey)
        for t in WidgetLayoutTemplate.allCases {
            d.set(metrics(for: t).map(\.rawValue), forKey: Self.slotsKey(t))
        }
    }
}
