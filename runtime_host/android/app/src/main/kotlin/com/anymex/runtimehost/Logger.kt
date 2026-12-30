package com.anymex.runtimehost

import java.lang.reflect.Method
import dev.shonenx.runtimehost.Logger as ShonenXLogger

object Logger {
    @JvmStatic
    fun setLogCallback(callback: Any, method: Method) =
        ShonenXLogger.setLogCallback(callback, method)
}
