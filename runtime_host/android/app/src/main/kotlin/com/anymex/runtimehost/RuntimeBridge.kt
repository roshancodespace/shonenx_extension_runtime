package com.anymex.runtimehost

import android.app.Activity
import android.content.Context
import dev.shonenx.runtimehost.RuntimeBridge as ShonenXBridge

// Compatibility entry point for ShonenX releases predating the namespace migration.
@Suppress("unused")
object RuntimeBridge {
    @JvmOverloads
    fun initialize(context: Context, settingsMap: Map<String, Any?>? = null) = ShonenXBridge.initialize(context, settingsMap)

    fun cancelRequest(token: String): Boolean = ShonenXBridge.cancelRequest(token)

    fun shutdown() = ShonenXBridge.shutdown()

    fun getInstalledAnimeExtensions(context: Context, path: String? = null): List<Map<String, Any?>> = ShonenXBridge.getInstalledAnimeExtensions(context, path)

    fun getInstalledMangaExtensions(context: Context, path: String? = null): List<Map<String, Any?>> = ShonenXBridge.getInstalledMangaExtensions(context, path)

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetPopular(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> = ShonenXBridge.aniyomiGetPopular(context, sourceId, isAnime, page, parameters)

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetLatestUpdates(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> = ShonenXBridge.aniyomiGetLatestUpdates(context, sourceId, isAnime, page, parameters)

    @JvmStatic
    @JvmOverloads
    fun aniyomiSearch(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        query: String,
        page: Int,
        filters: List<Any?>? = null,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> = ShonenXBridge.aniyomiSearch(context, sourceId, isAnime, query, page, filters, parameters)

    @JvmStatic
    fun aniyomiGetFilterList(
        context: Context,
        sourceId: String,
        isAnime: Boolean
    ): List<Map<String, Any?>> = ShonenXBridge.aniyomiGetFilterList(context, sourceId, isAnime)

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetDetail(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        mediaMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> = ShonenXBridge.aniyomiGetDetail(context, sourceId, isAnime, mediaMap, parameters)

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetVideoList(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        episodeMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null,
    ): List<Map<String, Any?>> = ShonenXBridge.aniyomiGetVideoList(context, sourceId, isAnime, episodeMap, parameters)

    @JvmStatic
    fun aniyomiStopHttpServer(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
    ): Boolean = ShonenXBridge.aniyomiStopHttpServer(context, sourceId, isAnime)

    @JvmStatic
    fun aniyomiGetImageBytes(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        url: String,
    ): ByteArray? = ShonenXBridge.aniyomiGetImageBytes(context, sourceId, isAnime, url)

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetPageList(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        chapterMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null,
    ): List<Map<String, Any?>> = ShonenXBridge.aniyomiGetPageList(context, sourceId, isAnime, chapterMap, parameters)

    fun aniyomiGetPreference(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
    ): List<Map<String, Any?>> = ShonenXBridge.aniyomiGetPreference(context, sourceId, isAnime)

    fun aniyomiSavePreference(
        context: Context,
        sourceId: String,
        key: String,
        action: String?,
        value: Any?,
    ): Boolean = ShonenXBridge.aniyomiSavePreference(context, sourceId, key, action, value)

    fun csLoadPlugin(context: Context, path: String): Boolean = ShonenXBridge.csLoadPlugin(context, path)

    fun csUnloadPlugin(apiName: String): Boolean = ShonenXBridge.csUnloadPlugin(apiName)

    fun csGetRegisteredProviders(): List<Map<String, Any?>> = ShonenXBridge.csGetRegisteredProviders()

    fun resolveActivity(context: Context): Activity? = ShonenXBridge.resolveActivity(context)

    fun resolveAppCompatActivity(context: Context): androidx.appcompat.app.AppCompatActivity? = ShonenXBridge.resolveAppCompatActivity(context)

    fun csOpenSettings(context: Context, pluginName: String): Boolean = ShonenXBridge.csOpenSettings(context, pluginName)

    @JvmStatic
    @JvmOverloads
    fun csSearch(
        context: Context,
        query: String,
        apiName: String?,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> = ShonenXBridge.csSearch(context, query, apiName, page, parameters)

    @JvmStatic
    @JvmOverloads
    fun csGetDetail(
        context: Context,
        apiName: String,
        url: String,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> = ShonenXBridge.csGetDetail(context, apiName, url, parameters)

    @JvmStatic
    @JvmOverloads
    fun csGetVideoList(
        context: Context,
        apiName: String,
        url: String,
        parameters: Map<String, Any?>? = null,
    ): List<Map<String, Any?>> = ShonenXBridge.csGetVideoList(context, apiName, url, parameters)

    @JvmStatic
    @JvmOverloads
    fun csGetVideoListStream(
        context: Context,
        apiName: String,
        url: String,
        onLinkFound: (Map<String, Any?>) -> Unit,
        parameters: Map<String, Any?>? = null,
    ) = ShonenXBridge.csGetVideoListStream(context, apiName, url, onLinkFound, parameters)

    @JvmStatic
    fun dispatch(context: Context, methodName: String, args: Map<String, Any?>): Any? = ShonenXBridge.dispatch(context, methodName, args)

    @JvmStatic
    fun kotatsuLoadExtensions(context: Context, folderPath: String?): List<Map<String, Any?>> = ShonenXBridge.kotatsuLoadExtensions(context, folderPath)

    @JvmStatic
    fun kotatsuGetPopular(context: Context, sourceId: String, page: Int): Map<String, Any?> = ShonenXBridge.kotatsuGetPopular(context, sourceId, page)

    @JvmStatic
    fun kotatsuGetLatestUpdates(context: Context, sourceId: String, page: Int): Map<String, Any?> = ShonenXBridge.kotatsuGetLatestUpdates(context, sourceId, page)

    @JvmStatic
    fun kotatsuSearch(context: Context, sourceId: String, query: String, page: Int): Map<String, Any?> = ShonenXBridge.kotatsuSearch(context, sourceId, query, page)

    @JvmStatic
    fun kotatsuGetDetail(context: Context, sourceId: String, url: String, title: String, cover: String): Map<String, Any?> = ShonenXBridge.kotatsuGetDetail(context, sourceId, url, title, cover)

    @JvmStatic
    fun kotatsuGetPageList(context: Context, sourceId: String, url: String, name: String): List<Map<String, Any?>> = ShonenXBridge.kotatsuGetPageList(context, sourceId, url, name)

}
