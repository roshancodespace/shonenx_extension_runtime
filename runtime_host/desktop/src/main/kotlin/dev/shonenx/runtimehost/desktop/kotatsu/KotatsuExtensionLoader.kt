@file:Suppress("DEPRECATION")
@file:OptIn(org.koitharu.kotatsu.parsers.InternalParsersApi::class)

package dev.shonenx.runtimehost.desktop.kotatsu

import dev.shonenx.runtimehost.desktop.cloudstream.CloudStreamExtensionLoader
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonObject
import okhttp3.CookieJar
import okhttp3.Cookie
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.Headers
import org.koitharu.kotatsu.parsers.MangaLoaderContext
import org.koitharu.kotatsu.parsers.MangaParser
import org.koitharu.kotatsu.parsers.bitmap.Bitmap
import org.koitharu.kotatsu.parsers.bitmap.Rect
import org.koitharu.kotatsu.parsers.config.ConfigKey
import org.koitharu.kotatsu.parsers.config.MangaSourceConfig
import org.koitharu.kotatsu.parsers.model.*
import org.koitharu.kotatsu.parsers.model.search.MangaSearchQuery
import org.koitharu.kotatsu.parsers.model.search.MangaSearchQueryCapabilities
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.io.File
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.URLClassLoader
import java.util.*
import java.util.concurrent.ConcurrentHashMap
import java.util.zip.ZipFile
import javax.imageio.ImageIO
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.withLock
import java.net.URL

class KotatsuPluginClassLoader(
    urls: Array<URL>,
    parent: ClassLoader
) : URLClassLoader(urls, parent) {

    override fun loadClass(name: String, resolve: Boolean): Class<*> {
        val shouldDelegate = name.startsWith("okhttp3.") ||
                name.startsWith("okio.") ||
                name.startsWith("kotlin.") ||
                name.startsWith("java.") ||
                name.startsWith("javax.") ||
                name.startsWith("org.jsoup.") ||
                name.startsWith("org.json.") ||
                name.startsWith("androidx.collection.")

        if (shouldDelegate) {
            return super.loadClass(name, resolve)
        }

        val loaded = findLoadedClass(name)
        if (loaded != null) {
            return loaded
        }

        return try {
            val c = findClass(name)
            if (resolve) {
                resolveClass(c)
            }
            c
        } catch (e: ClassNotFoundException) {
            super.loadClass(name, resolve)
        }
    }

    fun defineBridgeClass(name: String, bytes: ByteArray): Class<*> =
        defineClass(name, bytes, 0, bytes.size)
}

object KotatsuExtensionLoader {
    private val gson = Gson()
    val loadedParsers = ConcurrentHashMap<String, MangaParser>()
    private val classLoaders = ConcurrentHashMap<String, URLClassLoader>()
    private val scanMutex = kotlinx.coroutines.sync.Mutex()
    private var initialized = false
    private val sourceIdToClassName = ConcurrentHashMap<String, String>()

    private val bridgeLoaderContexts = ConcurrentHashMap<String, Any>()

    @JvmStatic
    fun bridgeHttpClient(): OkHttpClient = DesktopMangaLoaderContext.httpClient

    @JvmStatic
    fun bridgeCookieJar(): CookieJar = DesktopMangaLoaderContext.cookieJar

    @JvmStatic
    fun bridgeUserAgent(): String = DesktopMangaLoaderContext.getDefaultUserAgent()

    @JvmStatic
    fun bridgeConfig(source: Any?, configClassName: String): Any? {
        val loader = source?.javaClass?.classLoader ?: return null
        val configIface = loader.loadClass(configClassName)
        return java.lang.reflect.Proxy.newProxyInstance(loader, arrayOf(configIface)) { _, method, args ->
            if (method.name == "get" && args != null && args.isNotEmpty()) {
                val key = args[0]
                try {
                    key?.javaClass?.getMethod("getDefaultValue")?.invoke(key)
                } catch (_: Throwable) {
                    null
                }
            } else {
                null
            }
        }
    }

    @JvmStatic
    fun bridgeEmptyList(): List<Any> = emptyList()

