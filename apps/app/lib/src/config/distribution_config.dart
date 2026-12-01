/// 编译期分发渠道配置（单一真相源）。
///
/// - **GitHub 分发版（默认）**：`kSelfUpdateEnabled == true`
/// - **Google Play / 商店分发版**：构建时传 `--dart-define=YOMU_ENABLE_SELF_UPDATE=false`
///   Android Gradle 会同步解码同一参数并跳过 `:self_update_permission`，
///   保证打出的 AAB/APK 不含 `REQUEST_INSTALL_PACKAGES` 权限且 UI 无任何自更新入口。
const bool kSelfUpdateEnabled = bool.fromEnvironment(
  'YOMU_ENABLE_SELF_UPDATE',
  defaultValue: true,
);

/// 更新源 GitHub 仓库所有者（允许构建期覆写，便于 fork 自建分发）。
const String kUpdateRepoOwner = String.fromEnvironment(
  'YOMU_UPDATE_REPO_OWNER',
  defaultValue: 'njuwuyuxin',
);

/// 更新源 GitHub 仓库名。
const String kUpdateRepoName = String.fromEnvironment(
  'YOMU_UPDATE_REPO_NAME',
  defaultValue: 'Yomu',
);

/// 问题反馈与日志上报的推荐收件邮箱（构建期可选注入，留空时不展示特定地址）。
const String kSupportEmail = String.fromEnvironment(
  'YOMU_SUPPORT_EMAIL',
  defaultValue: '',
);
