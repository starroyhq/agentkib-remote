plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.agentkib.mobile"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.agentkib.mobile"
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    flavorDimensions += "environment"
    productFlavors {
        create("dev") {
            dimension = "environment"
            applicationIdSuffix = ".dev"
            manifestPlaceholders["authCallbackScheme"] = "com.agentkib.mobile.dev"
        }
        create("prod") {
            dimension = "environment"
            manifestPlaceholders["authCallbackScheme"] = "com.agentkib.mobile"
        }
    }

    buildTypes {
        release {
            // Release signing is deliberately not configured in source control.
            // Local acceptance uses Debug; distribution requires a separate setup.
        }
    }
}

flutter {
    source = "../.."
}
