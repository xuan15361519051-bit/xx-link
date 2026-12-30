package com.carriez.flutter_hbb

import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.util.Log
import ffi.FFI

internal class DefaultRouteTracker(private var current: Long?) {
    fun update(active: Long?, routed: Boolean): Boolean {
        if (active == null) {
            current = null
            return false
        }
        if (!routed || active == current) return false
        current = active
        return true
    }
}

internal fun seedInitialRouteHandle(active: Long?, routed: Boolean): Long? =
    if (routed) active else null

internal fun checkDefaultRouteSafely(
    readNetworkAndRoute: () -> Pair<Long?, Boolean>,
    tracker: DefaultRouteTracker,
    onNetworkChanged: () -> Unit,
    onSecurityError: (SecurityException) -> Unit,
    onRuntimeError: (RuntimeException) -> Unit,
) {
    try {
        val (handle, routed) = readNetworkAndRoute()
        if (tracker.update(handle, routed)) {
            onNetworkChanged()
        }
    } catch (e: SecurityException) {
        onSecurityError(e)
    } catch (e: RuntimeException) {
        onRuntimeError(e)
    }
}

internal class DefaultNetworkMonitor(
    private val cm: ConnectivityManager,
    private val handler: Handler,
) : ConnectivityManager.NetworkCallback() {
    @Volatile
    private var tracker: DefaultRouteTracker? = null
    private val checkRoute = Runnable {
        val activeTracker = tracker ?: return@Runnable
        checkDefaultRouteSafely(
            readNetworkAndRoute = {
                val network = cm.activeNetwork
                val routed = network != null &&
                    cm.getLinkProperties(network)?.routes?.any { it.isDefaultRoute } == true
                Pair(network?.networkHandle, routed)
            },
            tracker = activeTracker,
            onNetworkChanged = { FFI.onDefaultNetworkChanged() },
            onSecurityError = { e ->
                Log.w("DefaultNetwork", "Cannot read default route", e)
                stop()
            },
            onRuntimeError = { e ->
                Log.w("DefaultNetwork", "Failed to read default route", e)
            },
        )
    }

    fun start() {
        if (tracker != null) return
        try {
            val initialHandle = try {
                val network = cm.activeNetwork
                val routed = network != null &&
                    cm.getLinkProperties(network)?.routes?.any { it.isDefaultRoute } == true
                seedInitialRouteHandle(network?.networkHandle, routed)
            } catch (e: RuntimeException) {
                Log.w("DefaultNetwork", "Cannot read initial default route", e)
                null
            }
            tracker = DefaultRouteTracker(initialHandle)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                cm.registerDefaultNetworkCallback(this)
            } else {
                // API 23 reports all matching networks. Only the actual default may trigger a probe.
                val request = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                    .build()
                cm.registerNetworkCallback(request, this)
            }
            handler.post(checkRoute)
        } catch (e: RuntimeException) {
            tracker = null
            Log.w("DefaultNetwork", "Cannot register network callback", e)
        }
    }

    fun stop() {
        if (tracker == null) return
        tracker = null
        handler.removeCallbacks(checkRoute)
        try {
            cm.unregisterNetworkCallback(this)
        } catch (e: RuntimeException) {
            Log.w("DefaultNetwork", "Cannot unregister network callback", e)
        }
    }

    // Sample the settled default outside the callback, grouping availability and route events.
    private fun scheduleCheck() {
        handler.removeCallbacks(checkRoute)
        handler.postDelayed(checkRoute, 200L)
    }

    override fun onAvailable(network: Network) = scheduleCheck()
    override fun onLost(network: Network) = scheduleCheck()
    override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) = scheduleCheck()
}
