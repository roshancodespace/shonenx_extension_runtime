package dev.shonenx.runtimehost.desktop

import com.lagradost.cloudstream3.app
import com.lagradost.nicehttp.Requests
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class PluginRequestsTest {
    @Test
    fun adoptsSharedNetworkWithoutDiscardingPluginInterceptors() {
        val custom = Interceptor { chain -> chain.proceed(chain.request()) }
        val requests = Requests(baseClient = OkHttpClient.Builder().addInterceptor(custom).build())

        PluginRequests.adopt(requests)
        assertSame(app.baseClient.cookieJar, requests.baseClient.cookieJar)
        assertTrue(custom in requests.baseClient.interceptors)
        assertTrue(requests.baseClient.interceptors.containsAll(app.baseClient.interceptors))

        val count = requests.baseClient.interceptors.size
        com.aayush262.dartotsu_extension_bridge.PluginRequests.adopt(requests)
        assertEquals(count, requests.baseClient.interceptors.size)
    }
}
