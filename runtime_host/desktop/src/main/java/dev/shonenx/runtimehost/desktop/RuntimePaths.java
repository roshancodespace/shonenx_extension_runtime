package dev.shonenx.runtimehost.desktop;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.Iterator;
import java.util.stream.Stream;

public final class RuntimePaths {
    private RuntimePaths() {}

    private static File home() {
        return new File(System.getProperty("user.home"));
    }

    public static File filesDir() {
        return filesDir(home());
    }

    static synchronized File filesDir(File home) {
        File target = new File(home, ".shonenx/files");
        File legacy = new File(home, ".anymex/files");
        if (!target.exists() && Files.isDirectory(legacy.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            try (Stream<Path> paths = Files.walk(legacy.toPath())) {
                Iterator<Path> entries = paths.iterator();
                while (entries.hasNext()) {
                    Path source = entries.next();
                    Path destination = target.toPath().resolve(legacy.toPath().relativize(source));
                    if (Files.isDirectory(source, LinkOption.NOFOLLOW_LINKS)) {
                        Files.createDirectories(destination);
                    } else if (Files.isRegularFile(source, LinkOption.NOFOLLOW_LINKS) && !Files.exists(destination)) {
                        Files.createDirectories(destination.getParent());
                        Files.copy(source, destination);
                    }
                }
            } catch (IOException e) {
                System.err.println("Could not migrate legacy runtime files: " + e.getMessage());
            }
        }
        target.mkdirs();
        return target;
    }

    public static File cacheDir() {
        File target = new File(home(), ".shonenx/cache");
        target.mkdirs();
        return target;
    }

    public static File preferencesFile(String name) {
        return preferencesFile(home(), name);
    }

    static synchronized File preferencesFile(File home, String name) {
        File target = new File(home, "Documents/ShonenX/ExtensionSettings/" + name + ".json");
        target.getParentFile().mkdirs();
        File legacy = new File(home, "Documents/AnymeX/ExtensionSettings/" + name + ".json");
        if (!target.exists() && Files.isRegularFile(legacy.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            try {
                Files.copy(legacy.toPath(), target.toPath());
            } catch (IOException e) {
                System.err.println("Could not migrate legacy extension preferences: " + e.getMessage());
            }
        }
        return target;
    }
}
