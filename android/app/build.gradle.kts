import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 发布签名：android/key.properties（本仓库有意公开跟踪，与 keystore.b64
// 配合实现 CI 固定签名；有此文件用正式证书，没有则回退 debug 签名）
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "dev.pages.abts"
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
        applicationId = "dev.pages.abts"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // 车机/车机盒子普遍停留在 Android 7~9，最低按 Android 7.0（API 24）适配
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            // 有 key.properties 时用正式证书签名，否则回退 debug 签名（便于他人构建）
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            // 体积优化：R8 代码收缩 + 未用资源剔除（配合 proguard-rules.pro
            // 中各插件的 keep 规则；配合 CI 的 --obfuscate --split-debug-info）
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

dependencies {
    // LoggingMediaButtonReceiver 继承 audio_service 的 MediaButtonReceiver，
    // 其父类 androidx.media.session.MediaButtonReceiver 是传递依赖，
    // Kotlin 编译消费方源码时需显式声明才能访问该 supertype。
    implementation("androidx.media:media:1.6.0")
}

flutter {
    source = "../.."
}

// 全屏逻辑直接写在 MainActivity：只用窗口级 FLAG_FULLSCREEN + LAYOUT_FULLSCREEN，
// 不再引入 car-fullscreen-core（它的 LAYOUT_NO_LIMITS/沉浸式 flags 会干扰部分车机）。