    /**
     * Generates a LoaderContext subclass inside [classLoader] so parser JARs that bundle their own
     * kotatsu-parsers / kototoro-parsers API version don't clash with the host's parent classes.
     */
    private fun getOrCreateBridgeLoaderContext(
        classLoader: KotatsuPluginClassLoader,
        packagePrefix: String,
        superSimpleName: String,
        sourceSimpleName: String,
        configSimpleName: String,
        parserSimpleName: String,
    ): Any {
        val cacheKey = "${System.identityHashCode(classLoader)}:$packagePrefix"
        return bridgeLoaderContexts.getOrPut(cacheKey) {
            val bridgeInternal = "$packagePrefix/Bridge$superSimpleName"
            val bridgeName = bridgeInternal.replace('/', '.')
            val superInternal = "$packagePrefix/$superSimpleName"
            val loaderInternal = KotatsuExtensionLoader::class.java.name.replace('.', '/')
            val configBinaryName = "$packagePrefix.config.$configSimpleName".replace('/', '.')

            val cw = org.objectweb.asm.ClassWriter(
                org.objectweb.asm.ClassWriter.COMPUTE_FRAMES or org.objectweb.asm.ClassWriter.COMPUTE_MAXS
            )
            cw.visit(
                org.objectweb.asm.Opcodes.V11,
                org.objectweb.asm.Opcodes.ACC_PUBLIC,
                bridgeInternal,
                null,
                superInternal,
                null
            )

            cw.visitMethod(org.objectweb.asm.Opcodes.ACC_PUBLIC, "<init>", "()V", null, null).apply {
                visitCode()
                visitVarInsn(org.objectweb.asm.Opcodes.ALOAD, 0)
                visitMethodInsn(org.objectweb.asm.Opcodes.INVOKESPECIAL, superInternal, "<init>", "()V", false)
                visitInsn(org.objectweb.asm.Opcodes.RETURN)
                visitMaxs(1, 1)
                visitEnd()
            }

            fun delegateStatic(name: String, desc: String, targetName: String, targetDesc: String, argCount: Int) {
                cw.visitMethod(org.objectweb.asm.Opcodes.ACC_PUBLIC, name, desc, null, null).apply {
                    visitCode()
                    for (i in 1..argCount) {
                        visitVarInsn(org.objectweb.asm.Opcodes.ALOAD, i)
                    }
                    visitMethodInsn(
                        org.objectweb.asm.Opcodes.INVOKESTATIC,
                        loaderInternal,
                        targetName,
                        targetDesc,
                        false
                    )
                    val returnType = org.objectweb.asm.Type.getReturnType(desc)
                    if (returnType.sort == org.objectweb.asm.Type.OBJECT && returnType.internalName != "java/lang/Object") {
                        visitTypeInsn(org.objectweb.asm.Opcodes.CHECKCAST, returnType.internalName)
                    }
                    visitInsn(org.objectweb.asm.Opcodes.ARETURN)
                    visitMaxs(argCount + 1, argCount + 1)
                    visitEnd()
                }
            }

            delegateStatic("getHttpClient", "()Lokhttp3/OkHttpClient;", "bridgeHttpClient", "()Lokhttp3/OkHttpClient;", 0)
            delegateStatic("getCookieJar", "()Lokhttp3/CookieJar;", "bridgeCookieJar", "()Lokhttp3/CookieJar;", 0)
            delegateStatic("getDefaultUserAgent", "()Ljava/lang/String;", "bridgeUserAgent", "()Ljava/lang/String;", 0)
            delegateStatic("getParserSources", "()Ljava/util/List;", "bridgeEmptyList", "()Ljava/util/List;", 0)

            // getConfig(Source) -> bridgeConfig(source, configBinaryName)
            cw.visitMethod(
                org.objectweb.asm.Opcodes.ACC_PUBLIC,
                "getConfig",
                "(L$packagePrefix/model/$sourceSimpleName;)L$packagePrefix/config/$configSimpleName;",
                null,
                null
            ).apply {
                visitCode()
                visitVarInsn(org.objectweb.asm.Opcodes.ALOAD, 1)
                visitLdcInsn(configBinaryName)
                visitMethodInsn(
                    org.objectweb.asm.Opcodes.INVOKESTATIC,
                    loaderInternal,
                    "bridgeConfig",
                    "(Ljava/lang/Object;Ljava/lang/String;)Ljava/lang/Object;",
                    false
                )
                visitTypeInsn(org.objectweb.asm.Opcodes.CHECKCAST, "$packagePrefix/config/$configSimpleName")
                visitInsn(org.objectweb.asm.Opcodes.ARETURN)
                visitMaxs(2, 2)
                visitEnd()
            }

            fun stubNull(name: String, desc: String, maxLocals: Int = 4) {
                cw.visitMethod(org.objectweb.asm.Opcodes.ACC_PUBLIC, name, desc, null, null).apply {
                    visitCode()
                    visitInsn(org.objectweb.asm.Opcodes.ACONST_NULL)
                    visitInsn(org.objectweb.asm.Opcodes.ARETURN)
                    visitMaxs(1, maxLocals)
                    visitEnd()
                }
            }

            stubNull("createBitmap", "(II)L$packagePrefix/bitmap/Bitmap;")
            stubNull("evaluateJs", "(Ljava/lang/String;Lkotlin/coroutines/Continuation;)Ljava/lang/Object;")
            stubNull("evaluateJs", "(Ljava/lang/String;Ljava/lang/String;Lkotlin/coroutines/Continuation;)Ljava/lang/Object;")
            stubNull(
                "evaluateJs",
                "(Ljava/lang/String;Ljava/lang/String;JLkotlin/coroutines/Continuation;)Ljava/lang/Object;",
                maxLocals = 6
            )
            stubNull("newLinkResolver", "(Lokhttp3/HttpUrl;)L$packagePrefix/util/LinkResolver;")
            stubNull(
                "newParserInstance",
                "(L$packagePrefix/model/$sourceSimpleName;)L$packagePrefix/$parserSimpleName;"
            )
            stubNull("getParsers", "()L$packagePrefix/ParsersBundle;")

            cw.visitMethod(
                org.objectweb.asm.Opcodes.ACC_PUBLIC,
                "redrawImageResponse",
                "(Lokhttp3/Response;Lkotlin/jvm/functions/Function1;)Lokhttp3/Response;",
                null,
                null
            ).apply {
                visitCode()
                visitVarInsn(org.objectweb.asm.Opcodes.ALOAD, 1)
                visitInsn(org.objectweb.asm.Opcodes.ARETURN)
                visitMaxs(1, 3)
                visitEnd()
            }

            cw.visitEnd()
            val bridgeClass = classLoader.defineBridgeClass(bridgeName, cw.toByteArray())
            bridgeClass.getDeclaredConstructor().newInstance()
        }
    }

    private fun instantiateWithContext(
        clazz: Class<*>,
        ctxClass: Class<*>,
        ctx: Any,
        classLoader: URLClassLoader,
    ): MangaParser {
        val rawParser = try {
            clazz.getDeclaredConstructor(ctxClass).newInstance(ctx)
        } catch (_: NoSuchMethodException) {
            clazz.getDeclaredConstructor().newInstance()
        }
        return KotatsuMangaParserWrapper(rawParser, classLoader)
    }

    private fun instantiateParser(clazz: Class<*>, classLoader: URLClassLoader): MangaParser? {
        if (clazz.isInterface || java.lang.reflect.Modifier.isAbstract(clazz.modifiers)) return null

        val mangaParserClass = try {
            classLoader.loadClass("org.koitharu.kotatsu.parsers.MangaParser")
        } catch (_: ClassNotFoundException) {
            null
        }
        if (mangaParserClass != null && mangaParserClass.isAssignableFrom(clazz)) {
            val ctxClass = classLoader.loadClass("org.koitharu.kotatsu.parsers.MangaLoaderContext")
            val ctx: Any = if (ctxClass.isInstance(DesktopMangaLoaderContext)) {
                DesktopMangaLoaderContext
            } else if (classLoader is KotatsuPluginClassLoader) {
                getOrCreateBridgeLoaderContext(
                    classLoader = classLoader,
                    packagePrefix = "org/koitharu/kotatsu/parsers",
                    superSimpleName = "MangaLoaderContext",
                    sourceSimpleName = "MangaSource",
                    configSimpleName = "MangaSourceConfig",
                    parserSimpleName = "MangaParser",
                )
            } else {
                DesktopMangaLoaderContext
            }
            return instantiateWithContext(clazz, ctxClass, ctx, classLoader)
        }

        val contentParserClass = try {
            classLoader.loadClass("org.skepsun.kototoro.parsers.ContentParser")
        } catch (_: ClassNotFoundException) {
            null
        }
        if (contentParserClass != null && contentParserClass.isAssignableFrom(clazz) && classLoader is KotatsuPluginClassLoader) {
            val ctxClass = classLoader.loadClass("org.skepsun.kototoro.parsers.ContentLoaderContext")
            val ctx = getOrCreateBridgeLoaderContext(
                classLoader = classLoader,
                packagePrefix = "org/skepsun/kototoro/parsers",
                superSimpleName = "ContentLoaderContext",
                sourceSimpleName = "ContentSource",
                configSimpleName = "ContentSourceConfig",
                parserSimpleName = "ContentParser",
            )
            return instantiateWithContext(clazz, ctxClass, ctx, classLoader)
        }

        return null
    }

