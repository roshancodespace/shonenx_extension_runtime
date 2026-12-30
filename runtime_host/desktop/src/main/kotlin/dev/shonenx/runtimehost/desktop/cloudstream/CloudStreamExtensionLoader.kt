package dev.shonenx.runtimehost.desktop.cloudstream

import android.app.Application
import android.content.Context
import dev.shonenx.runtimehost.desktop.ChildFirstURLClassLoader
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonObject
import com.lagradost.cloudstream3.*
import com.lagradost.cloudstream3.plugins.BasePlugin
import com.lagradost.cloudstream3.plugins.Plugin
import com.lagradost.cloudstream3.utils.extractorApis
import eu.kanade.tachiyomi.network.NetworkHelper
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.addSingletonFactory
import uy.kohesive.injekt.api.get
import java.io.File
import java.lang.reflect.Modifier
import java.net.URLClassLoader
import java.util.Collections
import java.util.IdentityHashMap
import java.util.concurrent.ConcurrentHashMap
import java.util.zip.ZipFile

object CloudStreamExtensionLoader {
    private data class PluginManifest(
        val pluginClassName: String,
        val version: String,
        val iconUrl: String?,
    )

    private data class ApiRegistration(
        val id: String,
        val api: MainAPI,
        val className: String,
        val version: String,
        val jarName: String,
        val iconUrl: String?,
    )

    private data class LoadedPluginRecord(
        val jarPath: String,
        val folderPath: String,
        val jarName: String,
        val lastModified: Long,
        val fileLength: Long,
        val tempJar: File,
        val classLoader: URLClassLoader,
        val pluginInstance: BasePlugin?,
        val apis: List<ApiRegistration>,
    )

    private data class JarLoadOutcome(
        val record: LoadedPluginRecord? = null,
        val timedOut: Boolean = false,
    )

    private data class PluginInvocationResult(
        val pluginInstance: BasePlugin?,
        val apis: List<MainAPI>,
        val loadAttempted: Boolean,
        val loadSucceeded: Boolean,
    )

    private const val JAR_LOAD_TIMEOUT_MS = 20_000L
    private const val PLUGIN_LOAD_TIMEOUT_MS = 10_000L

    private val NON_EXTENSION_PACKAGE_PREFIXES = listOf(
        "kotlin.",
        "kotlinx.",
        "java.",
        "javax.",
        "android.",
        "androidx.",
        "com.lagradost.cloudstream3.",
        "com.google.",
        "com.fasterxml.",
        "okhttp3.",
        "okio.",
        "org.jsoup.",
        "org.json.",
        "org.jetbrains.",
    )

    val loadedMap = ConcurrentHashMap<String, MainAPI>()
    private val loadedPlugins = ConcurrentHashMap<String, LoadedPluginRecord>()
    private val scanMutex = Mutex()
    private val gson = Gson()
    private val hostApplication by lazy { Application() }
    private val hostActivity by lazy { androidx.appcompat.app.AppCompatActivity() }

    @Volatile
    private var initialized = false

    fun initialize() {
        if (initialized) return

        try {
            val app = hostApplication
            val activity = hostActivity
            CloudStreamApp.context = activity
            AcraApplication.context = activity
            try {
                com.lagradost.cloudstream3.utils.DataStore.init(activity)
            } catch (_: Throwable) {
            }

            try {
                Injekt.addSingletonFactory<Application> { app }
            } catch (_: Throwable) {
            }
            try {
                Injekt.addSingletonFactory<Context> { activity }
            } catch (_: Throwable) {
            }
            try {
                Injekt.addSingletonFactory { NetworkHelper(activity) }
            } catch (_: Throwable) {
            }
            try {
                Injekt.addSingletonFactory<okhttp3.OkHttpClient> { Injekt.get<NetworkHelper>().client }
            } catch (_: Throwable) {
            }
            try {
                Injekt.addSingletonFactory<Json> {
                    Json {
                        ignoreUnknownKeys = true
                        explicitNulls = false
                    }
                }
            } catch (_: Throwable) {
            }
        } catch (e: Throwable) {
            System.err.println("CloudStream initialize error: ${e.message}")
        }
        initialized = true
        System.err.println("CloudStream Runtime initialized!")
    }

