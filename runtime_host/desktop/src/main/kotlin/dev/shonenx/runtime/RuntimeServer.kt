package dev.shonenx.runtime

import dev.shonenx.runtimehost.desktop.AniyomiSourceMethods
import dev.shonenx.runtimehost.desktop.ApkConverter
import dev.shonenx.runtimehost.desktop.DesktopExtensionLoader
import dev.shonenx.runtimehost.desktop.cloudstream.CloudStreamExtensionLoader
import java.io.File
import dev.shonenx.runtimehost.desktop.kotatsu.KotatsuExtensionLoader
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonPrimitive
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.network.RequestTag
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asContextElement
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.io.PrintStream
import java.net.URI
import java.util.concurrent.ConcurrentHashMap
import kotlin.system.exitProcess

/** Handler signature for modular runtime RPC methods. */
fun interface MethodHandler {
    suspend fun handle(args: JsonObject, emit: (Any?) -> Unit): Any?
}

/** Modular router mapping RPC method names to engine/network handlers. */
class MethodRouter {
    private val handlers = ConcurrentHashMap<String, MethodHandler>()

    fun register(method: String, handler: MethodHandler) {
        handlers[method] = handler
    }

    fun resolve(method: String): MethodHandler? = handlers[method]
}

private fun JsonObject.str(key: String, default: String = ""): String =
    get(key)?.let { if (it.isJsonPrimitive) it.asString else default } ?: default

private fun JsonObject.int(key: String, default: Int = 0): Int =
    get(key)?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isNumber) it.asInt else default } ?: default

private fun JsonObject.bool(key: String, default: Boolean = false): Boolean =
    get(key)?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isBoolean) it.asBoolean else default } ?: default

private data class PackageConversionSummary(
    val convertedAny: Boolean,
    val lastError: Throwable?,
)

private fun convertDirectoryPackages(
    dir: File,
    sourceExt: String,
    convert: (File, File) -> Unit,
): PackageConversionSummary {
    if (!dir.isDirectory) return PackageConversionSummary(false, null)

    var conversionError: Throwable? = null
    var convertedAny = false

    dir.listFiles { f -> f.isFile && f.extension.equals(sourceExt, ignoreCase = true) }
        ?.forEach { sourceFile ->
            val jar = File(dir, "${sourceFile.nameWithoutExtension}.jar")
            val needsConversion = !jar.exists() ||
                jar.length() == 0L ||
                sourceFile.lastModified() > jar.lastModified()

            if (needsConversion) {
                try {
                    convert(sourceFile, jar)
                    if (jar.exists() && jar.length() > 0L) {
                        convertedAny = true
                        if (!sourceFile.delete()) {
                            System.err.println("[RuntimeServer] Failed to delete converted ${sourceFile.name}")
                        }
                    }
                } catch (t: Throwable) {
                    conversionError = t
                    System.err.println("[RuntimeServer] ${sourceExt.uppercase()} conversion failed for ${sourceFile.name}: ${t.message}")
                }
            } else {
                convertedAny = true
                if (!sourceFile.delete()) {
                    System.err.println("[RuntimeServer] Failed to delete leftover ${sourceFile.name}")
                }
            }
        }

    return PackageConversionSummary(convertedAny, conversionError)
}

