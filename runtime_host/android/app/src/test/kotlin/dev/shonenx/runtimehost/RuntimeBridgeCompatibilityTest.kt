package dev.shonenx.runtimehost

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Test
import java.lang.reflect.Method
import java.lang.reflect.Modifier

class RuntimeBridgeCompatibilityTest {
    @Test
    fun legacyEntryPointExposesTheSamePublicMethods() {
        val current = RuntimeBridge::class.java
        val legacy = Class.forName("com.anymex.runtimehost.RuntimeBridge", false, current.classLoader)
        assertNotNull(current.getField("INSTANCE"))
        assertNotNull(legacy.getField("INSTANCE"))

        for (method in current.declaredMethods.filter { Modifier.isPublic(it.modifiers) && !it.isSynthetic }) {
            val previous = legacy.getMethod(method.name, *method.parameterTypes)
            assertEquals(method.returnType, previous.returnType)
            assertEquals(Modifier.isStatic(method.modifiers), Modifier.isStatic(previous.modifiers))
        }

        for (name in listOf("dev.shonenx.runtimehost.Logger", "com.anymex.runtimehost.Logger")) {
            val logger = Class.forName(name, false, current.classLoader)
            val callback = logger.getMethod("setLogCallback", Any::class.java, Method::class.java)
            assertEquals(true, Modifier.isStatic(callback.modifiers))
        }
    }
}
