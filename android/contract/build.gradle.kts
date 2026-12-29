plugins { alias(libs.plugins.kotlin.jvm) }
kotlin { jvmToolchain(21) }
// Tokens.kt and Brand.kt, written by settings.gradle.kts
sourceSets.main { kotlin.srcDir("../generated/kotlin") }
