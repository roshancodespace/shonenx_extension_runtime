package dev.shonenx.extension_framework

import android.app.Activity
import android.content.Context
import android.os.Build
import android.os.Process
import dalvik.system.DexClassLoader
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.lang.reflect.Method
import java.util.zip.ZipFile

/**
 * Engine-agnostic Android host plugin that loads a verified runtime host APK/DEX
 * via [DexClassLoader] and dispatches extension calls over `extension_framework/host`.
 */
class ExtensionFrameworkPlugin : FlutterPlugin, ActivityAware {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private lateinit var hostChannel: MethodChannel
    private lateinit var streamChannel: EventChannel

    private var appContext: Context? = null
    private var activity: Activity? = null
    @Volatile private var runtimeBridge: Any? = null
    private var bridgeClass: Class<*>? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        hostChannel = MethodChannel(binding.binaryMessenger, "extension_framework/host")
        hostChannel.setMethodCallHandler(::onMethodCall)

        streamChannel = EventChannel(binding.binaryMessenger, "extension_framework/stream")
        streamChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                val args = arguments as? Map<*, *> ?: run {
                    events?.endOfStream()
                    return
                }
                val method = args["method"] as? String ?: ""
                val callArgs = (args["args"] as? Map<*, *>)?.mapKeys { it.key.toString() } ?: emptyMap()
                scope.launch {
                    try {
                        val res = invokeBridgeMethod(method, callArgs)
                        withContext(Dispatchers.Main) {
                            if (res is List<*>) {
                                res.forEach { item -> events?.success(item) }
                            } else if (res != null) {
                                events?.success(res)
                            }
                            events?.endOfStream()
                        }
                    } catch (t: Throwable) {
                        val root = unwrapException(t)
                        withContext(Dispatchers.Main) {
                            events?.error(
                                "RUNTIME_STREAM_ERROR",
                                root.message ?: root.javaClass.simpleName,
                                root.stackTraceToString(),
                            )
                        }
                    }
                }
            }

            override fun onCancel(arguments: Any?) {}
        })
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isLoaded" -> result.success(runtimeBridge != null)
            "loadRuntimeHost" -> {
                val path = call.argument<String>("path")
                val settings = call.argument<Map<String, Any?>>("settings") ?: emptyMap()
                if (path.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "Missing host path", null)
                    return
                }
                scope.launch {
                    try {
                        val loaded = loadHost(path, settings)
                        withContext(Dispatchers.Main) { result.success(loaded) }
                    } catch (t: Throwable) {
                        val root = unwrapException(t)
                        withContext(Dispatchers.Main) {
                            result.error(
                                "HOST_LOAD_FAILED",
                                root.message ?: root.javaClass.simpleName,
                                root.stackTraceToString(),
                            )
                        }
                    }
                }
            }

            "cancelRequest" -> {
                val token = call.argument<String>("token") ?: ""
                scope.launch {
                    val cancelled = try {
                        invokeBridgeMethod("cancelRequest", mapOf("token" to token)) as? Boolean ?: false
                    } catch (_: Throwable) {
                        false
                    }
                    withContext(Dispatchers.Main) { result.success(cancelled) }
                }
            }

            "invoke" -> {
                val method = call.argument<String>("method") ?: ""
                val args = call.argument<Map<String, Any?>>("args") ?: emptyMap()
                scope.launch {
                    try {
                        val res = invokeBridgeMethod(method, args)
                        withContext(Dispatchers.Main) { result.success(res) }
                    } catch (t: Throwable) {
                        val root = unwrapException(t)
                        withContext(Dispatchers.Main) {
                            result.error(
                                "RUNTIME_INVOKE_ERROR",
                                root.message ?: root.javaClass.simpleName,
                                root.stackTraceToString(),
                            )
                        }
                    }
                }
            }

            else -> result.notImplemented()
        }
    }

    @Synchronized
    private fun loadHost(apkPath: String, settings: Map<String, Any?>): Boolean {
        val ctx = appContext ?: return false
        // Reuse the loaded host so re-initialization can't create a second
        // DexClassLoader and duplicate the native runtime state.
        if (runtimeBridge != null) return true

        val apkFile = File(apkPath)
        if (!apkFile.exists()) return false
        apkFile.setReadOnly()

        val optDir = File(ctx.codeCacheDir, "ext_fw_dex").apply { mkdirs() }
        val librarySearchPath = extractHostNativeLibraries(apkFile, optDir)
        // Isolate runtime host from base.apk's R8-minified/versioned classes by delegating
        // only to the boot/framework classloader (android.*, java.*, etc.).
        val parentClassLoader = ctx.classLoader.parent ?: Context::class.java.classLoader
        val loader = DexClassLoader(
            apkFile.absolutePath,
            optDir.absolutePath,
            librarySearchPath,
            parentClassLoader,
        )
        val clazz = try {
            loader.loadClass("dev.shonenx.runtimehost.RuntimeBridge")
        } catch (_: ClassNotFoundException) {
            loader.loadClass("com.anymex.runtimehost.RuntimeBridge")
        }
        val instance = clazz.getField("INSTANCE").get(null)
        try {
            val logger = loader.loadClass("${clazz.name.substringBeforeLast('.')}.Logger")
            val callback = javaClass.getMethod(
                "forwardRuntimeLog", String::class.java, String::class.java, String::class.java,
            )
            logger.getMethod("setLogCallback", Any::class.java, Method::class.java)
                .invoke(null, this, callback)
        } catch (t: Throwable) {
            forwardRuntimeLog("WARNING", "AndroidHost", "Native logger unavailable: ${t.message}")
        }
        val initMethod = clazz.getMethod("initialize", Context::class.java, Map::class.java)
        initMethod.invoke(instance, activity ?: ctx, settings)

        bridgeClass = clazz
        runtimeBridge = instance
        return true
    }

    fun forwardRuntimeLog(level: String, tag: String, message: String) {
        scope.launch(Dispatchers.Main) {
            hostChannel.invokeMethod("runtimeLog", mapOf(
                "level" to level, "scope" to tag, "message" to message,
            ))
        }
    }

    private fun extractHostNativeLibraries(apkFile: File, optDir: File): String? {
        val processAbis = if (Process.is64Bit()) {
            Build.SUPPORTED_64_BIT_ABIS
        } else {
            Build.SUPPORTED_32_BIT_ABIS
        }
        return ZipFile(apkFile).use { zip ->
            val librariesByAbi = zip.entries().asSequence()
                .filter { !it.isDirectory }
                .map { it to it.name.split('/') }
                .filter { (_, path) ->
                    path.size == 3 && path[0] == "lib" &&
                        path[2].startsWith("lib") && path[2].endsWith(".so")
                }
                .groupBy({ (_, path) -> path[1] }, { (entry, _) -> entry })

            if (librariesByAbi.isEmpty()) return@use null
            val abi = processAbis.firstOrNull(librariesByAbi::containsKey)
                ?: error("Runtime host has no native libraries for ${processAbis.joinToString()}")
            val libDir = File(optDir, "native/$abi").apply { mkdirs() }
            for (entry in librariesByAbi.getValue(abi)) {
                val library = File(libDir, entry.name.substringAfterLast('/'))
                val temp = File.createTempFile("host-", ".so", libDir)
                try {
                    zip.getInputStream(entry).use { input ->
                        temp.outputStream().use { output -> input.copyTo(output) }
                    }
                    check(temp.setReadOnly()) { "Could not make ${temp.name} read-only" }
                    check(temp.renameTo(library)) { "Could not install ${library.name}" }
                } finally {
                    temp.delete()
                }
            }
            libDir.absolutePath
        }
    }

    private fun invokeBridgeMethod(methodName: String, args: Map<String, Any?>): Any? {
        val bridge = runtimeBridge ?: throw IllegalStateException("Runtime host not loaded")
        val clazz = bridgeClass ?: throw IllegalStateException("Runtime host class missing")
        val mapMethod = clazz.methods.firstOrNull {
            it.name == methodName && it.parameterCount == 1 &&
                Map::class.java.isAssignableFrom(it.parameterTypes[0])
        }
        if (mapMethod != null) {
            return mapMethod.invoke(bridge, args)
        }

        val ctx = activity ?: appContext ?: throw IllegalStateException("Android Context missing")

        fun str(key: String, default: String = ""): String = args[key]?.toString() ?: default
        fun bool(key: String, default: Boolean = false): Boolean = (args[key] as? Boolean) ?: default
        fun int(key: String, default: Int = 0): Int = (args[key] as? Number)?.toInt() ?: default
        @Suppress("UNCHECKED_CAST")
        fun mapArg(key: String): Map<String, Any?> =
            (args[key] as? Map<*, *>)?.entries?.associate { it.key.toString() to it.value } ?: emptyMap()

        fun call(name: String, vararg params: Any?): Any? {
            val method = clazz.methods.firstOrNull {
                it.name == name && it.parameterCount == params.size
            } ?: throw NoSuchMethodException("RuntimeBridge.$name(${params.size} args) not found")
            return method.invoke(bridge, *params)
        }

        return when (methodName) {
            "loadExtensions" -> {
                val path = (args["folderPath"] ?: args["path"])?.toString()?.takeIf { it.isNotBlank() }
                val engine = str("engine").lowercase()
                val combined = mutableListOf<Map<String, Any?>>()
                if (engine != "mihon") {
                    @Suppress("UNCHECKED_CAST")
                    val anime = call("getInstalledAnimeExtensions", ctx, path) as? List<Map<String, Any?>> ?: emptyList()
                    anime.forEach { combined.add(it + ("type" to "anime")) }
                }
                @Suppress("UNCHECKED_CAST")
                val manga = call("getInstalledMangaExtensions", ctx, path) as? List<Map<String, Any?>> ?: emptyList()
                manga.forEach { combined.add(it + ("type" to "manga")) }
                combined
            }
            "getPopular" -> call("aniyomiGetPopular", ctx, str("sourceId"), bool("isAnime", true), int("page", 1), args)
            "getLatestUpdates" -> call("aniyomiGetLatestUpdates", ctx, str("sourceId"), bool("isAnime", true), int("page", 1), args)
            "search" -> call(
                "aniyomiSearch",
                ctx,
                str("sourceId"),
                bool("isAnime", true),
                str("query"),
                int("page", 1),
                args["filters"] as? List<*>,
                args,
            )
            "getDetail" -> call("aniyomiGetDetail", ctx, str("sourceId"), bool("isAnime", true), mapArg("media"), args)
            "getVideoList", "aniyomiGetVideoListStream" ->
                call("aniyomiGetVideoList", ctx, str("sourceId"), bool("isAnime", true), mapArg("episode"), args)
            "getPageList" ->
                call("aniyomiGetPageList", ctx, str("sourceId"), bool("isAnime", true), mapArg("episode"), args)
            "getFilterList" -> call("aniyomiGetFilterList", ctx, str("sourceId"), bool("isAnime", true))
            "getPreference" -> call("aniyomiGetPreference", ctx, str("sourceId"), bool("isAnime", true))
            "setPreference" -> call(
                "aniyomiSavePreference",
                ctx,
                str("sourceId"),
                str("key"),
                args["action"]?.toString(),
                args["value"],
            )
            "getImageBytes" -> call("aniyomiGetImageBytes", ctx, str("sourceId"), bool("isAnime", true), str("url"))
            "kotatsuLoadExtensions" -> {
                val path = (args["folderPath"] ?: args["path"])?.toString()
                call("kotatsuLoadExtensions", ctx, path)
            }
            "kotatsuGetPopular" -> call("kotatsuGetPopular", ctx, str("sourceId"), int("page", 1))
            "kotatsuGetLatestUpdates" -> call("kotatsuGetLatestUpdates", ctx, str("sourceId"), int("page", 1))
            "kotatsuSearch" -> call("kotatsuSearch", ctx, str("sourceId"), str("query"), int("page", 1))
            "kotatsuGetDetail" -> call("kotatsuGetDetail", ctx, str("sourceId"), str("url"), str("title"), str("cover"))
            "kotatsuGetPageList" -> call("kotatsuGetPageList", ctx, str("sourceId"), str("url"), str("name"))
            "csLoadPlugin" -> call("csLoadPlugin", ctx, str("path"))
            "csGetInstalledPlugins" -> {
                val folderPath = str("folderPath")
                val existingPaths = mutableSetOf<String>()
                val existingFileNames = mutableSetOf<String>()
                if (folderPath.isNotBlank()) {
                    val dir = File(folderPath)
                    if (dir.isDirectory) {
                        dir.listFiles { f ->
                            f.isFile && (f.extension.equals("cs3", ignoreCase = true) || f.extension.equals("jar", ignoreCase = true))
                        }?.forEach { file ->
                            existingPaths.add(file.absolutePath)
                            existingFileNames.add(file.name.lowercase())
                            runCatching { call("csLoadPlugin", ctx, file.absolutePath) }
                        }
                    }
                }
                val providers = call("csGetRegisteredProviders") as? List<*> ?: return emptyList<Any>()
                providers.filter { entry ->
                    val map = entry as? Map<*, *> ?: return@filter false
                    val pluginPath = map["plugin"]?.toString()?.trim().orEmpty()
                    if (pluginPath.isEmpty()) return@filter true
                    val pluginFileName = pluginPath.substringAfterLast('/').substringAfterLast('\\').lowercase()
                    pluginPath in existingPaths ||
                        pluginFileName in existingFileNames ||
                        File(pluginPath).exists()
                }
            }
            "csUnloadPlugin" -> {
                val apiName = str("apiName").trim()
                val jarName = str("jarName").trim()
                val normalizedApiName = if (apiName.startsWith("cs_", ignoreCase = true)) {
                    apiName.substring(3).trim()
                } else {
                    apiName
                }
                val namesToUnload = linkedSetOf<String>()
                val providers = runCatching { call("csGetRegisteredProviders") as? List<*> }.getOrNull().orEmpty()
                for (entry in providers) {
                    val map = entry as? Map<*, *> ?: continue
                    val id = map["id"]?.toString()?.trim().orEmpty()
                    val name = map["name"]?.toString()?.trim().orEmpty()
                    val internalName = map["internalName"]?.toString()?.trim().orEmpty()
                    val pluginPath = map["plugin"]?.toString()?.trim().orEmpty()
                    val pluginBaseName = pluginPath
                        .substringAfterLast('/')
                        .substringAfterLast('\\')
                        .substringBeforeLast('.')

                    val matchesApi = apiName.isNotEmpty() && (
                        id.equals(apiName, ignoreCase = true) ||
                            id.equals(normalizedApiName, ignoreCase = true) ||
                            name.equals(apiName, ignoreCase = true) ||
                            name.equals(normalizedApiName, ignoreCase = true)
                        )
                    val matchesJar = jarName.isNotEmpty() && (
                        pluginBaseName.equals(jarName, ignoreCase = true) ||
                            internalName.equals(jarName, ignoreCase = true)
                        )

                    if (matchesApi || matchesJar) {
                        if (id.isNotEmpty()) namesToUnload.add(id)
                        if (name.isNotEmpty()) namesToUnload.add(name)
                    }
                }
                if (namesToUnload.isEmpty() && apiName.isNotEmpty()) {
                    namesToUnload.add(apiName)
                }
                var unloaded = false
                for (name in namesToUnload) {
                    if (runCatching { call("csUnloadPlugin", name) as? Boolean ?: false }.getOrDefault(false)) {
                        unloaded = true
                    }
                }
                unloaded
            }
            "csGetPopular", "csGetLatestUpdates" -> mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
            "csSearch" -> call("csSearch", ctx, str("query"), args["apiName"]?.toString(), int("page", 1), args)
            "csGetDetail" -> call("csGetDetail", ctx, str("apiName"), str("url"), args)
            "csGetVideoList", "csGetVideoListStream" -> call("csGetVideoList", ctx, str("apiName"), str("url"), args)
            "csSetBaseUrl", "setCookies", "setUserAgent", "clearCookies", "setDns" -> {
                val dispatchMethod = clazz.methods.firstOrNull {
                    it.name == "dispatch" && it.parameterCount == 3
                }
                if (dispatchMethod != null) {
                    runCatching { dispatchMethod.invoke(bridge, ctx, methodName, args) }.getOrDefault(true)
                } else {
                    true
                }
            }
            else -> {
                val dispatchMethod = clazz.methods.firstOrNull {
                    it.name == "dispatch" && it.parameterCount == 3
                } ?: throw NoSuchMethodException("RuntimeBridge.$methodName(Map) not found")
                dispatchMethod.invoke(bridge, ctx, methodName, args)
            }
        }
    }

    private fun unwrapException(t: Throwable): Throwable {
        var cur: Throwable = t
        while (cur is java.lang.reflect.InvocationTargetException && cur.cause != null) {
            cur = cur.cause!!
        }
        return cur
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        hostChannel.setMethodCallHandler(null)
        streamChannel.setStreamHandler(null)
        scope.cancel()
        runtimeBridge = null
        bridgeClass = null
        appContext = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }
}