    fun getOrLoadParser(sourceId: String): MangaParser? {
        val loaded = loadedParsers[sourceId]
        if (loaded != null) return loaded

        synchronized(loadedParsers) {
            val loadedDoubleCheck = loadedParsers[sourceId]
            if (loadedDoubleCheck != null) return loadedDoubleCheck

            val className = sourceIdToClassName[sourceId] ?: return null
            for (classLoader in classLoaders.values) {
                try {
                    val clazz = classLoader.loadClass(className)
                    val parserInstance = instantiateParser(clazz, classLoader)
                    if (parserInstance != null) {
                        loadedParsers[sourceId] = parserInstance
                        System.err.println("[Kotatsu] Lazily loaded parser: ${parserInstance.source.title} ($sourceId)")
                        return parserInstance
                    }
                } catch (_: Exception) {
                }
            }
        }
        return null
    }

    fun initialize() {
        if (initialized) return
        if (System.getProperty("http.agent").isNullOrBlank()) {
            System.setProperty("http.agent", DesktopMangaLoaderContext.getDefaultUserAgent())
        }
        try {
            CloudStreamExtensionLoader.initialize()
        } catch (e: Exception) {
            System.err.println("[Kotatsu] Error initializing parent context: ${e.message}")
        }
        initialized = true
        System.err.println("[Kotatsu] Kotatsu runtime context initialized!")
    }

    class DesktopBitmap(val image: java.awt.image.BufferedImage) : Bitmap {
        override val width: Int get() = image.width
        override val height: Int get() = image.height
        override fun drawBitmap(sourceBitmap: Bitmap, src: Rect, dst: Rect) {
            val srcImg = (sourceBitmap as DesktopBitmap).image
            val g = image.createGraphics()
            g.drawImage(
                srcImg,
                dst.left, dst.top, dst.right, dst.bottom,
                src.left, src.top, src.right, src.bottom,
                null
            )
            g.dispose()
        }
    }

    object DesktopMangaLoaderContext : MangaLoaderContext() {
        override val httpClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .cookieJar(cookieJar)
                .addInterceptor { chain ->
                    val request = chain.request()
                    val host = request.url.host
                    var customUa = System.getProperty("shonenx.ua.$host")
                    if (customUa.isNullOrEmpty()) {
                        val parts = host.split(".")
                        if (parts.size >= 2) {
                            val parentDomain = parts.takeLast(2).joinToString(".")
                            customUa = System.getProperty("shonenx.ua.$parentDomain")
                        }
                    }
                    if (!customUa.isNullOrEmpty()) {
                        val newRequest = request.newBuilder()
                            .header("User-Agent", customUa)
                            .build()
                        chain.proceed(newRequest)
                    } else {
                        chain.proceed(request)
                    }
                }
                .build()
        }

        override val cookieJar: CookieJar = object : CookieJar {
            private val cookieStore = ConcurrentHashMap<String, List<Cookie>>()
            override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
                cookieStore[url.host] = cookies
            }