private fun registerDefaultHandlers(router: MethodRouter) {
    // --- Aniyomi & Mihon/Tachiyomi ---
    router.register("loadExtensions") { args, _ ->
        val path = if (args.has("folderPath")) args.str("folderPath") else args.str("path")
        val summary = convertDirectoryPackages(File(path), "apk") { apk, jar ->
            ApkConverter.convertApkToJar(apk.absolutePath, jar.absolutePath)
        }
        val result = AniyomiSourceMethods.loadExtensions(path)
        if ((result == "[]" || result.isBlank()) && !summary.convertedAny && summary.lastError != null) {
            throw summary.lastError!!
        }
        result
    }
    router.register("unloadExtension") { args, _ ->
        AniyomiSourceMethods.unloadExtension(args.str("sourceId"))
        true
    }
    router.register("getPopular") { args, _ ->
        AniyomiSourceMethods.fetchPopular(args.str("sourceId"), args.int("page", 1), args.bool("isAnime", true))
    }
    router.register("getLatestUpdates") { args, _ ->
        AniyomiSourceMethods.fetchLatestUpdates(args.str("sourceId"), args.int("page", 1), args.bool("isAnime", true))
    }
    router.register("search") { args, _ ->
        AniyomiSourceMethods.search(
            args.str("sourceId"),
            args.str("query"),
            args.int("page", 1),
            args.bool("isAnime", true),
            args.getAsJsonArray("filters"),
        )
    }
    router.register("getDetail") { args, _ ->
        val media = args.getAsJsonObject("media") ?: JsonObject()
        AniyomiSourceMethods.fetchDetails(
            args.str("sourceId"),
            media.str("url"),
            media.str("title"),
            media.str("thumbnail_url"),
            args.bool("isAnime", true),
            media.str("memo").ifEmpty { media.str("description") },
        )
    }
    router.register("getVideoList") { args, _ ->
        val ep = args.getAsJsonObject("episode") ?: JsonObject()
        AniyomiSourceMethods.fetchVideoList(args.str("sourceId"), ep.str("url"), ep.str("name"))
    }
    router.register("aniyomiGetVideoListStream") { args, emit ->
        val ep = args.getAsJsonObject("episode") ?: JsonObject()
        val raw = AniyomiSourceMethods.fetchVideoList(args.str("sourceId"), ep.str("url"), ep.str("name"))
        val arr = try { sharedGson.fromJson(raw, JsonArray::class.java) } catch (_: Throwable) { null }
        arr?.forEach { emit(it) }
        "completed"
    }
    router.register("getPageList") { args, _ ->
        val ep = args.getAsJsonObject("episode") ?: JsonObject()
        AniyomiSourceMethods.fetchPageList(
            args.str("sourceId"),
            ep.str("url"),
            ep.str("name"),
            ep.str("memo").ifEmpty { ep.str("description") },
        )
    }
    router.register("getFilterList") { args, _ ->
        AniyomiSourceMethods.getFilterList(args.str("sourceId"), args.bool("isAnime", true))
    }
    router.register("getPreference") { args, _ ->
        AniyomiSourceMethods.getPreferences(args.str("sourceId"), args.bool("isAnime", true))
    }
    router.register("setPreference") { args, _ ->
        val value = args.get("value")
        val actualValue: Any? = when {
            value == null || value.isJsonNull -> null
            value.isJsonPrimitive -> {
                val p = value.asJsonPrimitive
                when {
                    p.isBoolean -> p.asBoolean
                    p.isNumber -> {
                        val n = p.asNumber
                        if (n.toDouble() == n.toInt().toDouble()) n.toInt() else n.toDouble()
                    }
                    else -> p.asString
                }
            }
            value.isJsonArray -> value.asJsonArray.map { it.asString }.toSet()
            else -> value.toString()
        }
        AniyomiSourceMethods.savePreference(
            args.str("sourceId"),
            args.str("key"),
            actualValue,
            args.bool("isAnime", true),
        ) == "success"
    }
    router.register("getImageBytes") { args, _ ->
        AniyomiSourceMethods.fetchImageBytes(
            args.str("sourceId"),
            args.bool("isAnime", false),
            args.str("url"),
        )
    }

    // --- Kotatsu ---
    router.register("kotatsuLoadExtensions") { args, _ ->
        KotatsuExtensionLoader.loadExtensions(args.str("folderPath"))
    }
    router.register("kotatsuGetPopular") { args, _ ->
        KotatsuExtensionLoader.getPopular(args.str("sourceId"), args.int("page", 1))
    }
    router.register("kotatsuGetLatestUpdates") { args, _ ->
        KotatsuExtensionLoader.getLatestUpdates(args.str("sourceId"), args.int("page", 1))
    }
    router.register("kotatsuSearch") { args, _ ->
        KotatsuExtensionLoader.search(args.str("sourceId"), args.str("query"), args.int("page", 1))
    }
    router.register("kotatsuGetDetail") { args, _ ->
        KotatsuExtensionLoader.getDetails(
            args.str("sourceId"),
            args.str("url"),
            args.str("title"),
            args.str("cover"),
        )
    }
    router.register("kotatsuGetPageList") { args, _ ->
        KotatsuExtensionLoader.getPageList(args.str("sourceId"), args.str("url"), args.str("name"))
    }
    router.register("kotatsuGetImageBytes") { args, _ ->
        val url = args.str("url")
        if (url.isBlank()) return@register null
        val sourceId = args.str("sourceId")
        val parser = KotatsuExtensionLoader.getOrLoadParser(sourceId)
        val reqBuilder = okhttp3.Request.Builder().url(url)
        if (parser != null) {
            reqBuilder.headers(parser.getRequestHeaders())
        }
        KotatsuExtensionLoader.DesktopMangaLoaderContext.httpClient
            .newCall(reqBuilder.build())
            .execute()
            .use { resp ->
                if (!resp.isSuccessful) {
                    throw IllegalStateException("Image request failed with HTTP ${resp.code} for $url")
                }
                resp.body.bytes().map { it.toInt() and 0xFF }
            }
    }

    // --- CloudStream ---
    fun convertPendingCs3InDir(dir: File) {
        convertDirectoryPackages(dir, "cs3") { cs3, jar ->
            ApkConverter.convertCs3ToJar(cs3.absolutePath, jar.absolutePath)
        }
    }

    router.register("csLoadPlugin") { args, _ ->
        val folder = args.str("folderPath").ifEmpty {
            File(args.str("path")).parent ?: ""
        }
        if (folder.isNotEmpty()) {
            convertPendingCs3InDir(File(folder))
        }
        CloudStreamExtensionLoader.loadExtensions(folder)
    }
    router.register("csGetInstalledPlugins") { args, _ ->
        val folder = args.str("folderPath")
        convertPendingCs3InDir(File(folder))
        CloudStreamExtensionLoader.loadExtensions(folder)
    }
    router.register("csUnloadPlugin") { args, _ ->
        CloudStreamExtensionLoader.unloadPlugin(args.str("apiName"), args.str("jarName"))
    }
    router.register("csGetPopular") { _, _ ->
        mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
    }
    router.register("csGetLatestUpdates") { _, _ ->
        mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
    }
    router.register("csSearch") { args, _ ->
        CloudStreamExtensionLoader.search(args.str("apiName"), args.str("query"), args.int("page", 1))
    }
    router.register("csGetDetail") { args, _ ->
        CloudStreamExtensionLoader.fetchDetails(args.str("apiName"), args.str("url"))
    }
    router.register("csGetVideoList") { args, _ ->
        CloudStreamExtensionLoader.fetchVideoList(args.str("apiName"), args.str("url"))
    }
    router.register("csGetVideoListStream") { args, emit ->
        CloudStreamExtensionLoader.fetchVideoListStream(args.str("apiName"), args.str("url")) { linkJson ->
            emit(linkJson)
        }
        "completed"
    }
    router.register("csSetBaseUrl") { args, _ ->
        CloudStreamExtensionLoader.setBaseUrl(args.str("apiName"), args.str("baseUrl"))
    }

    // --- Network / Session ---
    router.register("setCookies") { args, _ ->
        val url = args.str("url")
        val cookieString = args.str("cookieString")
        if (url.isNotBlank() && cookieString.isNotBlank()) {
            val host = URI(url).host
            val network = Injekt.get<NetworkHelper>()
            network.cookieJar.saveFromResponse(
                okhttp3.HttpUrl.Builder().scheme("https").host(host).build(),
                cookieString.split(";").mapNotNull {
                    okhttp3.Cookie.parse(
                        okhttp3.HttpUrl.Builder().scheme("https").host(host).build(),
                        it.trim(),
                    )
                },
            )
        }
        true
    }
    router.register("setUserAgent") { args, _ ->
        DesktopExtensionLoader.executeMethod("setUserAgent", args, null)
    }
    router.register("clearCookies") { args, _ ->
        val url = args.str("url")
        val store = NetworkHelper.sharedCookieManager.cookieStore
        if (url.isBlank()) {
            store.removeAll()
        } else {
            val uri = URI(url)
            store.get(uri).toList().forEach { store.remove(uri, it) }
        }
        true
    }
    router.register("setDns") { _, _ ->
        false
    }
}

