import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    // kotlin-android 插件自 AGP 9.0 起内置于 android-application 插件，不再单独 apply（否则报错，
    // 见 https://kotl.in/gradle/agp-built-in-kotlin）；kotlin-compose / kotlin-serialization 仍需单独声明。
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

val localProps = Properties().apply {
    val f = rootProject.file("local.properties"); if (f.exists()) f.inputStream().use { load(it) }
}
fun prop(name: String): String? = localProps.getProperty(name) ?: System.getenv(name.uppercase().replace('.', '_'))

// 版本号唯一来源：android/version.properties（CI 打包/复测各端读同一份，不在此文件里改字面量）。
// -PversionCode=/-PversionName= 可覆盖，供 CI 临时打点用（不落盘）。
val versionProps = Properties().apply {
    rootProject.file("version.properties").inputStream().use { load(it) }
}
// Application ids, app name and key alias of the brand, written by settings.gradle.kts (contract/tools/gen.mjs --brand).
val brandFile = rootProject.layout.projectDirectory.file("generated/brand.properties")
val brandProps = Properties().apply {
    val text = providers.fileContents(brandFile).asText.orNull
        ?: throw GradleException("This brand has no Android app: set ids.android.applicationIdCn or applicationIdIntl in its brand.json")
    load(text.reader())
}
fun brand(name: String): String = brandProps.getProperty(name).orEmpty()

// 微信开放平台「移动应用」AppID（dev-board#428），取自品牌文件夹。只给大陆版用。可用 -Pwxpay.appId= / local.properties 的 wxpay.appId / 环境变量 WXPAY_APPID 覆盖；
// 传空串（-Pwxpay.appId=）= 关闭微信 APP 支付，充值入口退回只弹「去小程序充值」说明。
// AppID 是公开标识，不是密钥。
val wxpayAppId: String = ((project.findProperty("wxpay.appId") as String?) ?: prop("wxpay.appId") ?: brand("wxpayAppId")).trim().also {
    require(it.isEmpty() || Regex("^wx[0-9A-Za-z]{16}$").matches(it)) { "wxpay.appId 形状不对（应为 wx + 16 位）：$it" }
}

val appVersionCode = (project.findProperty("versionCode") as String?)?.toInt()
    ?: versionProps.getProperty("versionCode").toInt()
val appVersionName = project.findProperty("versionName") as String?
    ?: versionProps.getProperty("versionName")