    suspend fun loadExtensions(folderPath: String): String = scanMutex.withLock {
        initialize()
        val folder = File(folderPath)
        val canonicalFolder = normalizePath(folder)

        if (!folder.exists() || !folder.isDirectory) {
            unloadMissingOrRemoved(canonicalFolder, emptySet())
            return "[]"
        }

        val jarFiles = folder.listFiles { file ->
            file.isFile && file.extension.equals("jar", ignoreCase = true)
        }?.sortedBy { it.name.lowercase() }.orEmpty()

        val activeJarPaths = jarFiles.mapTo(HashSet()) { normalizePath(it) }
        unloadMissingOrRemoved(canonicalFolder, activeJarPaths)

        val jsonArray = JsonArray()
        val seenIds = HashSet<String>()

        for (jar in jarFiles) {
            val jarPath = normalizePath(jar)
            val lastModified = jar.lastModified()
            val fileLength = jar.length()

            val existing = loadedPlugins[jarPath]
            val record = if (
                existing != null &&
                existing.lastModified == lastModified &&
                existing.fileLength == fileLength
            ) {
                existing
            } else {
                if (existing != null) {
                    System.err.println("[CS] Reloading updated JAR: ${jar.name}")
                    unloadRecord(existing)
                }
                loadJarWithTimeout(jar, jarPath, canonicalFolder, lastModified, fileLength)
            }

            if (record != null) {
                loadedPlugins[jarPath] = record
                for (reg in record.apis) {
                    if (seenIds.add(reg.id)) {
                        loadedMap[reg.id] = reg.api
                        jsonArray.add(buildApiJson(reg))
                    }
                }
            }
        }

        val finalJson = gson.toJson(jsonArray)
        System.err.println("[CS] Scan complete. Found ${jsonArray.size()} providers.")
        return finalJson
    }

    suspend fun unloadPlugin(apiName: String, jarName: String = ""): Boolean = scanMutex.withLock {
        var removed = false

        val normalizedJarName = jarName.trim().removeSuffix(".jar").removeSuffix(".cs3")
        if (normalizedJarName.isNotEmpty()) {
            val matchingRecords = loadedPlugins.values.filter { record ->
                record.jarName.equals(normalizedJarName, ignoreCase = true) ||
                    File(record.jarPath).name.equals(jarName.trim(), ignoreCase = true)
            }
            for (record in matchingRecords) {
                unloadRecord(record)
                removed = true
            }
        }

        val trimmedApi = apiName.trim()
        if (trimmedApi.isNotEmpty()) {
            val stripped = trimmedApi.removePrefix("cs_")
            val matchingByApi = loadedPlugins.values.filter { record ->
                record.apis.any { reg ->
                    reg.id.equals(trimmedApi, ignoreCase = true) ||
                        reg.api.name.equals(trimmedApi, ignoreCase = true) ||
                        reg.api.name.equals(stripped, ignoreCase = true)
                }
            }
            for (record in matchingByApi) {
                unloadRecord(record)
                removed = true
            }

            loadedMap.entries.removeIf { (id, api) ->
                val match = id.equals(trimmedApi, ignoreCase = true) ||
                    api.name.equals(trimmedApi, ignoreCase = true) ||
                    api.name.equals(stripped, ignoreCase = true)
                if (match) removed = true
                match
            }
            synchronized(APIHolder.apis) {
                APIHolder.apis.removeIf { api ->
                    val apiId = makeApiId(api.name)
                    val match = apiId.equals(trimmedApi, ignoreCase = true) ||
                        api.name.equals(trimmedApi, ignoreCase = true) ||
                        api.name.equals(stripped, ignoreCase = true)
                    if (match) removed = true
                    match
                }
            }
            synchronized(APIHolder.allProviders) {
                APIHolder.allProviders.removeIf { api ->
                    val apiId = makeApiId(api.name)
                    apiId.equals(trimmedApi, ignoreCase = true) ||
                        api.name.equals(trimmedApi, ignoreCase = true) ||
                        api.name.equals(stripped, ignoreCase = true)
                }
            }
        }

        removed
    }

