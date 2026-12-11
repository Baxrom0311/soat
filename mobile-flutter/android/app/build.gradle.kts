import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

android {
    namespace = "uz.boos.nursecall"
    // 37, not flutter.compileSdkVersion (36 on Flutter 3.50).
    //
    // flutter_local_notifications 23 pulls androidx.core 1.19, which refuses to
    // be compiled against anything below 37 -- the build stops with
    // "requires ... version 37 or later", naming three androidx artifacts.
    // Raising compileSdk only says which APIs the code may call; targetSdk and
    // minSdk below are untouched, so no phone gains or loses the app and no
    // runtime behaviour changes.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications uses java.time on API levels that predate it.
        // Without desugaring the build fails outright; with it, the same bytecode runs
        // on the older phones a clinic is likely to be issuing to its nurses.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "uz.boos.nursecall"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }


    // The signing key is deliberately optional. It lives on one machine; heavy
    // builds happen on another, and the Play upload key has no business being
    // copied onto every box that can run Gradle. Without keystore.properties the
    // release build still produces an unsigned artifact, which is then signed
    // where the key actually is (see android/sign-release.sh).
    val keystoreProps = rootProject.file("keystore.properties")
    val hasKeystore = keystoreProps.exists()

    signingConfigs {
        if (hasKeystore) {
            create("release") {
                // The SAME key as the Expo build (mobile-app/android/keystores). Android
                // treats a differently-signed APK with the same package as a different app
                // and refuses to install it over the existing one -- which on a ward phone
                // reads as "App not installed" with no explanation.
                val props = Properties()
                props.load(FileInputStream(keystoreProps))
                storeFile = rootProject.file(props.getProperty("storeFile"))
                storePassword = props.getProperty("storePassword")
                keyAlias = props.getProperty("keyAlias")
                keyPassword = props.getProperty("keyPassword")
                // Some heavily-modified OEM builds and sideload installers refuse an APK
                // with no v1 signature, with errors that name neither cause nor cure.
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        release {
            // Null on a machine without the key: Gradle then leaves the artifact
            // unsigned rather than failing, or silently signing with the debug key
            // -- a debug-signed release is the one outcome that must not happen,
            // because Play rejects it and a phone refuses to update over it.
            signingConfig = if (hasKeystore) signingConfigs.getByName("release") else null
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
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")

    // Wear OS data layer. This is what carries the nurse's session to the ward
    // watch over Bluetooth, so she signs in once on the phone rather than typing
    // an email and a password on a 45mm screen. The previous app generation had
    // it; the Flutter rewrite did not, which is why the watch has had to be
    // signed in by hand since.
    implementation("com.google.android.gms:play-services-wearable:19.0.0")
}
