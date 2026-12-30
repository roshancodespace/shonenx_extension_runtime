package dev.shonenx.runtimehost.desktop;

import java.io.File;
import java.nio.file.Files;
import java.nio.file.Path;

import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;
import static org.junit.Assert.*;

public class RuntimePathsTest {
    @Rule public TemporaryFolder temp = new TemporaryFolder();

    @Test public void copiesLegacyFilesWithoutOverwritingOrDeletingThem() throws Exception {
        File home = temp.getRoot();
        Path legacy = home.toPath().resolve(".anymex/files/nested/source.txt");
        Files.createDirectories(legacy.getParent());
        Files.writeString(legacy, "original");

        Path migrated = RuntimePaths.filesDir(home).toPath().resolve("nested/source.txt");
        assertEquals(home.toPath().resolve(".shonenx/files/nested/source.txt"), migrated);
        assertEquals("original", Files.readString(migrated));
        assertEquals("original", Files.readString(legacy));

        Files.writeString(migrated, "updated");
        RuntimePaths.filesDir(home);
        assertEquals("updated", Files.readString(migrated));
    }

    @Test public void migratesPreferencesIndividuallyAndKeepsNewValues() throws Exception {
        File home = temp.getRoot();
        Path legacy = home.toPath().resolve("Documents/AnymeX/ExtensionSettings/source.json");
        Files.createDirectories(legacy.getParent());
        Files.writeString(legacy, "{\"enabled\":true}");

        Path migrated = RuntimePaths.preferencesFile(home, "source").toPath();
        assertEquals(home.toPath().resolve("Documents/ShonenX/ExtensionSettings/source.json"), migrated);
        assertEquals(Files.readString(legacy), Files.readString(migrated));
        Files.writeString(migrated, "{\"enabled\":false}");
        assertEquals("{\"enabled\":false}", Files.readString(RuntimePaths.preferencesFile(home, "source").toPath()));
        assertEquals("{\"enabled\":true}", Files.readString(legacy));
    }
}