    private fun loadJarWithTimeout(
        jar: File,
        jarPath: String,
        folderPath: String,
        lastModified: Long,
        fileLength: Long,
    ): LoadedPluginRecord? {
        System.err.println("[CS] Scanning: ${jar.name}")

        var outcome = JarLoadOutcome()
        var tempJarRef: File? = null
        var classLoaderRef: URLClassLoader? = null

        val jarProcessThread = Thread {
            try {
                val manifest = readManifest(jar)
                if (manifest == null) {
                    System.err.println("  [CS] Skipped ${jar.name}: no manifest.json or plugins.manifest found")
                    return@Thread
                }
                System.err.println("  [CS] Manifest: pluginClassName='${manifest.pluginClassName}' version='${manifest.version}'")

                val tempJar = File.createTempFile("cs_ext_", ".jar").apply { deleteOnExit() }
                tempJarRef = tempJar
                jar.copyTo(tempJar, overwrite = true)

                val classLoader = ChildFirstURLClassLoader(
                    arrayOf(tempJar.toURI().toURL()),
                    CloudStreamExtensionLoader::class.java.classLoader,
                )
                classLoaderRef = classLoader

                val jarName = jar.nameWithoutExtension
                val registrations = mutableListOf<ApiRegistration>()
                val registeredApiIds = HashSet<String>()
                var loadedPluginInstance: BasePlugin? = null
                var pluginLoadSucceeded = false
                var shouldFallbackScan = manifest.pluginClassName.isEmpty()

                if (manifest.pluginClassName.isNotEmpty()) {
                    val pluginClass = try {
                        Class.forName(manifest.pluginClassName, false, classLoader)
                    } catch (e: Throwable) {
                        System.err.println("  [CS] Could not load pluginClass '${manifest.pluginClassName}': ${e.javaClass.simpleName}: ${e.message}")
                        null
                    }

                    if (pluginClass != null) {
                        val invocation = loadFromEntryPoint(pluginClass, manifest.pluginClassName, jarPath)
                        loadedPluginInstance = invocation.pluginInstance
                        pluginLoadSucceeded = invocation.loadSucceeded
                        for (api in invocation.apis) {
                            val reg = registerLoadedApi(
                                apiInstance = api,
                                version = manifest.version,
                                className = api.javaClass.name,
                                jarName = jarName,
                                jarPath = jarPath,
                                iconUrl = manifest.iconUrl,
                            )
                            if (registeredApiIds.add(reg.id)) {
                                registrations.add(reg)
                            }
                        }
                        shouldFallbackScan = registrations.isEmpty() && !invocation.loadSucceeded
                    } else {
                        shouldFallbackScan = true
                    }
                }

                if (shouldFallbackScan) {
                    val fallbackApis = findMainApisInJar(jar, classLoader, jarPath)
                    for (api in fallbackApis) {
                        val reg = registerLoadedApi(
                            apiInstance = api,
                            version = manifest.version,
                            className = api.javaClass.name,
                            jarName = jarName,
                            jarPath = jarPath,
                            iconUrl = manifest.iconUrl,
                        )
                        if (registeredApiIds.add(reg.id)) {
                            registrations.add(reg)
                        }
                    }
                    if (registrations.isEmpty()) {
                        System.err.println("  [CS] No APIs found in ${jar.name}")
                    }
                }

                if (registrations.isEmpty() && !(loadedPluginInstance != null && pluginLoadSucceeded)) {
                    runCatching { classLoader.close() }
                    runCatching { tempJar.delete() }
                    purgeOrphanRegistrations(jarPath)
                    return@Thread
                }

                outcome = JarLoadOutcome(
                    record = LoadedPluginRecord(
                        jarPath = jarPath,
                        folderPath = folderPath,
                        jarName = jarName,
                        lastModified = lastModified,
                        fileLength = fileLength,
                        tempJar = tempJar,
                        classLoader = classLoader,
                        pluginInstance = loadedPluginInstance,
                        apis = registrations,
                    ),
                )
            } catch (e: Throwable) {
                System.err.println("  [CS] Error processing ${jar.name}: ${e.javaClass.simpleName}: ${e.message}")
                runCatching { classLoaderRef?.close() }
                runCatching { tempJarRef?.delete() }
                purgeOrphanRegistrations(jarPath)
            }
        }

        jarProcessThread.isDaemon = true
        jarProcessThread.name = "CS-Loader-${jar.name}"
        jarProcessThread.start()
        jarProcessThread.join(JAR_LOAD_TIMEOUT_MS)

        if (jarProcessThread.isAlive) {
            System.err.println("  [CS] Warning: JAR ${jar.name} HUNG during processing and was bypassed.")
            runCatching { classLoaderRef?.close() }
            runCatching { tempJarRef?.delete() }
            purgeOrphanRegistrations(jarPath)
            return null
        }

        return outcome.record
    }