android {
    namespace = "com.aiworkdeck.mobile"
    compileSdk = 37
    ndkVersion = "28.2.13676358"
    externalNativeBuild { cmake { path = file("src/main/cpp/CMakeLists.txt"); version = "3.22.1" } }
    defaultConfig {
        minSdk = 29
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        targetSdk = 37
        versionCode = appVersionCode
        versionName = appVersionName
        vectorDrawables.useSupportLibrary = true
        // Owner-approved 1-fen payment test only (POLISH M3): -Pawd.wxpayProTest=true shows the Pro sheet in that one
        // signed test build (android-release workflow, artifact only, short retention). Normal builds: false.
        buildConfigField("boolean", "WXPAY_PRO_TEST", (project.findProperty("awd.wxpayProTest") == "true").toString())
    }
    sourceSets.getByName("main").res.srcDir("../generated/res")
    sourceSets.getByName("androidTest").assets.srcDir("../../third_party/libfvad/tests/data")
    flavorDimensions += "market"
    productFlavors {
        create("intl") {
            dimension = "market"
            applicationId = brand("applicationIdIntl")
            // 缺省账号区域（dev-board#837）：没在登录页选过区域时用它。主机由 AccountRegion 映射。
            buildConfigField("String", "DEFAULT_REGION", "\"intl\"")
            buildConfigField("String", "WXPAY_APP_ID", "\"\"")
        }
        create("cn") {
            dimension = "market"
            applicationId = brand("applicationIdCn")
            buildConfigField("String", "DEFAULT_REGION", "\"cn\"")
            buildConfigField("String", "WXPAY_APP_ID", "\"$wxpayAppId\"")
        }
    }
    signingConfigs {
        // 口令与路径来自 android/local.properties（gitignored）或环境变量 SIGNING_CN_*/SIGNING_INTL_*：
        //   signing.cn.storeFile / signing.cn.storePassword / signing.cn.keyAlias / signing.cn.keyPassword（intl 同）
        for (fl in listOf("cn", "intl")) {
            val store = prop("signing.$fl.storeFile") ?: continue
            create("release-$fl") {
                storeFile = file(store)
                storePassword = prop("signing.$fl.storePassword")
                keyAlias = prop("signing.$fl.keyAlias") ?: "${brand("signingKeyAlias")}-$fl"
                keyPassword = prop("signing.$fl.keyPassword")
            }
        }
    }
    buildTypes {
        release {
            isMinifyEnabled = false
            // Firm review is being ported in steps (readiness/qa/M1-android-firm/plan.md); on in release from the sign-off PR.
            buildConfigField("boolean", "FIRM_REVIEW", "false")
            productFlavors.getByName("cn").signingConfig = signingConfigs.findByName("release-cn")
            productFlavors.getByName("intl").signingConfig = signingConfigs.findByName("release-intl")
        }
        debug {
            // -PawdDev=true: ".dev" package and its own name, so a debug build installs next to the
            // store apps on a real phone instead of replacing them. WeChat Pay/Open SDK won't work in it.
            if (project.findProperty("awdDev") == "true") {
                applicationIdSuffix = ".dev"
                resValue("string", "app_label", brand("devLabel"))
            } else {
                resValue("string", "app_label", brand("appLabel") + " Dev")
            }
            buildConfigField("boolean", "FIRM_REVIEW", "true")
        }
    }
    buildFeatures { compose = true; buildConfig = true; resValues = true }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_21; targetCompatibility = JavaVersion.VERSION_21 }
    kotlin { jvmToolchain(21) }
    testOptions.unitTests.isIncludeAndroidResources = false
    // CI: only calls that are newer than minSdk. Without the property lint is as it comes.
    if (project.findProperty("awd.lintNewApi") == "true") lint { checkOnly += "NewApi"; error += "NewApi" }
}

// A brand ships only the editions it has an application id for.
androidComponents.beforeVariants { variant ->
    val edition = variant.productFlavors.first { it.first == "market" }.second
    variant.enable = brand(if (edition == "intl") "applicationIdIntl" else "applicationIdCn").isNotEmpty()
}

dependencies {
    implementation(project(":contract"))
    implementation("androidx.browser:browser:1.10.0")
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui); implementation(libs.compose.foundation); implementation(libs.compose.material3)
    implementation(libs.compose.ui.tooling.preview); debugImplementation(libs.compose.ui.tooling)
    implementation(libs.camerax.core); implementation(libs.camerax.camera2); implementation(libs.camerax.lifecycle)
    implementation(libs.camerax.video); implementation(libs.camerax.view)
    implementation(libs.media3.exoplayer); implementation(libs.media3.ui)
    implementation(libs.work.runtime)
    implementation(libs.security.crypto)
    implementation(libs.okhttp)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.coil.compose); implementation(libs.coil.video)
    // 微信 OpenSDK 只进大陆版（APP 支付，dev-board#428）；Google Play Billing 只进国际版（dev-board#665）
    "cnImplementation"(libs.wechat.opensdk)
    "intlImplementation"(libs.play.billing)
    androidTestImplementation("androidx.test:runner:1.7.0")
    // Compose brings 3.5.0, which fails on Android 17.
    androidTestImplementation("androidx.test.espresso:espresso-core:3.7.0")
    androidTestImplementation(libs.junit)
    androidTestImplementation(platform(libs.compose.bom))
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation(libs.okhttp.mockwebserver)
    debugImplementation("androidx.compose.ui:ui-test-manifest")
    testImplementation(libs.junit); testImplementation(libs.okhttp.mockwebserver); testImplementation(libs.kotlinx.coroutines.test)
}
