package com.noop.analytics

import com.noop.data.HrSample
import kotlin.math.roundToInt

/**
 * The rule behind the Today "Looks like a workout" card. Twin of Swift
 * `AutoWorkoutDetector+Sessions.swift`: same constants, same steps, same outputs.
 *
 * The original rule ([AutoWorkoutDetector.detect]) called resting + 30 bpm "working", which for a fit wearer
 * sits below an ordinary day on their feet, and it threw away any window touching a logged session. This one
 * puts its gates on heart-rate reserve, works on one-minute averages, and cuts logged time out of the signal.
 *
 * Pure: no I/O, no clock. All times are unix SECONDS. NOT medical advice.
 */
object AutoWorkoutSessions {
    /** A minute belongs to a session while its average is at least this share of heart-rate reserve. */
    const val sessionReserve: Double = 0.45
    /** A minute is CORE exercise at this share of reserve. Sessions are anchored on these. */
    const val coreReserve: Double = 0.60
    /** A session needs this many core minutes. */
    const val minCoreMinutes: Int = 8
    /** Minutes below the session gate (or missing) that are bridged. */
    const val maxGapMinutes: Long = 4L
    /** Core minutes further apart than this are two sessions. */
    const val maxCoreGapMinutes: Long = 30L
    /** Warm-up and cool-down kept either side of the first and last core minute. */
    const val edgeMinutes: Long = 5L
    /** Time cut out either side of a logged session. */
    const val savedPadS: Long = 5L * 60L
    /** A session has to have been over for this long before it is offered. */
    const val settleS: Long = 10L * 60L
    /** Maximum heart rate when the caller has none. */
    const val defaultMaxHR: Int = 190

    /** Missing heart rate shorter than this is not worth telling anyone about. */
    const val minMissingMinutes = 60

    /**
     * The longest stretch of [from]..<[to] with too little heart rate for a session to be found in it, or
     * null when none lasts [minMissingMinutes]. Recorded minutes are joined over the same gaps a session is,
     * and a recorded stretch shorter than the shortest session counts as missing. [minutes] holds the start
     * (unix seconds) of each minute with any heart rate. Swift twin: `longestMissingHeartRate`.
     */
    fun longestMissingHeartRate(minutes: List<Long>, from: Long, to: Long): Pair<Long, Long>? {
        val recorded = ArrayList<Pair<Long, Long>>()
        for (minute in minutes.sorted()) {
            if (minute + 60L <= from || minute >= to) continue
            val last = recorded.lastOrNull()
            if (last != null && minute - last.second <= maxGapMinutes * 60L) {
                recorded[recorded.size - 1] = last.first to maxOf(last.second, minute + 60L)
            } else {
                recorded.add(minute to minute + 60L)
            }
        }
        var best: Pair<Long, Long>? = null
        var cursor = from
        val usable = recorded.filter { (it.second - it.first) >= AutoWorkoutDetector.minSustainedMin * 60.0 }
        for (next in usable + listOf(to to to)) {
            if (next.first - cursor > (best?.let { it.second - it.first } ?: 0L)) best = cursor to next.first
            cursor = maxOf(cursor, next.second)
        }
        return best?.takeIf { it.second - it.first >= minMissingMinutes * 60L }
    }

    internal data class Review(
        val workout: AutoWorkoutDetector.DetectedWorkout,
        val coreMinutes: Int,
        /** null = offered; otherwise why it was not. */
        val dropped: String?,
    )

    private class Minute(val index: Long, val first: Long) {
        var sum = 0L
        var count = 0
        var peak = 0
        var last = first
        val mean: Double get() = sum.toDouble() / count.toDouble()
    }

    /** Workouts worth suggesting, oldest first. [now] null skips the settling rule. */
    fun detect(
        hr: List<HrSample>,
        restingHR: Int?,
        maxHR: Int?,
        savedWorkouts: List<Pair<Long, Long>> = emptyList(),
        now: Long? = null,
    ): List<AutoWorkoutDetector.DetectedWorkout> =
        review(hr, restingHR, maxHR, savedWorkouts, now).filter { it.dropped == null }.map { it.workout }