    private fun readManifest(jar: File): PluginManifest? {
        return ZipFile(jar).use { zipFile ->
            val manifestEntry = zipFile.getEntry("manifest.json") ?: zipFile.getEntry("plugins.manifest")
                ?: return@use null
            val manifestContent = zipFile.getInputStream(manifestEntry).bufferedReader().use { it.readText() }
            val manifest = gson.fromJson(manifestContent, JsonObject::class.java) ?: JsonObject()
            PluginManifest(
                pluginClassName = manifest.optString("pluginClassName") ?: "",
                version = manifest.optString("version") ?: "1.0.0",
                iconUrl = manifest.optString("iconUrl"),
            )
        }
    }

    private fun loadFromEntryPoint(
        pluginClass: Class<*>,
        className: String,
        jarPath: String,
    ): PluginInvocationResult {
        val instance = instantiateClass(pluginClass)
        if (instance == null) {
            System.err.println("  [CS] Could not instantiate entry point $className")
            return PluginInvocationResult(null, emptyList(), loadAttempted = false, loadSucceeded = false)
        }

        if (instance is BasePlugin) {
            instance.filename = jarPath
            val preApis = Collections.newSetFromMap(IdentityHashMap<MainAPI, Boolean>())
            synchronized(APIHolder.apis) {
                preApis.addAll(APIHolder.apis)
            }

            var loadFailed = false
            val loadThread = Thread {
                try {
                    if (instance is Plugin) {
                        val loadMethod = try {
                            pluginClass.methods.firstOrNull {
                                it.name == "load" &&
                                    it.parameterCount == 1 &&
                                    it.parameterTypes[0].isAssignableFrom(hostActivity.javaClass)
                            }
                        } catch (_: Throwable) {
                            null
                        }

                        if (loadMethod != null) {
                            System.err.println("  [CS] Calling load(${loadMethod.parameterTypes[0].simpleName}) on $className")
                            loadMethod.invoke(instance, hostActivity)
                        } else {
                            System.err.println("  [CS] Calling load(Context) on $className")
                            instance.load(hostActivity)
                        }
                    } else {
                        System.err.println("  [CS] Calling load() on $className")
                        instance.load()
                    }
                } catch (e: Throwable) {
                    loadFailed = true
                    val cause = e.cause ?: e
                    System.err.println("  [CS] load() failed for $className: ${cause.javaClass.simpleName}: ${cause.message}")
                    cause.printStackTrace(System.err)
                }
            }
            loadThread.isDaemon = true
            loadThread.name = "CS-PluginLoad-$className"
            loadThread.start()
            loadThread.join(PLUGIN_LOAD_TIMEOUT_MS)

            if (loadThread.isAlive) {
                loadFailed = true
                System.err.println("  [CS] load() timed out after ${PLUGIN_LOAD_TIMEOUT_MS}ms for $className")
            }

            val newApis = synchronized(APIHolder.apis) {
                APIHolder.apis.filter { api ->
                    api.sourcePlugin == jarPath || !preApis.contains(api)
                }
            }

            if (newApis.isNotEmpty()) {
                System.err.println("  [CS] Plugin $className registered ${newApis.size} API(s)")
            } else if (!loadFailed) {
                System.err.println("  [CS] Plugin $className registered 0 APIs after load()")
            }

            return PluginInvocationResult(
                pluginInstance = instance,
                apis = newApis,
                loadAttempted = true,
                loadSucceeded = !loadFailed,
            )
        }

        if (instance is MainAPI) {
            return PluginInvocationResult(
                pluginInstance = null,
                apis = listOf(instance),
                loadAttempted = true,
                loadSucceeded = true,
            )
        }

        System.err.println("  [CS] Entry point $className is neither BasePlugin nor MainAPI")
        return PluginInvocationResult(null, emptyList(), loadAttempted = false, loadSucceeded = false)
    }

    private fun registerLoadedApi(
        apiInstance: MainAPI,
        version: String,
        className: String,
        jarName: String,
        jarPath: String,
        iconUrl: String?,
    ): ApiRegistration {
        if (apiInstance.sourcePlugin == null) {
            apiInstance.sourcePlugin = jarPath
        }
        synchronized(APIHolder.allProviders) {
            if (APIHolder.allProviders.none { it === apiInstance }) {
                APIHolder.allProviders.add(apiInstance)
            }
        }
        synchronized(APIHolder.apis) {
            APIHolder.addPluginMapping(apiInstance)
        }

        val idStr = makeApiId(apiInstance.name)
        System.err.println("  [CS] Found API: ${apiInstance.name}")
        return ApiRegistration(
            id = idStr,
            api = apiInstance,
            className = className,
            version = version,
            jarName = jarName,
            iconUrl = iconUrl,
        )
    }

