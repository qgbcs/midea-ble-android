import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

// 应用元信息默认值与上游一致；debug_build_secexp.sh 用 -P 覆盖
// （appName / applicationId / versionCode / versionName），便于出独立签名的调试包。
val configuredAppName = providers.gradleProperty("appName").orElse("Midea-BLE/美的 BLE")
val configuredApplicationId = providers.gradleProperty("applicationId").orElse("com.sorinyang.mideable.demo")
val configuredVersionCode = providers.gradleProperty("versionCode").orElse("1")
val configuredVersionName = providers.gradleProperty("versionName").orElse("0.1.0")

android {
    namespace = "com.sorinyang.mideable.app"
    compileSdk = 35
    ndkVersion = "27.2.12479018"

    defaultConfig {
        applicationId = configuredApplicationId.get()
        minSdk = 23
        targetSdk = 35
        versionCode = configuredVersionCode.get().toInt()
        versionName = configuredVersionName.get()
        manifestPlaceholders["appName"] = configuredAppName.get()
    }

    buildFeatures {
        compose = true
    }

    // The build environment currently uses JDK 25. Kotlin 2.0 falls back to
    // JVM 22 for that JDK, so keep Java and Kotlin bytecode targets aligned.
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_22
        targetCompatibility = JavaVersion.VERSION_22
    }

    kotlin {
        compilerOptions {
            jvmTarget.set(JvmTarget.JVM_22)
        }
    }

    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
}

dependencies {
    implementation(files("libs/midea-mobile.aar"))

    val composeBom = platform("androidx.compose:compose-bom:2024.09.03")
    implementation(composeBom)
    androidTestImplementation(composeBom)

    implementation("androidx.activity:activity-compose:1.9.2")
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.6")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.8.6")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    debugImplementation("androidx.compose.ui:ui-tooling")
}