            override fun loadForRequest(url: HttpUrl): List<Cookie> {
                val list = mutableListOf<Cookie>()
                val memoryCookies = cookieStore[url.host]
                if (memoryCookies != null) {
                    list.addAll(memoryCookies)
                }
                try {
                    val uri = url.toUri()
                    val sharedCookies =
                        eu.kanade.tachiyomi.network.NetworkHelper.sharedCookieManager.cookieStore.get(uri)
                    sharedCookies.forEach { httpCookie ->
                        val cookieStr = "${httpCookie.name}=${httpCookie.value}"
                        val cookie = Cookie.parse(url, cookieStr)
                        if (cookie != null) {
                            if (list.none { it.name == cookie.name }) {
                                list.add(cookie)
                            }
                        }
                    }
                } catch (e: Exception) {
                    System.err.println("[Kotatsu-Desktop] Failed to load cookies from sharedCookieManager: ${e.message}")
                }
                return list
            }
        }

        override fun newParserInstance(source: MangaSource): MangaParser {
            throw UnsupportedOperationException("Context doesn't instantiate parsers directly")
        }

        override fun getParserSources(): List<MangaSource> {
            return loadedParsers.values.map { it.source }
        }

        override suspend fun evaluateJs(script: String): String? = null
        override suspend fun evaluateJs(baseUrl: String, script: String): String? = null

        override fun getConfig(source: MangaSource): MangaSourceConfig {
            return object : MangaSourceConfig {
                override fun <T> get(key: ConfigKey<T>): T {
                    return key.defaultValue
                }
            }
        }

        override fun getDefaultUserAgent(): String =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

        override fun redrawImageResponse(response: Response, redraw: (image: Bitmap) -> Bitmap): Response {
            val body = response.body ?: return response
            return try {
                val bytes = body.bytes()
                val bis = ByteArrayInputStream(bytes)
                val bufferedImage = ImageIO.read(bis) ?: return response
                val srcBitmap = DesktopBitmap(bufferedImage)
                val dstBitmap = redraw(srcBitmap) as DesktopBitmap
                val bos = ByteArrayOutputStream()
                ImageIO.write(dstBitmap.image, "png", bos)
                val newBody = ResponseBody.create(body.contentType(), bos.toByteArray())
                response.newBuilder().body(newBody).build()
            } catch (e: Exception) {
                System.err.println("[Kotatsu] Redraw image response failed: ${e.message}")
                response
            }
        }

        override fun createBitmap(width: Int, height: Int): Bitmap {
            return DesktopBitmap(
                java.awt.image.BufferedImage(
                    width,
                    height,
                    java.awt.image.BufferedImage.TYPE_INT_ARGB
                )
            )
        }
    }

    private fun getPageSize(parser: MangaParser): Int {
        return try {
            val field = parser.javaClass.getField("pageSize")
            field.get(parser) as Int
        } catch (e: Exception) {
            try {
                val field = parser.javaClass.getDeclaredField("pageSize")
                field.isAccessible = true
                field.get(parser) as Int
            } catch (e2: Exception) {
                20
            }
        }
    }

    private fun resolveScannableJar(jar: File): File {
        var hasClass = false
        var hasDex = false
        ZipFile(jar).use { zip ->
            val entries = zip.entries()
            while (entries.hasMoreElements()) {
                val name = entries.nextElement().name
                if (name.endsWith(".class")) {
                    hasClass = true
                    break
                }
                if (name.startsWith("classes") && name.endsWith(".dex")) {
                    hasDex = true
                }
            }
        }
        if (hasClass || !hasDex) return jar

        val jvmJar = File(jar.parentFile, "${jar.nameWithoutExtension}_jvm.jar")
        if (!jvmJar.exists() || jar.lastModified() > jvmJar.lastModified() || jvmJar.length() == 0L) {
            System.err.println("[Kotatsu] Converting DEX JAR ${jar.name} -> ${jvmJar.name}")
            dev.shonenx.runtimehost.desktop.PackageTools.dex2jar(jar, jvmJar)
        }
        return jvmJar
    }

    private fun findPluginJars(folder: File): List<File> {
        return folder.listFiles { file ->
            file.isFile && (file.name == "plugin.jar" ||
                file.name == "kotatsu_plugin.jar" ||
                (file.extension == "jar" &&
                    file.name.contains("kotatsu") &&
                    !file.name.endsWith("_jvm.jar")))
        }?.toList() ?: emptyList()
    }

    private fun clearLoadedState() {
        loadedParsers.clear()
        sourceIdToClassName.clear()
        bridgeLoaderContexts.clear()
        classLoaders.values.forEach { runCatching { it.close() } }
        classLoaders.clear()
    }

    suspend fun loadExtensions(folderPath: String): String {
        return scanMutex.withLock {
            initialize()
            val folder = File(folderPath)
            if (!folder.exists() || !folder.isDirectory) {
                clearLoadedState()
                return@withLock "[]"
            }

            val jars = findPluginJars(folder)
            if (jars.isEmpty()) {
                clearLoadedState()
                return@withLock "[]"
            }

            val cacheFile = File(folder, "kotatsu_extensions_cache.json")
            val cacheIsFresh = cacheFile.exists() && jars.none { it.lastModified() > cacheFile.lastModified() }
            if (cacheIsFresh) {
                try {
                    val cachedText = cacheFile.readText()
                    val parsedArray = gson.fromJson(cachedText, JsonArray::class.java)
                    if (parsedArray != null && parsedArray.size() > 0) {
                        clearLoadedState()
                        jars.forEach { jar ->
                            val scannableJar = resolveScannableJar(jar)
                            val tempJar = File.createTempFile("kotatsu_ext_", ".jar").apply { deleteOnExit() }
                            scannableJar.copyTo(tempJar, overwrite = true)
                            val classLoader = KotatsuPluginClassLoader(
                                arrayOf(tempJar.toURI().toURL()),
                                KotatsuExtensionLoader::class.java.classLoader
                            )
                            classLoaders[jar.absolutePath] = classLoader
                        }

                        for (elem in parsedArray) {
                            val obj = elem.asJsonObject
                            val idStr = obj.get("id")?.asString
                            val className = obj.get("className")?.asString
                            if (idStr != null && className != null) {
                                sourceIdToClassName[idStr] = className
                            }
                        }
                        System.err.println("[Kotatsu] Loaded ${parsedArray.size()} sources from cache.")
                        return@withLock cachedText
                    }
                } catch (e: Exception) {
                    System.err.println("[Kotatsu] Failed to load cache: ${e.message}. Rescanning...")
                }
            }

            clearLoadedState()
            val jsonArray = JsonArray()
            var lastError: Throwable? = null
            var totalClassErrors = 0

            jars.forEach { jar ->
                System.err.println("[Kotatsu] Scanning JAR: ${jar.name}")

                val scannableJar = resolveScannableJar(jar)
                val tempJar = File.createTempFile("kotatsu_ext_", ".jar").apply { deleteOnExit() }
                scannableJar.copyTo(tempJar, overwrite = true)
                val classLoader = KotatsuPluginClassLoader(
                    arrayOf(tempJar.toURI().toURL()),
                    KotatsuExtensionLoader::class.java.classLoader
                )

                var errorCount = 0
                val maxErrorsToLog = 5
                ZipFile(scannableJar).use { zipFile ->
                    for (entry in zipFile.entries()) {
                        if (entry.name.endsWith(".class") && !entry.name.contains("$")) {
                            val className = entry.name.replace('/', '.').replace('\\', '.').removeSuffix(".class")
                            try {
                                val clazz = Class.forName(className, false, classLoader)
                                val parserInstance = instantiateParser(clazz, classLoader)
                                if (parserInstance != null) {
                                    val source = parserInstance.source
                                    val idStr = "kotatsu_" + source.name.replace(Regex("[^a-zA-Z0-9]"), "").lowercase()
                                    loadedParsers[idStr] = parserInstance
                                    sourceIdToClassName[idStr] = className

                                    val cleanDomain = try {
                                        parserInstance.domain
                                            .replace("https://", "")
                                            .replace("http://", "")
                                            .split("/")[0]
                                    } catch (_: Exception) {
                                        ""
                                    }
                                    val iconUrl = if (cleanDomain.isNotEmpty()) {
                                        "https://www.google.com/s2/favicons?sz=128&domain=$cleanDomain"
                                    } else {
                                        "https://raw.githubusercontent.com/KotatsuApp/Kotatsu/devel/metadata/en-US/icon.png"
                                    }

                                    val extObj = JsonObject().apply {
                                        addProperty("id", idStr)
                                        addProperty("name", source.title)
                                        addProperty("lang", source.locale.ifEmpty { "all" })
                                        addProperty("type", "manga")
                                        addProperty("baseUrl", parserInstance.domain)
                                        addProperty("iconUrl", iconUrl)
                                        addProperty("isNsfw", source.contentType == ContentType.HENTAI)
                                        addProperty("version", "1.0.0")
                                        addProperty("pkgName", "kotatsu.plugin")
                                        addProperty("className", className)
                                        addProperty("itemType", 0)
                                        addProperty("hasUpdate", false)
                                        addProperty("isObsolete", false)
                                        addProperty("isShared", false)
                                    }
                                    jsonArray.add(extObj)
                                }
                            } catch (e: Throwable) {
                                errorCount++
                                totalClassErrors++
                                val realEx =
                                    if (e is java.lang.reflect.InvocationTargetException) (e.targetException ?: e) else e
                                if (lastError == null) lastError = realEx
                                if (errorCount <= maxErrorsToLog) {
                                    System.err.println("  [Kotatsu] Failed to load/verify class $className: ${realEx.message} (${realEx.javaClass.name})")
                                    realEx.printStackTrace(System.err)
                                }
                            }
                        }
                    }
                }
                if (errorCount > maxErrorsToLog) {
                    System.err.println("  [Kotatsu] ... and ${errorCount - maxErrorsToLog} more class loading/instantiation errors omitted.")
                }
                classLoaders[jar.absolutePath] = classLoader
            }

            if (jsonArray.size() == 0 && totalClassErrors > 0) {
                throw IllegalStateException(
                    "Failed to load Kotatsu parsers ($totalClassErrors error(s)): " +
                        "${lastError?.javaClass?.simpleName}: ${lastError?.message}"
                )
            }

            val finalJson = gson.toJson(jsonArray)
            System.err.println("[Kotatsu] Scan complete. Found ${jsonArray.size()} sources.")

            if (jsonArray.size() > 0) {
                try {
                    cacheFile.writeText(finalJson)
                    System.err.println("[Kotatsu] Saved cache to ${cacheFile.absolutePath}")
                } catch (e: Exception) {
                    System.err.println("[Kotatsu] Failed to save cache: ${e.message}")
                }
            }

            finalJson
        }
    }

    private fun pickSortOrder(parser: MangaParser, vararg preferred: SortOrder): SortOrder {
        val available = parser.availableSortOrders
        for (order in preferred) {
            if (order in available) return order
        }
        return available.firstOrNull() ?: preferred.first()
    }

    suspend fun getPopular(sourceId: String, page: Int): String = withContext(Dispatchers.IO) {
        val parser = getOrLoadParser(sourceId)
            ?: throw IllegalStateException("Kotatsu parser '$sourceId' is not loaded")
        val offset = (page - 1) * getPageSize(parser)
        val sort = pickSortOrder(parser, SortOrder.POPULARITY, SortOrder.UPDATED)
        val list = parser.getList(offset, sort, MangaListFilter.EMPTY)
        val mappedList = list.map { m ->
            mapOf(
                "title" to m.title,
                "url" to m.url,
                "cover" to m.coverUrl
            )
        }
        gson.toJson(mapOf("list" to mappedList, "hasNextPage" to list.isNotEmpty()))
    }

    suspend fun getLatestUpdates(sourceId: String, page: Int): String = withContext(Dispatchers.IO) {
        val parser = getOrLoadParser(sourceId)
            ?: throw IllegalStateException("Kotatsu parser '$sourceId' is not loaded")
        val offset = (page - 1) * getPageSize(parser)
        val sort = pickSortOrder(parser, SortOrder.UPDATED, SortOrder.NEWEST, SortOrder.POPULARITY)
        val list = parser.getList(offset, sort, MangaListFilter.EMPTY)
        val mappedList = list.map { m ->
            mapOf(
                "title" to m.title,
                "url" to m.url,
                "cover" to m.coverUrl
            )
        }
        gson.toJson(mapOf("list" to mappedList, "hasNextPage" to list.isNotEmpty()))
    }

    suspend fun search(sourceId: String, query: String, page: Int): String = withContext(Dispatchers.IO) {
        val parser = getOrLoadParser(sourceId)
            ?: throw IllegalStateException("Kotatsu parser '$sourceId' is not loaded")
        val offset = (page - 1) * getPageSize(parser)
        val filter = MangaListFilter(query = query)
        val sort = pickSortOrder(parser, SortOrder.RELEVANCE, SortOrder.POPULARITY, SortOrder.UPDATED)
        val list = parser.getList(offset, sort, filter)
        val mappedList = list.map { m ->
            mapOf(
                "title" to m.title,
                "url" to m.url,
                "cover" to m.coverUrl
            )
        }
        gson.toJson(mapOf("list" to mappedList, "hasNextPage" to list.isNotEmpty()))
    }

    suspend fun getDetails(sourceId: String, url: String, title: String, cover: String): String =
        withContext(Dispatchers.IO) {
            val parser = getOrLoadParser(sourceId)
                ?: throw IllegalStateException("Kotatsu parser '$sourceId' is not loaded")
            val dummyManga = Manga(
                id = 0L,
                title = title,
                altTitles = emptySet(),
                url = url,
                publicUrl = "",
                rating = 0f,
                contentRating = null,
                coverUrl = cover,
                tags = emptySet(),
                state = null,
                authors = emptySet(),
                source = parser.source
            )
            val details = parser.getDetails(dummyManga)
            val chapters = details.chapters.orEmpty().reversed()
            val mappedChapters = chapters.map { ch ->
                val chNum = ch.number
                mapOf(
                    "name" to (ch.title ?: "Chapter $chNum"),
                    "url" to ch.url,
                    "chapter_number" to chNum,
                    "episode_number" to chNum,
                    "date_upload" to ch.uploadDate,
                    "scanlator" to (ch.scanlator ?: "")
                )
            }

            val statusVal = when (details.state) {
                MangaState.ONGOING -> 1
                MangaState.FINISHED -> 2
                else -> 0
            }

            val detailsMap = mapOf(
                "title" to details.title,
                "url" to details.url,
                "cover" to (details.largeCoverUrl ?: details.coverUrl ?: cover),
                "description" to (details.description ?: ""),
                "author" to (details.authors.firstOrNull() ?: ""),
                "artist" to "",
                "genre" to details.tags.map { it.title },
                "status" to statusVal,
                "episodes" to mappedChapters
            )
            gson.toJson(detailsMap)
        }

    suspend fun getPageList(sourceId: String, url: String, name: String): String = withContext(Dispatchers.IO) {
        val parser = getOrLoadParser(sourceId)
            ?: throw IllegalStateException("Kotatsu parser '$sourceId' is not loaded")
        val dummyChapter = MangaChapter(
            id = 0L,
            title = name,
            number = 0f,
            volume = 0,
            url = url,
            scanlator = null,
            uploadDate = 0L,
            branch = null,
            source = parser.source
        )
        val pages = parser.getPages(dummyChapter)
        val pageUrls = coroutineScope {
            pages.map { page ->
                async {
                    try {
                        parser.getPageUrl(page)
                    } catch (_: Exception) {
                        page.url
                    }
                }
            }.awaitAll()
        }

        val headers = try {
            parser.getRequestHeaders().names().associateWith { parser.getRequestHeaders()[it] ?: "" }
        } catch (_: Exception) {
            emptyMap<String, String>()
        }

        val resultList = pageUrls.map { pUrl ->
            mapOf(
                "url" to pUrl,
                "headers" to headers
            )
        }
        gson.toJson(resultList)
    }
}