    private fun buildApiJson(reg: ApiRegistration): JsonObject {
        return JsonObject().apply {
            addProperty("id", reg.id)
            addProperty("name", reg.api.name)
            addProperty("lang", reg.api.lang)
            addProperty("type", "anime")
            addProperty("baseUrl", reg.api.mainUrl)
            if (!reg.iconUrl.isNullOrBlank()) {
                addProperty("iconUrl", reg.iconUrl)
            }
            addProperty("isNsfw", false)
            addProperty("version", reg.version)
            addProperty("pkgName", "cloudstream.plugin")
            addProperty("className", reg.className)
            addProperty("jarName", reg.jarName)
            addProperty("hasSettings", true)
            addProperty("itemType", 1)
            addProperty("hasUpdate", false)
            addProperty("isObsolete", false)
            addProperty("isShared", false)
        }
    }

    private fun isMainApiClass(clazz: Class<*>): Boolean {
        if (clazz.isInterface || Modifier.isAbstract(clazz.modifiers)) return false
        if (BasePlugin::class.java.isAssignableFrom(clazz)) return false
        return MainAPI::class.java.isAssignableFrom(clazz)
    }

    private fun findMainApisInJar(
        jar: File,
        classLoader: URLClassLoader,
        jarPath: String,
    ): List<MainAPI> {
        val found = mutableListOf<MainAPI>()
        ZipFile(jar).use { zipFile ->
            val candidates = zipFile.entries()
                .toList()
                .filter { it.name.endsWith(".class") && !it.name.contains("$") }
            System.err.println("  [CS] Fallback scan: inspecting ${candidates.size} top-level classes in ${jar.name}")
            for (entry in candidates) {
                val className = entry.name.replace('/', '.').replace('\\', '.').removeSuffix(".class")
                if (NON_EXTENSION_PACKAGE_PREFIXES.any { className.startsWith(it) }) continue
                try {
                    val clazz = Class.forName(className, false, classLoader)
                    if (!isMainApiClass(clazz)) continue
                    System.err.println("  [CS] Candidate MainAPI class: $className")
                    val apiInstance = instantiateClass(clazz) as? MainAPI
                    if (apiInstance != null) {
                        apiInstance.sourcePlugin = jarPath
                        found.add(apiInstance)
                    } else {
                        System.err.println("    [CS] Could not instantiate MainAPI $className")
                    }
                } catch (e: Throwable) {
                    System.err.println("    [CS] Skipped $className: ${e.javaClass.simpleName}: ${e.message}")
                }
            }
        }
        return found
    }

    private fun instantiateClass(clazz: Class<*>): Any? {
        return try {
            clazz.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
        } catch (_: Throwable) {
            try {
                clazz.getDeclaredField("INSTANCE").apply { isAccessible = true }.get(null)
            } catch (_: Throwable) {
                null
            }
        }
    }

    private fun unloadMissingOrRemoved(folderPath: String, activeJarPaths: Set<String>) {
        val stale = loadedPlugins.values.filter { record ->
            !File(record.jarPath).exists() ||
                (record.folderPath == folderPath && record.jarPath !in activeJarPaths)
        }
        for (record in stale) {
            unloadRecord(record)
        }
    }

    private fun unloadRecord(record: LoadedPluginRecord) {
        loadedPlugins.remove(record.jarPath)
        try {
            record.pluginInstance?.beforeUnload()
        } catch (e: Throwable) {
            System.err.println("  [CS] beforeUnload() failed for ${record.jarName}: ${e.message}")
        }

        val apiInstances = Collections.newSetFromMap(IdentityHashMap<MainAPI, Boolean>()).apply {
            record.apis.forEach { add(it.api) }
        }
        for (reg in record.apis) {
            loadedMap.remove(reg.id, reg.api)
        }
        loadedMap.entries.removeIf { (_, api) ->
            api.sourcePlugin == record.jarPath || apiInstances.contains(api)
        }

        synchronized(APIHolder.apis) {
            APIHolder.apis.removeIf { api ->
                api.sourcePlugin == record.jarPath || apiInstances.contains(api)
            }
        }
        synchronized(APIHolder.allProviders) {
            APIHolder.allProviders.removeIf { api ->
                api.sourcePlugin == record.jarPath || apiInstances.contains(api)
            }
        }
        synchronized(extractorApis) {
            extractorApis.removeIf { extractor ->
                extractor.sourcePlugin == record.jarPath
            }
        }

        runCatching { record.classLoader.close() }
        runCatching { record.tempJar.delete() }
    }

