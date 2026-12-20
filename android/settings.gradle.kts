// Nyx 安卓版。在 GitHub Actions 的 ubuntu 机器上编译（见 .github/workflows/android.yml）。
pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}
rootProject.name = "Nyx"
include(":core", ":app")
