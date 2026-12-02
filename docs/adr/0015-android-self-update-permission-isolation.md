# ADR 0015: Android 应用内自更新权限隔离（`:self_update_permission` 与 `REQUEST_INSTALL_PACKAGES`）

- **状态**：已采纳（补记，2026-12-02）
- **关联文档**：[docs/ci.md](../ci.md) §6.3
- **相关代码**：
  - `apps/app/lib/src/config/distribution_config.dart`
  - `apps/app/android/settings.gradle.kts`
  - `apps/app/android/app/build.gradle.kts`
  - `apps/app/android/self_update_permission/build.gradle.kts`
  - `apps/app/android/self_update_permission/src/main/AndroidManifest.xml`
  - `apps/app/android/app/src/main/kotlin/dev/komganative/komga_native/AppUpdaterHandler.kt`
  - `apps/app/lib/src/data/update/app_update_repository.dart`
  - `apps/app/test/platform/android_manifest_test.dart`

## 背景

Yomu 的主要分发渠道为 **GitHub Releases**（直接分发正式签名的分 ABI / 通用 Android APK），同时保留未来上架 **Google Play** 及其他合规应用商店的能力。

在 Android 8.0+（API 26+）上，应用内下载 APK 并唤起系统包安装器（`ACTION_INSTALL_PACKAGE` / `ACTION_VIEW` + `FileProvider`）必须声明敏感权限 **`android.permission.REQUEST_INSTALL_PACKAGES`**。这是全应用**唯一**允许自装 APK 的高危权限，在应用商店合规审查中面临严格限制：

- **Google Play 政策**：自 2022 年起，Google Play 严格禁止非应用商店/浏览器/文件管理类 App 携带 `REQUEST_INSTALL_PACKAGES`，一旦 `AndroidManifest.xml` 中出现该权限（哪怕运行时从未调用），提交审核会被直接拒审甚至下架；
- **安全攻击面**：若自更新链路缺乏完整性校验或误用外部可读路径，可能引发中间人替换 APK 风险。

## 决策

引入独立的 Android Library 子模块 **`:self_update_permission`** 承载 `REQUEST_INSTALL_PACKAGES` 与更新专用 `FileProvider`，并通过单一编译期开关 **`YOMU_ENABLE_SELF_UPDATE`** 同时控制 Dart 代码与 Android Gradle 清单合并：

1. **主清单零声明（硬约束）**：
   - `apps/app/android/app/src/main/AndroidManifest.xml` **严禁**声明 `REQUEST_INSTALL_PACKAGES`；
   - 该权限以及 `androidx.core.content.FileProvider`（`authorities="${applicationId}.update_file_provider"`，仅授权应用私有更新目录 `yomu_update_file_paths.xml`）全部隔离在 `apps/app/android/self_update_permission/src/main/AndroidManifest.xml`。
2. **单一真相源编译开关（`YOMU_ENABLE_SELF_UPDATE`）**：
   - **Dart 侧**（`distribution_config.dart`）：`const bool kSelfUpdateEnabled = bool.fromEnvironment('YOMU_ENABLE_SELF_UPDATE', defaultValue: true);`。为 `false` 时彻底隐藏应用内更新 UI 与自动检测逻辑；
   - **Gradle 侧**（`apps/app/android/app/build.gradle.kts`）：`resolveEnableSelfUpdate()` 自动解码 Flutter 传入的 Base64 `dart-defines`（及显式 `-PYOMU_ENABLE_SELF_UPDATE`），仅当 `enableSelfUpdate == true` 时才执行 `implementation(project(":self_update_permission"))`；
   - **Kotlin 原生侧**（`AppUpdaterHandler.kt`）：同步检查 `BuildConfig` / 编译开关，禁用状态下 `installApk` 直接拒绝。
3. **分发渠道构建矩阵**：
   - **GitHub 分发版（默认）**：`flutter build apk --release`（或 `--dart-define=YOMU_ENABLE_SELF_UPDATE=true`）→ 合并 `:self_update_permission`，启用应用内检查更新（稳定版 / 测试版双通道）、下载与唤起系统安装器；
   - **Google Play / 应用商店分发版**：`flutter build appbundle --release --dart-define=YOMU_ENABLE_SELF_UPDATE=false` → Gradle 跳过 `:self_update_permission`，最终合并清单**完全不含** `REQUEST_INSTALL_PACKAGES` 与更新 `FileProvider`，且 UI 无任何自更新入口；
   - **iOS**：始终不具备侧载 APK 安装能力，iOS 侧仅保留版本提示/跳转发布页，无对应安装权限。
4. **下载完整性与安全约束**：
   - 更新清单（`update-manifest.json`）仅从公开 GitHub Releases 拉取；
   - 下载 APK 落盘至应用私有更新目录（`getApplicationSupportDirectory()/updates`），调起系统安装器前**强制校验 SHA-256 摘要**，校验不匹配立即删除临时文件并拒绝安装；
   - 只允许升级包与当前安装签名一致（Android 系统包管理器在安装阶段强制校验签名一致性）。

## 理由

- **比 `tools:node="remove"` 更彻底**：通过条件引入独立 Gradle 子模块而非事后覆盖合并清单，商店版构建产物从依赖图源头即不存在该权限与 `FileProvider`，避免因第三方库或合并顺序失误造成权限残留；
- **单一编译开关防漂移**：Dart 与 Gradle 共同读取同一 `--dart-define=YOMU_ENABLE_SELF_UPDATE=false`，无需维护两套容易遗漏的 flavor 配置文件；
- **零第三方依赖膨胀**：`:self_update_permission` 仅含清单与极简 `build.gradle.kts`，不引入额外二进制库。

## 权衡与合规注意事项

- **商店上架前必检**：提交 Google Play / 华为 / 小米等禁止应用内自更新的商店时，**必须**使用 `--dart-define=YOMU_ENABLE_SELF_UPDATE=false` 构建，并在提审前通过 `apkanalyzer manifest permissions` / Bundle Inspector 复核产物不含 `REQUEST_INSTALL_PACKAGES`；
- **GitHub 侧载体验**：用户首次在 Android 8+ 上通过 Yomu 安装更新时，系统会要求授予「允许安装来自此来源的应用」开关，由 `AppUpdaterHandler` 引导跳转系统设置页。

## 验证

- `apps/app/test/platform/android_manifest_test.dart`：
  - 断言主清单 `android/app/src/main/AndroidManifest.xml` 绝不出现 `REQUEST_INSTALL_PACKAGES`；
  - 断言 `:self_update_permission` 清单声明了 `REQUEST_INSTALL_PACKAGES` 与更新专用 `FileProvider`；
  - 断言 `android/app/build.gradle.kts` 仅在开关开启时条件引入 `implementation(project(":self_update_permission"))`。
- `apps/app/test/data/app_update_repository_test.dart`：覆盖更新清单解析、ABI 匹配、SHA-256 校验失败阻断安装与旧包清理。
