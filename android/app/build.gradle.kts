import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) {
        FileInputStream(keystorePropertiesFile).use { load(it) }
    }
}

android {
    namespace = "com.writer.assistant"
    compileSdk = flutter.compileSdkVersion
    buildToolsVersion = "36.0.0"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.writer.assistant"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // 【v1.26.94】只留一个 ABI。
        //
        // 以前只有显式 -Parm64Only 才裁；日常 `flutter build apk
        // --target-platform android-arm64` 不出这个参数，于是插件自带的 .so
        // 仍按全 ABI 打包 —— 包里躺着 lib/x86_64/ 和 lib/armeabi-v7a/ 的
        // quickjs 运行时（1.18MB + 0.72MB），发布包一次都用不到。
        // 现在默认就是 arm64-v8a；模拟器自测显式 -Px64Only。
        ndk {
            abiFilters.clear()
            abiFilters.add(if (project.hasProperty("x64Only")) "x86_64" else "arm64-v8a")
        }
    }

    signingConfigs {
        // 写作助手自有签名：android/app/sign_key.der + sign_cert.der
        create("writer") {
            storeFile = file("sign_key.der")
            storePassword = "writer-der"
            keyAlias = "writer"
            keyPassword = "writer-der"
        }
        if (keystorePropertiesFile.exists()) {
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
            // 优先自有签名；没有则回退 debug 保证能构建
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

// 仅压缩发布 APK 内的原生库。安装时由 Android 解压，保留所有插件和 ABI 设置。
// 如需直接映射未压缩的库，可传 -PcompressNativeLibs=false。
androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        variant.packaging.jniLibs.useLegacyPackaging.set(
            providers.gradleProperty("compressNativeLibs").map { it.toBoolean() }.orElse(true)
        )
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
