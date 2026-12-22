plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.mustanglink.winter"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.mustanglink.winter"
        minSdk = 24
        // Below 26 on purpose: from 26 up, Android 8 stops custom broadcasts (the Dynavin's QB_POWERON wake)
        // from starting an app. The head unit runs Android 8.1.
        targetSdk = 25
        versionCode = 1
        versionName = "1.0"
    }
    signingConfigs {
        // Shared key in the repo, so an APK from GitHub installs over one built on any PC.
        getByName("debug") { storeFile = rootProject.file("debug.keystore") }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")   // Android's own is only a stub in unit tests
}
