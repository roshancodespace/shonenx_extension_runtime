package dev.shonenx.extension_framework

import android.app.Activity
import android.content.Context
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
    private var runtimeBridge: Any? = null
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
                        withContext(Dispatchers.Main) {
                            events?.error("RUNTIME_STREAM_ERROR", t.message, null)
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
                        withContext(Dispatchers.Main) {
                            result.error("HOST_LOAD_FAILED", t.message, null)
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
                        withContext(Dispatchers.Main) {
                            result.error("RUNTIME_INVOKE_ERROR", t.message, null)
                        }
                    }
                }
            }

            else -> result.notImplemented()
        }
    }

    private fun loadHost(apkPath: String, settings: Map<String, Any?>): Boolean {
        val ctx = appContext ?: return false
        val apkFile = File(apkPath)
        if (!apkFile.exists()) return false
        apkFile.setReadOnly()

        val optDir = File(ctx.codeCacheDir, "ext_fw_dex").apply { mkdirs() }
        val loader = DexClassLoader(
            apkFile.absolutePath,
            optDir.absolutePath,
            null,
            ctx.classLoader,
        )
        val clazz = loader.loadClass("com.anymex.runtimehost.RuntimeBridge")
        val instance = clazz.getField("INSTANCE").get(null)
        val initMethod = clazz.getMethod("initialize", Context::class.java, Map::class.java)
        initMethod.invoke(instance, activity ?: ctx, settings)

        bridgeClass = clazz
        runtimeBridge = instance
        return true
    }

    private fun invokeBridgeMethod(methodName: String, args: Map<String, Any?>): Any? {
        val bridge = runtimeBridge ?: throw IllegalStateException("Runtime host not loaded")
        val clazz = bridgeClass ?: throw IllegalStateException("Runtime host class missing")
        val mapMethod = clazz.methods.firstOrNull {
            it.name == methodName && it.parameterCount == 1
        }
        if (mapMethod != null) {
            return mapMethod.invoke(bridge, args)
        }
        val dispatchMethod = clazz.methods.firstOrNull {
            it.name == "dispatch" && it.parameterCount == 3
        } ?: throw NoSuchMethodException("RuntimeBridge.$methodName(Map) not found")
        val ctx = activity ?: appContext ?: throw IllegalStateException("Android Context missing")
        return dispatchMethod.invoke(bridge, ctx, methodName, args)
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
