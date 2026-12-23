import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing (v1.2): the keystore lives in android/aras-release.keystore
// and its passwords in android/key.properties (neither is ever committed).
// In CI the workflow creates both from GitHub Actions secrets. If
// key.properties is missing the release build FAILS loudly — a debug-signed
// release must never be published again: every CI runner generates a fresh
// debug key, so a debug-signed build cannot install over the previous
// version (Android reports a signature conflict).
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.aras.aras_iptv"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.aras.aras_iptv"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // media_kit (libmpv) needs API 21+; flutter_zxing needs 23.
        minSdk = 23
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // NOTE: defaultConfig.ndk.abiFilters was tried for the slim build
        // (env ARAS_ABI_FILTERS, System.getenv then providers API, plus a
        // forced fresh build) and PROVEN ineffective: the slim APK still
        // contained all ABIs at full size. The slim build now uses Flutter's
        // --split-per-abi instead, which produces an arm64-only APK by
        // construction. Do not re-add abiFilters here.

    }

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String?
            keyPassword = keystoreProperties["keyPassword"] as String?
            storeFile = keystoreProperties["storeFile"]?.let {
                rootProject.file(it as String)
            }
            storePassword = keystoreProperties["storePassword"] as String?
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                throw GradleException(
                    "Missing android/key.properties — release signing is required. " +
                    "See NEW_WORKFLOW_build-apk.yml for the GitHub secrets setup."
                )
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