    private fun purgeOrphanRegistrations(jarPath: String) {
        loadedMap.entries.removeIf { (_, api) -> api.sourcePlugin == jarPath }
        synchronized(APIHolder.apis) {
            APIHolder.apis.removeIf { it.sourcePlugin == jarPath }
        }
        synchronized(APIHolder.allProviders) {
            APIHolder.allProviders.removeIf { it.sourcePlugin == jarPath }
        }
        synchronized(extractorApis) {
            extractorApis.removeIf { it.sourcePlugin == jarPath }
        }
    }

    private fun resolveApi(sourceId: String): MainAPI? {
        if (sourceId.isBlank()) return null
        loadedMap[sourceId]?.let { return it }
        val normalized = sourceId.removePrefix("cs_").lowercase()
        return loadedMap.entries.firstOrNull { (key, api) ->
            key.equals(sourceId, ignoreCase = true) ||
                key.removePrefix("cs_").equals(normalized, ignoreCase = true) ||
                api.name.equals(sourceId, ignoreCase = true) ||
                api.name.replace(Regex("[^a-zA-Z0-9]"), "").lowercase() == normalized
        }?.value
    }

    private fun makeApiId(name: String): String =
        "cs_" + name.replace(Regex("[^a-zA-Z0-9]"), "").lowercase()

    private fun normalizePath(file: File): String =
        runCatching { file.canonicalPath }.getOrElse { file.absolutePath }

    private fun JsonObject.optString(key: String): String? {
        val elem = get(key) ?: return null
        if (!elem.isJsonPrimitive) return null
        return elem.asString.trim().takeIf { it.isNotEmpty() }
    }

    suspend fun search(sourceId: String, query: String, page: Int): String = withContext(Dispatchers.IO) {
        val api = resolveApi(sourceId) ?: return@withContext "{\"list\": [], \"hasNextPage\": false}"
        try {
            withTimeout(60000L) {
                val methods = CloudStreamSourceMethods(api)
                val result = methods.search(query, page)
                gson.toJson(result)
            }
        } catch (e: Throwable) {
            System.err.println("[CS-Loader] ERROR: Outer search wrapper failed for $sourceId: ${e.message}")
            e.printStackTrace()
            "{\"list\": [], \"hasNextPage\": false}"
        }
    }

    suspend fun fetchDetails(sourceId: String, url: String): String = withContext(Dispatchers.IO) {
        val api = resolveApi(sourceId) ?: return@withContext "{}"
        try {
            withTimeout(60000L) {
                val methods = CloudStreamSourceMethods(api)
                val result = methods.getDetails(url)
                gson.toJson(result)
            }
        } catch (e: Throwable) {
            "{}"
        }
    }

    suspend fun fetchVideoList(sourceId: String, url: String): String = withContext(Dispatchers.IO) {
        val api = resolveApi(sourceId) ?: return@withContext "[]"
        try {
            withTimeout(60000L) {
                val methods = CloudStreamSourceMethods(api)
                val links = methods.loadLinks(url)
                gson.toJson(links)
            }
        } catch (e: Throwable) {
            "[]"
        }
    }

    suspend fun fetchVideoListStream(sourceId: String, url: String, onLinkFound: (String) -> Unit) =
        withContext(Dispatchers.IO) {
            val api = resolveApi(sourceId) ?: return@withContext
            try {
                withTimeout(120000L) {
                    val methods = CloudStreamSourceMethods(api)
                    methods.loadLinksStream(url) { link ->
                        onLinkFound(gson.toJson(link))
                    }
                }
            } catch (e: Throwable) {
            }
        }

    fun setBaseUrl(sourceId: String, baseUrl: String): Boolean {
        val api = resolveApi(sourceId) ?: return false
        val trimmed = baseUrl.trim()
        if (trimmed.isEmpty()) return false
        api.mainUrl = trimmed
        return true
    }
}
