package com.fqapp.fqapp

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationOptionsTest {
    @Test fun legacyPlansHaveSafeDefaultsAndFiveGiBCache() {
        val defaults = NativeNarrationOptions.fromJson(null)
        assertEquals(5L * 1024 * 1024 * 1024, defaults.cacheBytes)
        assertFalse(defaults.ignoreAudioFocus)
        assertFalse(defaults.pauseOnCall)
        assertFalse(defaults.wakeLock)
        assertFalse(defaults.mediaButtonParagraph)
        assertTrue(defaults.thoughtEnabled)
    }

    @Test fun snapshotRoundTripPreservesEveryIndependentOption() {
        val value = NativeNarrationOptions(7L * 1024 * 1024 * 1024,
            ignoreAudioFocus = true, pauseOnCall = true, wakeLock = true,
            mediaButtonParagraph = true, thoughtEnabled = false)
        assertEquals(value, NativeNarrationOptions.fromJson(JSONObject(value.toJson().toString())))
        assertEquals(1024L * 1024 * 1024,
            NativeNarrationOptions.fromJson(JSONObject().put("cacheBytes", -1)).cacheBytes)
    }

    @Test fun phoneAndFocusMustBothClearBeforeAutomaticResume() {
        val state = NativeNarrationInterruptions()
        state.pause("focus", true)
        state.pause("phone", false)
        assertFalse(state.resume("focus"))
        assertTrue(state.blocked)
        assertTrue(state.resume("phone"))
        assertFalse(state.resume("phone"))
        assertFalse(state.blocked)
    }

    @Test fun manualPauseDuringACallCannotBeUndoneByCallIdle() {
        val state = NativeNarrationInterruptions()
        state.pause("phone", true)
        state.manualPause()
        assertTrue(state.blocked)
        assertFalse(state.resume("phone"))
        state.pause("phone", false)
        assertFalse(state.resume("phone"))
    }
}
