package com.noop.ingest

/**
 * How many seconds each sleep interval adds to a night once shared time is counted once.
 *
 * Apple Health keeps every source's own copy of a night, so summing them made a night of two or three times
 * its length. Twin of the Swift `SleepSpanOverlap`.
 */
internal object SleepSpanOverlap {
    /** What claims shared time first. Stages say more than a bare "asleep", which only fills what they
     *  leave. Time in bed runs alongside sleep, so it is counted apart from both. */
    enum class Kind { STAGED, UNSTAGED, IN_BED }

    class Span(val start: Double, val end: Double, val kind: Kind)

    /** Seconds each span contributes, in the order given. Spans that share no time keep their full length. */
    fun seconds(spans: List<Span>): DoubleArray {
        val out = DoubleArray(spans.size)
        val staged = ArrayList<DoubleArray>()
        for (kind in Kind.entries) {
            val order = spans.indices.filter { spans[it].kind == kind && spans[it].end > spans[it].start }
                .sortedBy { spans[it].start }
            var reached = Double.NEGATIVE_INFINITY
            for (i in order) {
                val from = maxOf(spans[i].start, reached)
                val to = spans[i].end
                if (to <= from) continue
                reached = to
                var left = to - from
                if (kind == Kind.STAGED) {
                    val last = staged.lastOrNull()
                    if (last != null && last[1] >= from) last[1] = to else staged.add(doubleArrayOf(from, to))
                } else if (kind == Kind.UNSTAGED) {
                    for (s in staged) left -= maxOf(0.0, minOf(to, s[1]) - maxOf(from, s[0]))
                }
                out[i] = maxOf(0.0, left)
            }
        }
        return out
    }
}