private val sharedGson = Gson()
private val sharedRouter by lazy { MethodRouter().also(::registerDefaultHandlers) }

private fun toJsonElement(value: Any?): JsonElement = when (value) {
    null -> com.google.gson.JsonNull.INSTANCE
    is JsonElement -> value
    is String -> try { sharedGson.fromJson(value, JsonElement::class.java) } catch (_: Exception) { JsonPrimitive(value) }
    else -> sharedGson.toJsonTree(value)
}

/** Handles a single JSON RPC request synchronously (used by in-process iOS EmbeddedBridge). */
internal fun handleJsonRequest(requestJson: String): String {
    val req = try {
        sharedGson.fromJson(requestJson, JsonObject::class.java)
    } catch (t: Throwable) {
        return sharedGson.toJson(JsonObject().apply {
            addProperty("success", false)
            addProperty("error", "Invalid JSON: ${t.message}")
        })
    }
    val reqId = req.get("id")?.let { if (it.isJsonPrimitive) it.asString else null }
    val method = req.get("method")?.let { if (it.isJsonPrimitive) it.asString else null }
    val args = req.getAsJsonObject("args") ?: JsonObject()

    if (method == null) {
        return sharedGson.toJson(JsonObject().apply {
            if (reqId != null) addProperty("id", reqId)
            addProperty("success", false)
            addProperty("error", "Missing method")
        })
    }
    val handler = sharedRouter.resolve(method)
        ?: return sharedGson.toJson(JsonObject().apply {
            if (reqId != null) addProperty("id", reqId)
            addProperty("success", false)
            addProperty("error", "Unknown method: $method")
        })

    return try {
        val events = mutableListOf<JsonElement>()
        val result = runBlocking(Dispatchers.IO) {
            handler.handle(args) { eventData ->
                events.add(toJsonElement(eventData))
            }
        }
        sharedGson.toJson(JsonObject().apply {
            if (reqId != null) addProperty("id", reqId)
            addProperty("success", true)
            if (events.isNotEmpty() && result == "completed") {
                add("data", sharedGson.toJsonTree(events))
            } else {
                add("data", toJsonElement(result))
            }
        })
    } catch (t: Throwable) {
        sharedGson.toJson(JsonObject().apply {
            if (reqId != null) addProperty("id", reqId)
            addProperty("success", false)
            addProperty("error", t.message ?: t.javaClass.simpleName)
        })
    }
}

