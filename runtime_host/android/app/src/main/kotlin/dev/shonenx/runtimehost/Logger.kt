package dev.shonenx.runtimehost

import android.util.Log
import java.lang.reflect.Method

object Logger {
    private var callbackInstance: Any? = null
    private var logMethod: Method? = null

    @JvmStatic
    fun setLogCallback(callback: Any, method: Method) {
        callbackInstance = callback
        logMethod = method
    }

    fun log(message: String, level: LogLevel = LogLevel.INFO) {
        when (level) {
            LogLevel.ERROR -> Log.e("ShonenXRuntime", message)
            LogLevel.WARNING -> Log.w("ShonenXRuntime", message)
            LogLevel.INFO -> Log.i("ShonenXRuntime", message)
            LogLevel.DEBUG -> Log.d("ShonenXRuntime", message)
        }
        try {
            logMethod?.invoke(callbackInstance, level.name, "ShonenXRuntime", message)
        } catch (e: Exception) {
            Log.e("ShonenXRuntime", "Failed to forward log: ${e.message}")
        }
    }
}

enum class LogLevel {
    ERROR, WARNING, INFO, DEBUG
}