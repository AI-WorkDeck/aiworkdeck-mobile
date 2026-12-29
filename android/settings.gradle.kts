pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories { google(); mavenCentral() }
}
rootProject.name = "aiworkdeck-android"
include(":app", ":contract")

// Name, colours and the other brand values (AWD_BRAND_DIR, else the default brand) go to android/generated/, which git
// ignores. Runs in every build, so a changed brand folder or variable always counts.
providers.exec {
    workingDir = rootDir.parentFile
    commandLine("node", "contract/tools/gen.mjs", "--brand")
}.result.get()
