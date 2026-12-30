
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after Android and Kotlin.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing configuration
val releaseKey = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) {
        file.inputStream().use { load(it) }
    }
}

android {
    namespace = "com.dayanvpn.client"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "30.0.16248370"

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    // Native hev-socks5-tunnel library
    externalNativeBuild {
        ndkBuild {
            path = file("../hev-socks5-tunnel/Android.mk")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.dayanvpn.client"

        // Go mobile core requires Android API 24+
        minSdk = maxOf(24, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion

        versionCode = flutter.versionCode
        versionName = flutter.versionName

        externalNativeBuild {
            ndkBuild {
                targets += "hev-socks5-tunnel"

                arguments += listOf(
                    "REV_ID=2.21.0",
                    "APP_SUPPORT_FLEXIBLE_PAGE_SIZES=true"
                )

                // IMPORTANT:
                // Must match Tun2Socks.kt package:
                // package com.dayanvpn.client
                cFlags += listOf(
                    "-O3",
                    "-DPKGNAME=com/dayanvpn/client",
                    "-DCLSNAME=Tun2Socks"
                )
            }
        }
    }

    signingConfigs {
        create("release") {
            if (!releaseKey.isEmpty) {
                storeFile = file(releaseKey.getProperty("storeFile"))
                storePassword = releaseKey.getProperty("storePassword")
                keyAlias = releaseKey.getProperty("keyAlias")
                keyPassword = releaseKey.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(
                if (releaseKey.isEmpty) "debug" else "release"
            )
        }
    }
}

// Prevent conflicting CMake and ndkBuild configurations.
androidComponents {
    finalizeDsl {
        it.externalNativeBuild.cmake.path = null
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
    // Go VPN core
    implementation(files("libs/core.aar"))

    // WebView support and the private FileProvider used by verified updates.
    implementation("androidx.webkit:webkit:1.15.0")
    implementation("androidx.core:core:1.15.0")
}
