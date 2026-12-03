import java.io.FileInputStream
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseSigning = keystorePropertiesFile.exists()
if (hasReleaseSigning) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

/**
 * 解析分发渠道自更新开关（与 Dart 侧 `YOMU_ENABLE_SELF_UPDATE` 单一真相源保持一致）：
 * - 默认 `true`（GitHub 分发版与日常本地开发）；
 * - Google Play 构建传 `--dart-define=YOMU_ENABLE_SELF_UPDATE=false`（或 `-PYOMU_ENABLE_SELF_UPDATE=false`），
 *   会自动跳过 `:self_update_permission` 依赖，使打包产物彻底不包含 `REQUEST_INSTALL_PACKAGES`。
 */
fun resolveEnableSelfUpdate(): Boolean {
    val explicitProp = project.findProperty("YOMU_ENABLE_SELF_UPDATE")?.toString()?.trim()
    if (explicitProp != null) {
        return !explicitProp.equals("false", ignoreCase = true)
    }
    val rawDefines = project.findProperty("dart-defines")?.toString()
    if (!rawDefines.isNullOrBlank()) {
        for (entry in rawDefines.split(",")) {
            val trimmed = entry.trim()
            if (trimmed.isEmpty()) continue
            val decoded = runCatching {
                String(Base64.getDecoder().decode(trimmed), Charsets.UTF_8)
            }.getOrNull() ?: continue
            if (decoded.startsWith("YOMU_ENABLE_SELF_UPDATE=")) {
                val value = decoded.substringAfter("=").trim()
                return !value.equals("false", ignoreCase = true)
            }
        }
    }
    return true
}

val enableSelfUpdate = resolveEnableSelfUpdate()

android {
    namespace = "dev.komganative.komga_native"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.yomu.app"
        // ADR 0016：junrar 8.x（RAR5 支持）在 FileHeader 里使用 java.nio.file.attribute.FileTime
        // （API 26+），因此最低系统版本从 Flutter 默认的 24 提升到 26（Android 8.0）。
        // 替代方案（预编译 libarchive AAR）会带来约 2.4 MB/ABI 的 .so 体积，故未采用。
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        buildConfigField("boolean", "ENABLE_SELF_UPDATE", "$enableSelfUpdate")
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                val storeFilePath = keystoreProperties.getProperty("storeFile")?.trim()
                    ?: error("key.properties missing required property: storeFile")
                val resolvedStoreFile = rootProject.file(storeFilePath)
                check(resolvedStoreFile.exists()) {
                    "Release keystore not found: ${resolvedStoreFile.absolutePath}"
                }
                storeFile = resolvedStoreFile
                storePassword = keystoreProperties.getProperty("storePassword")
                    ?: error("key.properties missing required property: storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                    ?: error("key.properties missing required property: keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                    ?: error("key.properties missing required property: keyPassword")
                // 显式启用 v1 + v2 + v3 全套签名：AGP 8/9 在 minSdk >= 24 下默认关闭 v1 (JAR)，
                // 部分国产 ROM 与 Android 墨水屏安装器会读取 META-INF 证书，缺失 v1 会报"缺乏开发者证书"。
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        release {
            // 存在 apps/app/android/key.properties 时使用正式签名；
            // 本地开发与日常验证构建未配置时回退 debug 签名，保证 `dart run tool/ci.dart install` 正常可用。
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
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
    if (enableSelfUpdate) {
        implementation(project(":self_update_permission"))
    }
    // ADR 0010 / 0016: Android 原生 CB7 (7z/LZMA2) 与 CBR (RAR4/RAR5) 解码依赖（零 NDK ABI 体积膨胀）。
    implementation("org.apache.commons:commons-compress:1.27.1")
    implementation("org.tukaani:xz:1.10")
    implementation("com.github.junrar:junrar:8.1.2")
    // ADR 0012: Android 原生 SMB (v2/v3) 客户端（纯 JVM 字节码，零 NDK .so 增量）。
    implementation("com.hierynomus:smbj:0.13.0")
}
