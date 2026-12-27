package com.lagradost.cloudstream3.plugins

import com.lagradost.cloudstream3.APIHolder
import com.lagradost.cloudstream3.MainAPI
import com.lagradost.cloudstream3.utils.ExtractorApi
import com.lagradost.cloudstream3.utils.extractorApis
import org.junit.Assert.*
import org.junit.Test

class PluginManagerTest {
    @Test
    fun failedUnloadStillRemovesRegistrations() {
        val path = "/test/plugin.cs3"
        val plugin = object : BasePlugin() {
            override fun beforeUnload() {
                throw IllegalStateException("plugin unload failed")
            }
        }
        plugin.filename = path
        val provider = object : MainAPI() {}
        val extractor = object : ExtractorApi() {
            override val name = "Test"
            override val mainUrl = "https://example.com"
            override val requiresReferer = false
        }

        PluginManager.plugins[path] = plugin
        plugin.registerMainAPI(provider)
        plugin.registerExtractorAPI(extractor)
        try {
            PluginManager.unloadPlugin(path)
            assertFalse(PluginManager.plugins.containsKey(path))
            assertFalse(APIHolder.apis.contains(provider))
            assertFalse(APIHolder.allProviders.contains(provider))
            assertFalse(extractorApis.contains(extractor))
        } finally {
            PluginManager.unloadPlugin(path)
        }
    }
}
