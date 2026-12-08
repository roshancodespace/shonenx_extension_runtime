package dev.shonenx.runtime

/** Entrypoint invoked by the iOS EmbeddedBridge shim inside OpenJDK Zero. */
object EmbeddedEntrypoint {
    @JvmStatic
    fun handle(requestJson: String): String = handleJsonRequest(requestJson)
}
