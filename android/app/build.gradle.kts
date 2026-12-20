plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.polyglot.polyglot_mobile"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.polyglot.polyglot_mobile"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        // Sideload runtime profile (ADR 0011 Stage 1.5 Option 3A):
        // Keep compileSdk at Android 16 while pinning targetSdk = 28 so the
        // embedded relocatable Linux toolchain inside files/runtime/ can run
        // execve() natively without Play Store W^X restrictions.
        targetSdk = 28
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    lint {
        // Sideload distribution (non-Play Store) intentionally pins targetSdk = 28
        // for native execve() inside files/runtime/ (ADR 0011 Stage 1.5 Option 3A).
        disable += "ExpiredTargetSdkVersion"
    }

    packaging {
        jniLibs {
            // Keep legacy packaging enabled so Android unpacks libproot.so and
            // libproot_loader.so into applicationInfo.nativeLibraryDir on disk
            // for direct execve() by the embedded Linux container runtime.
            useLegacyPackaging = true
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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
