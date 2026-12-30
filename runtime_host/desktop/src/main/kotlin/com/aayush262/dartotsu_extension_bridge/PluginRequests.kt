package com.aayush262.dartotsu_extension_bridge

import com.lagradost.nicehttp.Requests
import dev.shonenx.runtimehost.desktop.PluginRequests as ShonenXPluginRequests

// Previously converted JARs contain this method reference.
object PluginRequests {
    @JvmStatic
    fun adopt(requests: Requests) = ShonenXPluginRequests.adopt(requests)
}
