import Foundation

/// Keeps a re-score from printing a night's log lines again when nothing in them changed.
///
/// Every pass describes all 21 nights. A strap that syncs every few minutes repeated the same nights all day:
/// 22% of one phone's log, which only holds about six hours, so the lines worth reading rolled off.
/// Each line prints again once a day, so an export never lacks a night.
struct DayLogMemo {
    private var day = ""
    private var printed = Set<String>()
    private(set) var held = 0

    /// Whether to print `line`, which is remembered if so.
    mutating func shouldPrint(_ line: String, today: String) -> Bool {
        if today != day { day = today; printed.removeAll(keepingCapacity: true) }
        if printed.insert(line).inserted { return true }
        held += 1
        return false
    }

    /// How many lines were held back since the last call.
    mutating func takeHeld() -> Int {
        defer { held = 0 }
        return held
    }
}
