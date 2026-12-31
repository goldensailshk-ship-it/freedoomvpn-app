import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("org.jetbrains.kotlin.plugin.serialization")
}

// Optional upload-signing config. The keystore directory is gitignored, so
// fresh clones won't have this file — in that case we fall back to the default
// debug keystore so `./gradlew assembleDebug` / `flutter run` works out of the
// box without any signing setup.
val keystoreFile = rootProject.file("keystore/keystore.properties")
val keystoreProperties: Properties? = if (keystoreFile.exists()) {
    Properties().apply { keystoreFile.inputStream().use { load(it) } }
} else {
    null
}
val splitPerAbi = providers.gradleProperty("split-per-abi").orNull?.toBoolean() == true
// FreedoomVPN Test (owner test run without the backend, 18.12.2026): its own
// applicationId, name and icon, installed next to the working App. One switch
// for both sides: --dart-define=FREEDOOM_TEST=true (build_scripts), which
// Flutter hands to Gradle base64-encoded in the dart-defines property.
val dartDefines = providers.gradleProperty("dart-defines").orNull.orEmpty()
    .split(",")
    .filter { it.isNotBlank() }
    .map { encoded -> String(Base64.getDecoder().decode(encoded), Charsets.UTF_8) }
val freedoomTest = "FREEDOOM_TEST=true" in dartDefines
// FreedoomVPN Stage (owner, 30.12.2026): the working App against the test
// backend, installed next to the working App and FreedoomVPN Test.
val freedoomStage = "FREEDOOM_STAGE=true" in dartDefines

android {
    namespace = "net.yuandev.onexray"
    compileSdk = 37
    ndkVersion = "30.0.16248370"

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "org.freedoomvpn.app"
        // Android 7.0: the lowest level Flutter supports (owner decision 12.12.2026).
        minSdk = 24
        targetSdk = 37
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        if (freedoomTest) {
            applicationIdSuffix = ".test"
            manifestPlaceholders["appLabel"] = "FreedomVPN Test"
            manifestPlaceholders["appIcon"] = "@mipmap/ic_launcher_test"
            manifestPlaceholders["appLinkHost"] = "test.freedoomvpn.org"
        } else if (freedoomStage) {
            applicationIdSuffix = ".stage"
            manifestPlaceholders["appLabel"] = "FreedomVPN Stage"
            manifestPlaceholders["appIcon"] = "@mipmap/ic_launcher_test"
            // App Links (owner, 31.12.2026): the test site's return pages.
            manifestPlaceholders["appLinkHost"] = "test.freedoomvpn.org"
        } else {
            manifestPlaceholders["appLabel"] = "FreedomVPN"
            manifestPlaceholders["appIcon"] = "@mipmap/ic_launcher"
            manifestPlaceholders["appLinkHost"] = "freedoomvpn.org"
        }
        if (!splitPerAbi) {
            ndk {
                abiFilters.clear()
                abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64")
            }
        }
    }

    if (splitPerAbi) {
        splits {
            abi {
                reset()
                isEnable = true
                isUniversalApk = false
                include("arm64-v8a", "armeabi-v7a", "x86_64")
            }
        }
    }

    signingConfigs {
        keystoreProperties?.let { props ->
            create("upload") {
                keyAlias = props["keyAlias"] as String
                keyPassword = props["keyPassword"] as String
                storeFile = file(props["storeFile"] as String)
                storePassword = props["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Real releases use the upload key when keystore/keystore.properties is
            // present. Without it, fall back to the debug keystore so a contributor
            // can still run `./gradlew assembleRelease` locally — the resulting APK
            // is debug-signed and can be installed on a test device but cannot be
            // published to Play Store.
            signingConfig = signingConfigs.findByName("upload")
                ?: signingConfigs.getByName("debug")
        }
    }

    testOptions {
        unitTests.isIncludeAndroidResources = true
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// Resource-backed JVM tests also package the assets written by Flutter.
tasks.matching { it.name.startsWith("package") && it.name.endsWith("UnitTestForUnitTest") }
    .configureEach {
        val variant = name.removePrefix("package").removeSuffix("UnitTestForUnitTest")
        dependsOn("copyFlutterAssets$variant")
    }

dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.18.1")
    val coreVersion = "1.19.1"
    implementation("androidx.core:core-ktx:$coreVersion")
    implementation("androidx.core:core-splashscreen:1.2.0")

    implementation("androidx.fragment:fragment-ktx:1.9.1")
    implementation("androidx.activity:activity-ktx:1.13.0")

    val kotlinxCoroutinesVersion = "1.11.0"
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:$kotlinxCoroutinesVersion")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:$kotlinxCoroutinesVersion")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:$kotlinxCoroutinesVersion")
    val kotlinxSerializationVersion = "1.13.0"
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:$kotlinxSerializationVersion")

    implementation("com.github.getActivity:XXPermissions:28.3")
    implementation("com.elvishew:xlog:1.11.1")

    // The nio variant adds java.nio.file (used by RuntimeLogFiles) below API 26.
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs_nio:2.1.5")

    implementation(fileTree(mapOf("dir" to "libs", "include" to listOf("*.jar", "*.aar"))))
}
