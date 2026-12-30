package com.carriez.flutter_hbb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DefaultNetworkMonitorTest {
    @Test
    fun onlyAChangedDefaultWithARouteStartsOneProbe() {
        val tracker = DefaultRouteTracker(10L)
        assertFalse(tracker.update(10L, true))
        assertFalse(tracker.update(20L, false))
        assertTrue(tracker.update(20L, true))
        assertFalse(tracker.update(20L, true))
        assertTrue(tracker.update(10L, true))
    }

    @Test
    fun losingConnectivityWaitsForAUsableRouteEvenWhenTheHandleIsReused() {
        val tracker = DefaultRouteTracker(10L)
        assertFalse(tracker.update(null, false))
        assertFalse(tracker.update(10L, false))
        assertTrue(tracker.update(10L, true))
        assertFalse(tracker.update(10L, true))
    }

    @Test
    fun seedInitialRouteHandleRequiresDefaultRouteSoUnroutedStartupStillFires() {
        assertEquals(10L, seedInitialRouteHandle(10L, routed = true))
        assertNull(seedInitialRouteHandle(10L, routed = false))
        assertNull(seedInitialRouteHandle(null, routed = true))

        val tracker = DefaultRouteTracker(seedInitialRouteHandle(10L, routed = false))
        assertTrue(tracker.update(10L, true))
        assertFalse(tracker.update(10L, true))
    }

    @Test
    fun checkDefaultRouteSafelyDistinguishesRuntimeExceptionFromSecurityException() {
        val tracker = DefaultRouteTracker(null)
        var changed = 0
        var securityErrors = 0
        var runtimeErrors = 0

        checkDefaultRouteSafely(
            readNetworkAndRoute = { throw RuntimeException("binder timeout") },
            tracker = tracker,
            onNetworkChanged = { changed++ },
            onSecurityError = { securityErrors++ },
            onRuntimeError = { runtimeErrors++ },
        )
        assertEquals(0, changed)
        assertEquals(0, securityErrors)
        assertEquals(1, runtimeErrors)

        checkDefaultRouteSafely(
            readNetworkAndRoute = { Pair(42L, true) },
            tracker = tracker,
            onNetworkChanged = { changed++ },
            onSecurityError = { securityErrors++ },
            onRuntimeError = { runtimeErrors++ },
        )
        assertEquals(1, changed)
        assertEquals(0, securityErrors)
        assertEquals(1, runtimeErrors)

        checkDefaultRouteSafely(
            readNetworkAndRoute = { throw SecurityException("denied") },
            tracker = tracker,
            onNetworkChanged = { changed++ },
            onSecurityError = { securityErrors++ },
            onRuntimeError = { runtimeErrors++ },
        )
        assertEquals(1, securityErrors)
        assertEquals(1, runtimeErrors)
    }
}