fun main() = runBlocking<Unit> {
    val reader = System.`in`.bufferedReader(Charsets.UTF_8)
    val cleanOut = PrintStream(System.out, true, "UTF-8")
    System.setOut(PrintStream(System.err, true, "UTF-8"))

    val gson = sharedGson
    val router = sharedRouter
    val activeJobs = ConcurrentHashMap<String, Job>()
    val tokenToReqId = ConcurrentHashMap<String, String>()
    val outLock = Any()
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun writeJson(obj: JsonObject) {
        synchronized(outLock) {
            cleanOut.println(gson.toJson(obj))
            cleanOut.flush()
        }
    }

    System.err.println("Sidecar Process Started")
    System.err.flush()

    while (true) {
        val line = try { reader.readLine() } catch (_: Exception) { null } ?: break
        if (line.isBlank()) continue

        scope.launch {
            var reqId: String? = null
            try {
                val req = gson.fromJson(line, JsonObject::class.java)
                reqId = req.get("id")?.let { if (it.isJsonPrimitive) it.asString else null }
                val method = req.get("method")?.let { if (it.isJsonPrimitive) it.asString else null }
                val args = req.getAsJsonObject("args") ?: JsonObject()

                if (method == null) {
                    if (reqId != null) {
                        writeJson(JsonObject().apply {
                            addProperty("id", reqId)
                            addProperty("success", false)
                            addProperty("error", "Missing method")
                        })
                    }
                    return@launch
                }

                if (method == "cancelRequest" || method == "cancel") {
                    val token = args.str("token").ifEmpty { args.str("id") }
                    val targetId = tokenToReqId.remove(token) ?: token
                    activeJobs.remove(targetId)?.cancel()
                    try {
                        val client = Injekt.get<OkHttpClient>()
                        (client.dispatcher.queuedCalls() + client.dispatcher.runningCalls())
                            .filter { it.request().tag(String::class.java) == targetId }
                            .forEach { it.cancel() }
                    } catch (_: Throwable) {}
                    if (reqId != null) {
                        writeJson(JsonObject().apply {
                            addProperty("id", reqId)
                            addProperty("success", true)
                            addProperty("data", true)
                        })
                    }
                    return@launch
                }

                val handler = router.resolve(method)
                if (handler == null) {
                    if (reqId != null) {
                        writeJson(JsonObject().apply {
                            addProperty("id", reqId)
                            addProperty("success", false)
                            addProperty("error", "Unknown method: $method")
                        })
                    }
                    return@launch
                }

                if (reqId != null) {
                    activeJobs[reqId] = coroutineContext[Job]!!
                    val token = args.str("token")
                    if (token.isNotEmpty()) tokenToReqId[token] = reqId
                }

                val ioContext = if (reqId != null) {
                    Dispatchers.IO + RequestTag.threadLocalId.asContextElement(reqId)
                } else {
                    Dispatchers.IO
                }

                val result = withContext(ioContext) {
                    handler.handle(args) { eventData ->
                        if (reqId != null) {
                            writeJson(JsonObject().apply {
                                addProperty("id", reqId)
                                add("event", toJsonElement(eventData))
                            })
                        }
                    }
                }

                if (reqId != null) {
                    activeJobs.remove(reqId)
                    if (result == "completed") {
                        writeJson(JsonObject().apply {
                            addProperty("id", reqId)
                            addProperty("done", true)
                        })
                    } else {
                        writeJson(JsonObject().apply {
                            addProperty("id", reqId)
                            addProperty("success", true)
                            add("data", toJsonElement(result))
                        })
                    }
                }
            } catch (_: CancellationException) {
                if (reqId != null) activeJobs.remove(reqId)
            } catch (t: Throwable) {
                if (reqId != null) {
                    activeJobs.remove(reqId)
                    writeJson(JsonObject().apply {
                        addProperty("id", reqId)
                        addProperty("success", false)
                        addProperty("error", t.message ?: t.javaClass.simpleName)
                    })
                }
            }
        }
    }
    scope.cancel()
    exitProcess(0)
}
