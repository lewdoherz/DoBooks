import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseKey = rootProject.file("key.properties")
val useReleaseKey = releaseKey.isFile &&
    providers.gradleProperty("READER_PREVIEW").orNull != "true"

android {
    namespace = "com.audiosubs.audiosubs_reader"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.audiosubs.audiosubs_reader"
        // A different development key cannot update a desktop-signed install.
        val preview = providers.gradleProperty("READER_PREVIEW").orNull == "true"
        if (preview) applicationIdSuffix = ".preview"
        manifestPlaceholders["readerLabel"] =
            if (preview) "DoBooks Preview" else "DoBooks"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    if (useReleaseKey) {
        val credentials = Properties()
        releaseKey.inputStream().use { credentials.load(it) }
        signingConfigs.create("privateRelease") {
            storeFile = rootProject.file(requireNotNull(credentials.getProperty("storeFile")))
            storePassword = requireNotNull(credentials.getProperty("storePassword"))
            keyAlias = requireNotNull(credentials.getProperty("keyAlias"))
            keyPassword = requireNotNull(credentials.getProperty("keyPassword"))
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (useReleaseKey) "privateRelease" else "debug")
        }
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

dependencies {
    implementation("androidx.media3:media3-exoplayer:1.10.0")
    implementation("androidx.media3:media3-session:1.10.0")
}
