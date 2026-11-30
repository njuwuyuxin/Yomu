/// 应用自更新的密封错误分类：UI 只 `switch` 枚举，绝不处理裸异常或底层 HTTP 细节。
enum AppUpdateFailureKind {
  /// 网络不可达、超时或 HTTP 异常。
  network,

  /// GitHub Releases API 触发匿名限流（仅 Pre-release 通道可能遇到）。
  rateLimited,

  /// Manifest 或响应 JSON 损坏/缺少关键字段。
  parseFailed,

  /// 当前设备架构没有可用的 APK 资产。
  noCompatibleAsset,

  /// 下载完成后的 SHA-256 校验不匹配（文件损坏或被篡改）。
  checksumMismatch,

  /// 缺少 Android「安装未知应用」权限，等待用户授权。
  permissionRequired,

  /// 调起系统安装器失败。
  installFailed,

  /// 当前平台或分发渠道不支持应用内自更新。
  unsupported,

  /// 用户主动取消下载。
  cancelled,
}

class AppUpdateFailure implements Exception {
  const AppUpdateFailure(this.kind, {this.detail});

  final AppUpdateFailureKind kind;
  final String? detail;

  @override
  String toString() => detail == null
      ? 'AppUpdateFailure($kind)'
      : 'AppUpdateFailure($kind: $detail)';
}
