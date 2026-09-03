import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The release signing key, when there is one.
//
// `android/key.properties` is never in git (see android/.gitignore) and never
// on a development machine unless somebody put it there deliberately. CI writes
// it from repository secrets before it builds; everywhere else this file is
// absent and the release build falls back to the debug key below, which is what
// keeps `flutter run --release` and `flutter build apk` working locally with no
// setup at all.
//
// Why this exists: Android installs an update over an existing app only when
// both were signed by the same key, and Gradle's debug key is generated per
// machine — so CI, which is a fresh machine every run, produced a differently
// signed APK every single release. Every beta before 1.2.0-beta.5.2 therefore
// could not be installed over the one before it, and testers had to uninstall,
// losing their downloaded music, likes and pairing. The in-app updater is
// impossible without this file.
val keystoreProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}
val hasReleaseKey = keystoreProperties.containsKey("storeFile")

android {
    namespace = "dev.seanmusic.music_sync"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.seanmusic.music_sync"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                // Relative to android/app/, which is where CI decodes the
                // keystore to.
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // The debug fallback is for local builds only. A release that
            // reaches anybody has to be the real key — see the note above the
            // properties load for what happens when it isn't.
            signingConfig = if (hasReleaseKey) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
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
    // NotificationCompat and ServiceCompat, for the sync's progress
    // notification. audio_service drags androidx in transitively anyway, but
    // the notification bridge is this app's own code and should not depend on
    // a plugin happening to keep that dependency.
    implementation("androidx.core:core-ktx:1.15.0")
}
