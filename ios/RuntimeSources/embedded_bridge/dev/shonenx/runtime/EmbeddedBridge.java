package dev.shonenx.runtime;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.OutputStream;
import java.io.PrintStream;
import java.lang.reflect.Method;
import java.net.URL;
import java.net.URLClassLoader;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

public final class EmbeddedBridge {
    private static final String ENTRYPOINT_CLASS = "dev.shonenx.runtime.EmbeddedEntrypoint";

    private static final class LoadedBridge {
        final URLClassLoader loader;
        final Method handleMethod;

        LoadedBridge(URLClassLoader loader, Method handleMethod) {
            this.loader = loader;
            this.handleMethod = handleMethod;
        }
    }

    private static final Map<String, LoadedBridge> BRIDGES = new ConcurrentHashMap<>();

    private EmbeddedBridge() {}

    public static native void nativeLog(int stream, String line);

    public static void installLogCapture() {
        System.setOut(new PrintStream(new LineForwardingStream(1), true, StandardCharsets.UTF_8));
        System.setErr(new PrintStream(new LineForwardingStream(2), true, StandardCharsets.UTF_8));
    }

    public static void load(String jarPath) throws Exception {
        if (jarPath == null || jarPath.isEmpty()) {
            throw new IllegalArgumentException("jarPath is empty");
        }
        if (BRIDGES.containsKey(jarPath)) {
            return;
        }
        synchronized (BRIDGES) {
            if (BRIDGES.containsKey(jarPath)) {
                return;
            }
            File jarFile = new File(jarPath);
            if (!jarFile.isFile()) {
                throw new IllegalStateException("Runtime JAR not found: " + jarPath);
            }
            URLClassLoader loader = new URLClassLoader(
                new URL[] { jarFile.toURI().toURL() },
                EmbeddedBridge.class.getClassLoader()
            );
            Class<?> entryClass = loader.loadClass(ENTRYPOINT_CLASS);
            Method handleMethod = entryClass.getMethod("handle", String.class);
            BRIDGES.put(jarPath, new LoadedBridge(loader, handleMethod));
        }
    }

    public static String call(String jarPath, String requestJson) throws Exception {
        LoadedBridge bridge = BRIDGES.get(jarPath);
        if (bridge == null) {
            load(jarPath);
            bridge = BRIDGES.get(jarPath);
        }
        ClassLoader prev = Thread.currentThread().getContextClassLoader();
        Thread.currentThread().setContextClassLoader(bridge.loader);
        try {
            Object res = bridge.handleMethod.invoke(null, requestJson);
            return res != null ? res.toString() : "";
        } finally {
            Thread.currentThread().setContextClassLoader(prev);
        }
    }

    public static void unload(String jarPath) {
        if (jarPath == null) {
            return;
        }
        LoadedBridge removed = BRIDGES.remove(jarPath);
        if (removed != null) {
            try {
                removed.loader.close();
            } catch (IOException ignored) {
            }
        }
    }

    public static void pause() {}

    public static void resume() {}

    private static final class LineForwardingStream extends OutputStream {
        private final int streamId;
        private final ByteArrayOutputStream buffer = new ByteArrayOutputStream(256);

        LineForwardingStream(int streamId) {
            this.streamId = streamId;
        }

        @Override
        public synchronized void write(int b) {
            if (b == '\n') {
                flushLine();
            } else if (b != '\r') {
                buffer.write(b);
            }
        }

        @Override
        public synchronized void write(byte[] b, int off, int len) {
            for (int i = off; i < off + len; i++) {
                write(b[i]);
            }
        }

        private void flushLine() {
            if (buffer.size() == 0) {
                return;
            }
            String line = buffer.toString(StandardCharsets.UTF_8);
            buffer.reset();
            try {
                nativeLog(streamId, line);
            } catch (Throwable ignored) {
            }
        }
    }
}
