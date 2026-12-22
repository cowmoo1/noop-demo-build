package com.noop.analytics

import com.noop.data.HrSample
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Case-for-case twin of the Swift `AutoWorkoutSessionsTests`. Resting 45, maximum 195. */
class AutoWorkoutSessionsTest {
    private val t0 = 1_800_000L

    private fun block(fromMin: Int, minutes: Int, bpm: Int): List<HrSample> =
        (0 until minutes * 60).map { HrSample(deviceId = "test-device", ts = t0 + fromMin * 60L + it, bpm = bpm) }

    private fun detect(hr: List<HrSample>, saved: List<Pair<Long, Long>> = emptyList(), now: Long? = null) =
        AutoWorkoutSessions.detect(hr, 45, 195, saved, now)

    @Test fun ordinaryDaytimeHeartRateIsNotAWorkout() {
        val day = block(0, 600, 100)
        assertTrue(detect(day).isEmpty())
        assertEquals(1, AutoWorkoutDetector.detect(day, restingHR = 45).size)
    }

    @Test fun workoutInsideAnActiveDayIsFoundWithItsOwnEdges() {
        val found = detect(block(0, 120, 100) + block(120, 40, 150) + block(160, 120, 100))
        assertEquals(
            listOf(AutoWorkoutDetector.DetectedWorkout(t0 + 7_200L, t0 + 9_599L, 150, 150, 39)),
            found,
        )
    }

    @Test fun loggedSessionDoesNotHideAnotherOne() {
        val hr = block(0, 30, 150) + block(30, 30, 120) + block(60, 30, 150)
        val saved = listOf(t0 to t0 + 1_800L)
        assertEquals(listOf(t0 + 3_300L), detect(hr, saved).map { it.startSec })
        assertTrue(detect(hr, saved + listOf(t0 + 3_600L to t0 + 5_400L)).isEmpty())
    }

    @Test fun restBetweenSetsIsBridged() {
        val sets = (0 until 6).flatMap { block(it * 7, 3, 145) + block(it * 7 + 3, 4, 105) }
        assertEquals(1, detect(sets).size)
    }

    @Test fun longRaisedTailIsTrimmed() {
        assertEquals(34, detect(block(0, 30, 150) + block(30, 120, 115)).first().durationMin)
    }

    @Test fun tooFewCoreMinutesIsNotOffered() {
        assertTrue(detect(block(0, 20, 120) + block(20, 7, 150) + block(27, 20, 120)).isEmpty())
        assertEquals(1, detect(block(0, 20, 120) + block(20, 8, 150) + block(28, 20, 120)).size)
    }

    @Test fun sessionStillGoingWaits() {
        val hr = block(0, 30, 150)
        assertTrue(detect(hr, now = t0 + 31 * 60L).isEmpty())
        assertEquals(1, detect(hr, now = t0 + 45 * 60L).size)
    }

    @Test fun traceReturnsWhatTheCardShowsAndSaysWhy() {
        val hr = block(0, 30, 150) + block(100, 5, 150)
        val (results, trace) = AutoWorkoutSessions.detectTrace(hr, 45, 195)
        assertEquals(detect(hr), results)
        assertTrue(trace.any { it.contains("dropped=tooFewCoreMinutes") })
        assertTrue(trace.any { it.endsWith("offered") })
    }

    @Test fun badMaximumFallsBackAndEmptyInputIsEmpty() {
        assertEquals(AutoWorkoutSessions.gates(45, null).second, AutoWorkoutSessions.gates(45, 50).second, 0.0)
        assertTrue(detect(emptyList()).isEmpty())
    }
}
