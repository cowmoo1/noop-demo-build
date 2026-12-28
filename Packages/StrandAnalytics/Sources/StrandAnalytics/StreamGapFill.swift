import Foundation

/// Joins several straps' copies of one signal into one timeline without counting anything twice.
public enum StreamGapFill {
    /// Beats are filled in whole HRV windows only. Two straps' beats side by side inside one window would put
    /// a false step between them, and HRV is made of exactly those steps.
    public static let beatBucketSeconds = 300

    /// The first list is kept whole. Each later list only contributes samples in time buckets that no
    /// earlier list covers. Inputs are not modified; the result is time-ordered.
    public static func fill<T>(_ lists: [[T]], bucketSeconds: Int = 60, ts: (T) -> Int) -> [T] {
        guard let first = lists.first else { return [] }
        var covered = Set(first.map { ts($0) / bucketSeconds })
        var out = first
        for list in lists.dropFirst() {
            let extra = list.filter { !covered.contains(ts($0) / bucketSeconds) }
            if extra.isEmpty { continue }
            covered.formUnion(extra.map { ts($0) / bucketSeconds })
            out.append(contentsOf: extra)
        }
        if out.count == first.count { return first }
        // Stable: several beats share a second, and their order is what HRV is measured from.
        return out.enumerated().sorted {
            let a = ts($0.element), b = ts($1.element)
            return a != b ? a < b : $0.offset < $1.offset
        }.map(\.element)
    }
}
