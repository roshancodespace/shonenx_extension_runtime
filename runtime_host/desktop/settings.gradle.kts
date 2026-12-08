rootProject.name = "extension_desktop_runtime"

dependencyResolutionManagement {
    versionCatalogs {
        create("libs") {
            from(files("../kotatsu_ext/gradle/libs.versions.toml"))
        }
    }
}

include(":kotatsu_ext")
project(":kotatsu_ext").projectDir = file("../kotatsu_ext")
