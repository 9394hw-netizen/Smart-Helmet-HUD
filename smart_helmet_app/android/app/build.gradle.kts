import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Public builds never load the Maps key in the application build script.
val googleMapsApiKey = if (System.getenv("SMART_HELMET_PUBLIC_BUILD") == "1") {
    ""
} else {
    val localProps = Properties().apply {
        val localFile = rootProject.file("local.properties")
        if (localFile.exists()) {
            localFile.inputStream().use { load(it) }
        }
    }
    (localProps.getProperty("google.maps.api.key")
        ?: System.getenv("GOOGLE_MAPS_API_KEY")
        ?: "").trim()
}

android {
    namespace = "tw.smarthelmet.smart_helmet_hud"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "tw.smarthelmet.smart_helmet_hud"
        // Android 8.0+ (API 26) 完整支援 BLE 5.0、通知頻道與現代權限模型
        minSdk = 26
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["googleMapsApiKey"] = googleMapsApiKey
        // 單獨指定 arm64 時，排除僅含相依套件、缺少 Flutter 引擎的其他架構。
        // 分架構輸出由 Flutter 管理，通用版維持原有目標。
        if (project.findProperty("split-per-abi") != "true" &&
            project.findProperty("target-platform") == "android-arm64") {
            ndk {
                abiFilters.clear()
                abiFilters.add("arm64-v8a")
            }
        }
    }

    buildTypes {
        release {
            // 供本地測試安裝使用 debug signing；正式上架前請改用專屬 keystore
            signingConfig = signingConfigs.getByName("debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
