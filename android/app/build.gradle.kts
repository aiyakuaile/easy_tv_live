plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 正式签名：CI 里 keystore.jks 放在仓库根目录，密码走环境变量。
// 本地没有 keystore 时回退 debug 签名，保证 flutter build apk --release 能直接出包自测；
// 正式发布包必须带 keystore 构建，签名不一致无法覆盖安装旧版。
val keystoreFile = file("../../keystore.jks")
val hasReleaseKeystore = keystoreFile.exists() && System.getenv("KEYSTORE_PASSWORD") != null

android {
    namespace = "com.aiyakuaile.tvlive"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.aiyakuaile.tvlive"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = keystoreFile
                storePassword = System.getenv("KEYSTORE_PASSWORD")
                keyAlias = System.getenv("KEY_ALIAS")
                keyPassword = System.getenv("KEY_ALIAS_PASSWORD")
                // vivo 等厂商安装器认 v1 签名，缺了报"缺乏开发者证书"
                enableV1Signing = true
                enableV2Signing = true
            }
        }
    }

    buildTypes {
        release {
            signingConfig =
                if (hasReleaseKeystore) {
                    signingConfigs.getByName("release")
                } else {
                    signingConfigs.getByName("debug")
                }
        }
    }

    // 原生库在 APK 内压缩存放、安装时解压：sherpa-onnx 等 .so 不再原样占包体积，
    // 下载包明显变小；安装后占用与运行时加载方式不变，运行时代码无需改。
    packaging {
        jniLibs {
            useLegacyPackaging = true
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
