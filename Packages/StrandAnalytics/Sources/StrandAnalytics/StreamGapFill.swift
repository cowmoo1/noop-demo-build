import Foundation

/// Joins several straps' copies of one signal into one timeline without counting anything twice.
public enum StreamGapFill {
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
        return out.count == first.count ? first : out.sorted { ts($0) < ts($1) }
    }
}
