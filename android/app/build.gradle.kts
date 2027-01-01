import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.polyglot.polyglot_mobile"
    compileSdk = flutter.compileSdkVersion
    // Aligned with iroh_flutter 1.7.0 (NDK r28+/r29 required for 16 KB page
    // alignment and cargokit native compilation).
    ndkVersion = "29.0.14206865"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.polyglot.polyglot_mobile"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // iroh_flutter 1.7.0 requires minSdk >= 24.
        minSdk = maxOf(flutter.minSdkVersion, 24)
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

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }

    packaging {
        jniLibs {
            // Keep legacy packaging enabled so Android unpacks libproot.so and
            // libproot_loader.so into applicationInfo.nativeLibraryDir on disk
            // for direct execve() by the embedded Linux container runtime.
            useLegacyPackaging = true
        }
    }

    val keystoreProps = Properties()
    val keystorePropsFile = rootProject.file("key.properties")
    if (keystorePropsFile.isFile) {
        FileInputStream(keystorePropsFile).use { keystoreProps.load(it) }
    }
    val releaseStorePath = System.getenv("POLYGLOT_KEYSTORE_PATH")
        ?.takeIf { it.isNotBlank() }
        ?: keystoreProps.getProperty("storeFile")?.takeIf { it.isNotBlank() }
    val releaseStorePassword = System.getenv("POLYGLOT_KEYSTORE_PASSWORD")
        ?.takeIf { it.isNotBlank() }
        ?: keystoreProps.getProperty("storePassword")?.takeIf { it.isNotBlank() }
    val releaseKeyAlias = System.getenv("POLYGLOT_KEY_ALIAS")
        ?.takeIf { it.isNotBlank() }
        ?: keystoreProps.getProperty("keyAlias")?.takeIf { it.isNotBlank() }
    val releaseKeyPassword = System.getenv("POLYGLOT_KEY_PASSWORD")
        ?.takeIf { it.isNotBlank() }
        ?: keystoreProps.getProperty("keyPassword")?.takeIf { it.isNotBlank() }
    val hasReleaseSigning = releaseStorePath != null &&
        file(releaseStorePath).isFile &&
        releaseStorePassword != null &&
        releaseKeyAlias != null &&
        releaseKeyPassword != null

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseStorePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseSigning) {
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
