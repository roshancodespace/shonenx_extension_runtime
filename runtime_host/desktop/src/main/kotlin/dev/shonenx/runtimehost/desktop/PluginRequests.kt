package dev.shonenx.runtimehost.desktop

import com.lagradost.cloudstream3.app
import com.lagradost.nicehttp.Requests

object PluginRequests {
    @JvmStatic
    fun adopt(requests: Requests) {
        val shared = app.baseClient
        val current = requests.baseClient
        if (current === shared) return
        requests.baseClient = current.newBuilder()
            .cookieJar(shared.cookieJar)
            .apply {
                for (interceptor in shared.interceptors) {
                    if (interceptor !in current.interceptors) addInterceptor(interceptor)
                }
            }
            .build()
    }
}
