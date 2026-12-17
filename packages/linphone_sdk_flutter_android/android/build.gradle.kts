group = "dev.riaz.linphone_sdk_flutter_android"
version = "1.0"

buildscript {
    repositories {
        google()
        mavenCentral()
    }
    dependencies {
        classpath("com.android.tools.build:gradle:9.3.1")
    }
}

plugins {
    id("com.android.library")
}

android {
    namespace = "dev.riaz.linphone_sdk_flutter_android"
    compileSdk = 36
    defaultConfig {
        minSdk = 24
        consumerProguardFiles("consumer-rules.pro")
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

// The consuming app resolves the SDK transitively on its runtime classpath.
// A repository only on the plugin project would not reach that configuration.
rootProject.allprojects {
    repositories {
        maven {
            name = "BelledonneLinphoneFlutter"
            url = uri("https://download.linphone.org/releases/android/maven_repository")
            content { includeModule("org.linphone", "linphone-sdk-android") }
        }
    }
}

dependencies {
    implementation("org.linphone:linphone-sdk-android:5.5.49") {
        version { strictly("5.5.49") }
    }
}