class KotatsuMangaParserWrapper(
    val rawParser: Any,
    val childClassLoader: ClassLoader
) : MangaParser {

    override fun intercept(chain: okhttp3.Interceptor.Chain): okhttp3.Response {
        return try {
            val interceptMethod = rawParser.javaClass.getMethod("intercept", okhttp3.Interceptor.Chain::class.java)
            interceptMethod.invoke(rawParser, chain) as okhttp3.Response
        } catch (e: Exception) {
            chain.proceed(chain.request())
        }
    }

    override val source: MangaSource by lazy {
        val rawSource = rawParser.javaClass.getMethod("getSource").invoke(rawParser)
        val name = try {
            rawSource.javaClass.getMethod("getName").invoke(rawSource) as String
        } catch (e: Exception) {
            try {
                rawSource.javaClass.getMethod("name").invoke(rawSource) as String
            } catch (ex: Exception) {
                rawSource.toString()
            }
        }
        val title = try {
            rawSource.javaClass.getMethod("getTitle").invoke(rawSource) as String
        } catch (e: Exception) {
            name
        }
        val locale = try {
            rawSource.javaClass.getMethod("getLocale").invoke(rawSource) as String
        } catch (e: Exception) {
            ""
        }
        val isBroken = try {
            rawSource.javaClass.getMethod("isBroken").invoke(rawSource) as Boolean
        } catch (e: Exception) {
            false
        }
        val contentTypeVal = try {
            val rawContentType = rawSource.javaClass.getMethod("getContentType").invoke(rawSource)
            val ctName = rawContentType.javaClass.getMethod("name").invoke(rawContentType) as String
            runCatching { ContentType.valueOf(ctName) }.getOrDefault(ContentType.OTHER)
        } catch (e: Exception) {
            ContentType.OTHER
        }

        object : MangaSource {
            override val name: String = name
            override val title: String = title
            override val locale: String = locale
            override val isBroken: Boolean = isBroken
            override val contentType: ContentType = contentTypeVal
        }
    }

    override val availableSortOrders: Set<SortOrder> by lazy {
        try {
            val rawSet = rawParser.javaClass.getMethod("getAvailableSortOrders").invoke(rawParser) as Set<*>
            rawSet.mapNotNull { rawOrder ->
                val name = rawOrder?.javaClass?.getMethod("name")?.invoke(rawOrder) as? String ?: return@mapNotNull null
                runCatching { SortOrder.valueOf(name) }.getOrNull()
            }.toSet().ifEmpty { setOf(SortOrder.POPULARITY) }
        } catch (e: Exception) {
            setOf(SortOrder.POPULARITY)
        }
    }

    override val searchQueryCapabilities: MangaSearchQueryCapabilities
        get() = throw UnsupportedOperationException()

    override val filterCapabilities: MangaListFilterCapabilities by lazy {
        try {
            val rawCap = rawParser.javaClass.getMethod("getFilterCapabilities").invoke(rawParser)
            val isMultipleTagsSupported = getFieldValue(rawCap, "isMultipleTagsSupported") as? Boolean ?: false
            val isTagsExclusionSupported = getFieldValue(rawCap, "isTagsExclusionSupported") as? Boolean ?: false
            val isSearchSupported = getFieldValue(rawCap, "isSearchSupported") as? Boolean ?: false
            val isSearchWithFiltersSupported =
                getFieldValue(rawCap, "isSearchWithFiltersSupported") as? Boolean ?: false
            val isYearSupported = getFieldValue(rawCap, "isYearSupported") as? Boolean ?: false
            val isYearRangeSupported = getFieldValue(rawCap, "isYearRangeSupported") as? Boolean ?: false
            val isOriginalLocaleSupported = getFieldValue(rawCap, "isOriginalLocaleSupported") as? Boolean ?: false
            val isAuthorSearchSupported = getFieldValue(rawCap, "isAuthorSearchSupported") as? Boolean ?: false

            MangaListFilterCapabilities(
                isMultipleTagsSupported = isMultipleTagsSupported,
                isTagsExclusionSupported = isTagsExclusionSupported,
                isSearchSupported = isSearchSupported,
                isSearchWithFiltersSupported = isSearchWithFiltersSupported,
                isYearSupported = isYearSupported,
                isYearRangeSupported = isYearRangeSupported,
                isOriginalLocaleSupported = isOriginalLocaleSupported,
                isAuthorSearchSupported = isAuthorSearchSupported
            )
        } catch (e: Exception) {
            MangaListFilterCapabilities(isSearchSupported = true)
        }
    }

    override val config: MangaSourceConfig
        get() {
            return object : MangaSourceConfig {
                override fun <T> get(key: ConfigKey<T>): T {
                    return key.defaultValue
                }
            }
        }

    override val configKeyDomain: ConfigKey.Domain
        get() = throw UnsupportedOperationException()

    override val domain: String
        get() = rawParser.javaClass.getMethod("getDomain").invoke(rawParser) as String

    override suspend fun getList(query: MangaSearchQuery): List<Manga> {
        return emptyList()
    }

    private fun loadAnyClass(vararg names: String): Class<*> {
        for (name in names) {
            try {
                return childClassLoader.loadClass(name)
            } catch (_: ClassNotFoundException) {
            }
        }
        throw ClassNotFoundException(names.joinToString(" or "))
    }

    override suspend fun getList(offset: Int, order: SortOrder, filter: MangaListFilter): List<Manga> {
        val childSortOrderClass = loadAnyClass(
            "org.koitharu.kotatsu.parsers.model.SortOrder",
            "org.skepsun.kototoro.parsers.model.SortOrder",
        )
        val childOrder = childSortOrderClass.getMethod("valueOf", String::class.java).invoke(null, order.name)

        val filterClass = loadAnyClass(
            "org.koitharu.kotatsu.parsers.model.MangaListFilter",
            "org.skepsun.kototoro.parsers.model.ContentListFilter",
        )
        val emptySet = emptySet<Any>()
        val filterConstructor = filterClass.getConstructor(
            String::class.java,
            Set::class.java,
            Set::class.java,
            java.util.Locale::class.java,
            java.util.Locale::class.java,
            Set::class.java,
            Set::class.java,
            Set::class.java,
            Set::class.java,
            Int::class.javaPrimitiveType,
            Int::class.javaPrimitiveType,
            Int::class.javaPrimitiveType,
            String::class.java
        )
        val childFilter = filterConstructor.newInstance(
            filter.query,
            emptySet,
            emptySet,
            null,
            null,
            emptySet,
            emptySet,
            emptySet,
            emptySet,
            -1,
            -1,
            -1,
            null
        )

        val getListMethod = rawParser.javaClass.methods.first { m ->
            m.name == "getList" && m.parameterTypes.size == 4 && m.parameterTypes[0] == Int::class.javaPrimitiveType
        }

        val rawResult = invokeSuspendMethod(getListMethod, rawParser, offset, childOrder, childFilter) as List<*>
        return rawResult.map { mapChildMangaToParent(it!!) }
    }

    override suspend fun getDetails(manga: Manga): Manga {
        val childManga = mapParentMangaToChild(manga)
        val getDetailsMethod = rawParser.javaClass.methods.first { m ->
            m.name == "getDetails" && m.parameterTypes.size == 2
        }
        val rawResult = invokeSuspendMethod(getDetailsMethod, rawParser, childManga)
        return mapChildMangaToParent(rawResult!!)
    }

    override suspend fun getPages(chapter: MangaChapter): List<MangaPage> {
        val childChapter = mapParentChapterToChild(chapter)
        val getPagesMethod = rawParser.javaClass.methods.first { m ->
            m.name == "getPages" && m.parameterTypes.size == 2
        }
        val rawResult = invokeSuspendMethod(getPagesMethod, rawParser, childChapter) as List<*>
        return rawResult.map { mapChildPageToParent(it!!) }
    }

    override suspend fun getPageUrl(page: MangaPage): String {
        val childPage = mapParentPageToChild(page)
        val getPageUrlMethod = rawParser.javaClass.methods.first { m ->
            m.name == "getPageUrl" && m.parameterTypes.size == 2
        }
        return invokeSuspendMethod(getPageUrlMethod, rawParser, childPage) as String
    }

    override suspend fun getFilterOptions(): MangaListFilterOptions {
        return MangaListFilterOptions(availableTags = emptySet())
    }

    override suspend fun getFavicons(): Favicons {
        return Favicons.EMPTY
    }

    override fun onCreateConfig(keys: MutableCollection<ConfigKey<*>>) {}

    override suspend fun getRelatedManga(seed: Manga): List<Manga> {
        return emptyList()
    }

    override fun getRequestHeaders(): Headers {
        return try {
            val method = rawParser.javaClass.getMethod("getRequestHeaders")
            method.invoke(rawParser) as Headers
        } catch (e: Exception) {
            Headers.Builder().build()
        }
    }

    override suspend fun resolveLink(link: HttpUrl): Manga? {
        val getResolveLinkMethod = rawParser.javaClass.methods.firstOrNull { m ->
            m.name == "resolveLink" && m.parameterTypes.size == 2 && m.parameterTypes[0] == HttpUrl::class.java
        } ?: return null
        val rawResult = invokeSuspendMethod(getResolveLinkMethod, rawParser, link) ?: return null
        return mapChildMangaToParent(rawResult)
    }

    private fun getFieldValue(obj: Any?, fieldName: String): Any? {
        if (obj == null) return null
        return try {
            val field = obj.javaClass.getDeclaredField(fieldName)
            field.isAccessible = true
            field.get(obj)
        } catch (e: Exception) {
            val getterName = "get" + fieldName.replaceFirstChar { it.uppercase() }
            try {
                val method = obj.javaClass.getMethod(getterName)
                method.invoke(obj)
            } catch (ex: Exception) {
                null
            }
        }
    }

    private fun mapChildMangaToParent(childManga: Any): Manga {
        val id = getFieldValue(childManga, "id") as Long
        val title = getFieldValue(childManga, "title") as String
        val altTitles =
            (getFieldValue(childManga, "altTitles") as? Set<*>)?.map { it.toString() }?.toSet() ?: emptySet()
        val url = getFieldValue(childManga, "url") as String
        val publicUrl = getFieldValue(childManga, "publicUrl") as? String ?: ""
        val rating = (getFieldValue(childManga, "rating") as? Number)?.toFloat() ?: 0f

        val rawContentRating = getFieldValue(childManga, "contentRating")
        val contentRatingVal = if (rawContentRating != null) {
            try {
                val name = rawContentRating.javaClass.getMethod("name").invoke(rawContentRating) as String
                ContentRating.valueOf(name)
            } catch (e: Exception) {
                null
            }
        } else null

        val coverUrl = getFieldValue(childManga, "coverUrl") as? String

        val rawTags = (getFieldValue(childManga, "tags") as? Set<*>) ?: emptySet<Any>()
        val tagsVal = rawTags.mapNotNull { t ->
            val tId = getFieldValue(t, "key") as? String ?: getFieldValue(t, "id") as? String ?: return@mapNotNull null
            val tTitle = getFieldValue(t, "title") as? String ?: return@mapNotNull null
            MangaTag(title = tTitle, key = tId, source = this.source)
        }.toSet()

        val rawState = getFieldValue(childManga, "state")
        val stateVal = if (rawState != null) {
            try {
                val name = rawState.javaClass.getMethod("name").invoke(rawState) as String
                MangaState.valueOf(name)
            } catch (e: Exception) {
                null
            }
        } else null

        val authors = (getFieldValue(childManga, "authors") as? Set<*>)?.map { it.toString() }?.toSet() ?: emptySet()
        val largeCoverUrl = getFieldValue(childManga, "largeCoverUrl") as? String
        val description = getFieldValue(childManga, "description") as? String

        val rawChapters = getFieldValue(childManga, "chapters") as? List<*>
        val chaptersVal = rawChapters?.map { ch ->
            mapChildChapterToParent(ch!!)
        }

        return Manga(
            id = id,
            title = title,
            altTitles = altTitles,
            url = url,
            publicUrl = publicUrl,
            rating = rating,
            contentRating = contentRatingVal,
            coverUrl = coverUrl,
            tags = tagsVal,
            state = stateVal,
            authors = authors,
            largeCoverUrl = largeCoverUrl,
            description = description,
            chapters = chaptersVal,
            source = this.source
        )
    }

    private fun mapChildChapterToParent(childChapter: Any): MangaChapter {
        val id = getFieldValue(childChapter, "id") as Long
        val titleVal = getFieldValue(childChapter, "title") as? String
        val number = (getFieldValue(childChapter, "number") as? Number)?.toFloat() ?: 0f
        val volume = (getFieldValue(childChapter, "volume") as? Number)?.toInt() ?: 0
        val url = getFieldValue(childChapter, "url") as String
        val scanlator = getFieldValue(childChapter, "scanlator") as? String
        val uploadDate = (getFieldValue(childChapter, "uploadDate") as? Number)?.toLong() ?: 0L
        val branch = getFieldValue(childChapter, "branch") as? String

        return MangaChapter(
            id = id,
            title = titleVal,
            number = number,
            volume = volume,
            url = url,
            scanlator = scanlator,
            uploadDate = uploadDate,
            branch = branch,
            source = this.source
        )
    }

    private fun mapChildPageToParent(childPage: Any): MangaPage {
        val id = getFieldValue(childPage, "id") as Long
        val url = getFieldValue(childPage, "url") as String
        val previewUrl =
            getFieldValue(childPage, "preview") as? String ?: getFieldValue(childPage, "previewUrl") as? String

        return MangaPage(
            id = id,
            url = url,
            preview = previewUrl,
            source = this.source
        )
    }

    private fun mapParentMangaToChild(parentManga: Manga): Any {
        val mangaClass =
            loadAnyClass("org.koitharu.kotatsu.parsers.model.Manga", "org.skepsun.kototoro.parsers.model.Content")
        val contentRatingClass = loadAnyClass(
            "org.koitharu.kotatsu.parsers.model.ContentRating",
            "org.skepsun.kototoro.parsers.model.ContentRating"
        )
        val mangaStateClass = loadAnyClass(
            "org.koitharu.kotatsu.parsers.model.MangaState",
            "org.skepsun.kototoro.parsers.model.ContentState"
        )
        val mangaTagClass =
            loadAnyClass("org.koitharu.kotatsu.parsers.model.MangaTag", "org.skepsun.kototoro.parsers.model.ContentTag")
        val mangaSourceClass = loadAnyClass(
            "org.koitharu.kotatsu.parsers.model.MangaSource",
            "org.skepsun.kototoro.parsers.model.ContentSource"
        )

        val contentRating = parentManga.contentRating
        val childContentRating = if (contentRating != null) {
            contentRatingClass.getMethod("valueOf", String::class.java).invoke(null, contentRating.name)
        } else null

        val state = parentManga.state
        val childState = if (state != null) {
            mangaStateClass.getMethod("valueOf", String::class.java).invoke(null, state.name)
        } else null

        val childSource = rawParser.javaClass.getMethod("getSource").invoke(rawParser)

        val childTags = parentManga.tags.map { t ->
            val constructor = mangaTagClass.constructors.firstOrNull { it.parameterTypes.size == 3 }
            if (constructor != null) {
                constructor.newInstance(t.title, t.key, childSource)
            } else {
                val constructor2 = mangaTagClass.getConstructor(String::class.java, String::class.java)
                constructor2.newInstance(t.title, t.key)
            }
        }.toSet()

        val childChapters = parentManga.chapters?.map { ch ->
            mapParentChapterToChild(ch)
        }

        val constructor = mangaClass.getConstructor(
            Long::class.javaPrimitiveType,
            String::class.java,
            Set::class.java,
            String::class.java,
            String::class.java,
            Float::class.javaPrimitiveType,
            contentRatingClass,
            String::class.java,
            Set::class.java,
            mangaStateClass,
            Set::class.java,
            String::class.java,
            String::class.java,
            List::class.java,
            mangaSourceClass
        )

        return constructor.newInstance(
            parentManga.id,
            parentManga.title,
            parentManga.altTitles,
            parentManga.url,
            parentManga.publicUrl,
            parentManga.rating,
            childContentRating,
            parentManga.coverUrl,
            childTags,
            childState,
            parentManga.authors,
            parentManga.largeCoverUrl,
            parentManga.description,
            childChapters,
            childSource
        )
    }

    private fun mapParentChapterToChild(parentChapter: MangaChapter): Any {
        val chapterClass = loadAnyClass(
            "org.koitharu.kotatsu.parsers.model.MangaChapter",
            "org.skepsun.kototoro.parsers.model.ContentChapter"
        )
        val mangaSourceClass = loadAnyClass(
            "org.koitharu.kotatsu.parsers.model.MangaSource",
            "org.skepsun.kototoro.parsers.model.ContentSource"
        )
        val childSource = rawParser.javaClass.getMethod("getSource").invoke(rawParser)

        val constructor = chapterClass.getConstructor(
            Long::class.javaPrimitiveType,
            String::class.java,
            Float::class.javaPrimitiveType,
            Int::class.javaPrimitiveType,
            String::class.java,
            String::class.java,
            Long::class.javaPrimitiveType,
            String::class.java,
            mangaSourceClass
        )

        return constructor.newInstance(
            parentChapter.id,
            parentChapter.title,
            parentChapter.number,
            parentChapter.volume,
            parentChapter.url,
            parentChapter.scanlator,
            parentChapter.uploadDate,
            parentChapter.branch,
            childSource
        )
    }

    private fun mapParentPageToChild(parentPage: MangaPage): Any {
        val pageClass = loadAnyClass(
            "org.koitharu.kotatsu.parsers.model.MangaPage",
            "org.skepsun.kototoro.parsers.model.ContentPage"
        )
        val mangaSourceClass = loadAnyClass(
            "org.koitharu.kotatsu.parsers.model.MangaSource",
            "org.skepsun.kototoro.parsers.model.ContentSource"
        )
        val childSource = rawParser.javaClass.getMethod("getSource").invoke(rawParser)

        val constructor5 = pageClass.constructors.firstOrNull { it.parameterTypes.size == 5 }
        if (constructor5 != null) {
            return constructor5.newInstance(
                parentPage.id,
                parentPage.url,
                parentPage.preview,
                emptyMap<String, String>(),
                childSource
            )
        }

        val constructor = pageClass.getConstructor(
            Long::class.javaPrimitiveType,
            String::class.java,
            String::class.java,
            mangaSourceClass
        )

        return constructor.newInstance(
            parentPage.id,
            parentPage.url,
            parentPage.preview,
            childSource
        )
    }

    private suspend fun invokeSuspendMethod(method: java.lang.reflect.Method, target: Any, vararg args: Any?): Any? {
        return kotlin.coroutines.intrinsics.suspendCoroutineUninterceptedOrReturn { cont ->
            val newArgs = arrayOf(*args, cont)
            val result = method.invoke(target, *newArgs)
            if (result == kotlin.coroutines.intrinsics.COROUTINE_SUSPENDED) {
                kotlin.coroutines.intrinsics.COROUTINE_SUSPENDED
            } else {
                result
            }
        }
    }
}