    /** [detect] plus the reason behind every stretch, for the Workouts test mode. */
    fun detectTrace(
        hr: List<HrSample>,
        restingHR: Int?,
        maxHR: Int?,
        savedWorkouts: List<Pair<Long, Long>> = emptyList(),
        now: Long? = null,
        path: String = "autoDetect",
    ): Pair<List<AutoWorkoutDetector.DetectedWorkout>, List<String>> {
        val reviews = review(hr, restingHR, maxHR, savedWorkouts, now)
        val (session, core) = gates(restingHR, maxHR)
        val lines = ArrayList<String>()
        lines.add(
            "autoDetect path=$path rule=reserve hrSamples=${hr.size} " +
                "restingBpm=${restingHR ?: "default(${AutoWorkoutDetector.defaultRestingHR})"} " +
                "maxHR=${maxHR ?: "default($defaultMaxHR)"} " +
                "sessionGate=${session.roundToInt()}bpm coreGate=${core.roundToInt()}bpm " +
                "savedSpans=${savedWorkouts.size}",
        )
        lines.add(
            "autoDetect thresholds minSustainedMin=${AutoWorkoutDetector.minSustainedMin} " +
                "minCoreMinutes=$minCoreMinutes maxGapMinutes=$maxGapMinutes " +
                "maxCoreGapMinutes=$maxCoreGapMinutes",
        )
        if (reviews.isEmpty()) lines.add("autoDetect no stretch reached the core gate")
        for (r in reviews) {
            lines.add(
                "autoDetect window start=${r.workout.startSec} end=${r.workout.endSec} " +
                    "min=${r.workout.durationMin} avg=${r.workout.avgBpm} core=${r.coreMinutes} " +
                    (r.dropped?.let { "dropped=$it" } ?: "offered"),
            )
        }
        return reviews.filter { it.dropped == null }.map { it.workout } to lines
    }

    /** (session gate, core gate) in bpm. */
    internal fun gates(restingHR: Int?, maxHR: Int?): Pair<Double, Double> {
        val rest = (restingHR ?: AutoWorkoutDetector.defaultRestingHR).toDouble()
        // A maximum at or barely above resting is a bad setting, not a wearer: the gates would collapse.
        val ceiling = (maxHR ?: defaultMaxHR).toDouble()
        val reserve = (if (ceiling - rest >= 60.0) ceiling else defaultMaxHR.toDouble()) - rest
        return (rest + sessionReserve * reserve) to (rest + coreReserve * reserve)
    }

    internal fun review(
        hr: List<HrSample>,
        restingHR: Int?,
        maxHR: Int?,
        savedWorkouts: List<Pair<Long, Long>>,
        now: Long?,
    ): List<Review> {
        if (hr.isEmpty()) return emptyList()
        val (sessionGate, coreGate) = gates(restingHR, maxHR)
        val samples = hr.sortedBy { it.ts }
        val firstTs = samples.first().ts
        val lastTs = samples.last().ts

        // --- 1: per-minute averages of the time that is not already logged ---
        val saved = savedWorkouts
            .map { (it.first - savedPadS) to (it.second + savedPadS) }
            .filter { it.second >= firstTs && it.first <= lastTs }
        val minutes = ArrayList<Minute>()
        for (sample in samples) {
            if (saved.any { sample.ts >= it.first && sample.ts <= it.second }) continue
            val index = sample.ts / 60L
            if (minutes.lastOrNull()?.index != index) minutes.add(Minute(index, sample.ts))
            val m = minutes.last()
            m.sum += sample.bpm
            m.count += 1
            m.peak = maxOf(m.peak, sample.bpm)
            m.last = sample.ts
        }

        // --- 2: runs of raised minutes, bridging short gaps ---
        val runs = ArrayList<ArrayList<Minute>>()
        for (minute in minutes) {
            if (minute.mean < sessionGate) continue
            val previous = runs.lastOrNull()?.last()
            if (previous != null && minute.index - previous.index <= maxGapMinutes + 1) {
                runs.last().add(minute)
            } else {
                runs.add(arrayListOf(minute))
            }
        }

        // --- 3 + 4: anchor on the core minutes ---
        val out = ArrayList<Review>()
        for (run in runs) {
            val groups = ArrayList<ArrayList<Long>>()
            for (minute in run) {
                if (minute.mean < coreGate) continue
                val previous = groups.lastOrNull()?.last()
                if (previous != null && minute.index - previous <= maxCoreGapMinutes) {
                    groups.last().add(minute.index)
                } else {
                    groups.add(arrayListOf(minute.index))
                }
            }
            for (group in groups) {
                val part = run.filter {
                    it.index >= group.first() - edgeMinutes && it.index <= group.last() + edgeMinutes
                }
                val start = part.first().first
                val end = part.last().last
                val workout = AutoWorkoutDetector.DetectedWorkout(
                    startSec = start,
                    endSec = end,
                    avgBpm = (part.sumOf { it.sum }.toDouble() / part.sumOf { it.count }.toDouble()).roundToInt(),
                    peakBpm = part.maxOf { it.peak },
                    durationMin = ((end - start) / 60L).toInt(),
                )
                val dropped = when {
                    group.size < minCoreMinutes -> "tooFewCoreMinutes"
                    (end - start) < AutoWorkoutDetector.minSustainedMin * 60.0 -> "tooShort"
                    now != null && now - end < settleS -> "stillGoing"
                    else -> null
                }
                out.add(Review(workout, group.size, dropped))
            }
        }
        return out
    }
}
