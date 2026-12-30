package com.noop.ui

import com.noop.BuildConfig
import org.junit.Assert.assertEquals
import org.junit.Test

class AppChangelogVersionTest {
    @Test
    fun changelogTracksTheShippedVersion() {
        assertEquals(BuildConfig.VERSION_NAME, AppChangelog.CURRENT_VERSION)
        assertEquals(AppChangelog.CURRENT_VERSION, AppChangelog.releases.first().version)
    }
}
