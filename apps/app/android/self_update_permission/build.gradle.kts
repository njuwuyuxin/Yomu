plugins {
    id("com.android.library")
}

// 仅在启用应用内自更新（GitHub 分发版）时由 `:app` 条件引入。
// Google Play 分发构建（`--dart-define=YOMU_ENABLE_SELF_UPDATE=false`）不会依赖本模块，
// 从而在清单合并阶段彻底移除 `REQUEST_INSTALL_PACKAGES` 权限与更新专用 `FileProvider`。
android {
    namespace = "dev.komganative.self_update_permission"
    compileSdk = 36

    defaultConfig {
        minSdk = 21
    }
}
