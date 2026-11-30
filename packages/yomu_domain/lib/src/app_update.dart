/// 应用自更新的纯领域模型、SemVer 比较与检查策略。
///
/// 约束：纯 Dart，零外部依赖，所有时间判定均通过显式 `now` 注入。
library;

export 'app_update_manifest_parser.dart';

/// 更新通道：稳定版（仅正式 Release）或测试版（含 Pre-release）。
enum UpdateChannel { stable, prerelease }

extension UpdateChannelX on UpdateChannel {
  String get code => switch (this) {
    UpdateChannel.stable => 'stable',
    UpdateChannel.prerelease => 'prerelease',
  };
}

/// 从持久化的字符串解析更新通道；未知值保守回退为稳定版。
UpdateChannel updateChannelFromCode(String? code) => switch (code) {
  'prerelease' => UpdateChannel.prerelease,
  _ => UpdateChannel.stable,
};

/// 遵循 SemVer 2.0.0 优先级规则的语义化版本号。
///
/// 支持 `v` 前缀（如 `v0.2.1`）与构建号后缀（如 `0.2.1+3`，按规范不参与优先级比较）。
class SemanticVersion implements Comparable<SemanticVersion> {
  const SemanticVersion({
    required this.major,
    required this.minor,
    required this.patch,
    this.preRelease = const <String>[],
    this.buildMetadata,
  });

  final int major;
  final int minor;
  final int patch;

  /// 预发布标识分段（如 `rc.1` -> `['rc', '1']`）；空列表表示正式版。
  final List<String> preRelease;

  /// `+` 之后的构建元数据（仅保留展示，不参与优先级比较）。
  final String? buildMetadata;

  bool get isPrerelease => preRelease.isNotEmpty;

  static final RegExp _pattern = RegExp(
    r'^[vV]?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+([0-9A-Za-z.-]+))?$',
  );

  /// 尝试解析版本字符串；格式不合法或存在空预发布段时返回 `null`。
  static SemanticVersion? tryParse(String raw) {
    final trimmed = raw.trim();
    final match = _pattern.firstMatch(trimmed);
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) return null;

    final rawPre = match.group(4);
    final preParts = <String>[];
    if (rawPre != null) {
      for (final part in rawPre.split('.')) {
        if (part.isEmpty) return null;
        preParts.add(part);
      }
    }
    return SemanticVersion(
      major: major,
      minor: minor,
      patch: patch,
      preRelease: List<String>.unmodifiable(preParts),
      buildMetadata: match.group(5),
    );
  }

  @override
  int compareTo(SemanticVersion other) {
    final majorCmp = major.compareTo(other.major);
    if (majorCmp != 0) return majorCmp;
    final minorCmp = minor.compareTo(other.minor);
    if (minorCmp != 0) return minorCmp;
    final patchCmp = patch.compareTo(other.patch);
    if (patchCmp != 0) return patchCmp;

    // SemVer 2.0.0 §11.3: 同主次补丁号时，正式版 > 预发布版。
    if (preRelease.isEmpty && other.preRelease.isEmpty) return 0;
    if (preRelease.isEmpty) return 1;
    if (other.preRelease.isEmpty) return -1;

    final minLen = preRelease.length < other.preRelease.length
        ? preRelease.length
        : other.preRelease.length;
    for (var i = 0; i < minLen; i++) {
      final a = preRelease[i];
      final b = other.preRelease[i];
      if (a == b) continue;
      final aNum = int.tryParse(a);
      final bNum = int.tryParse(b);
      if (aNum != null && bNum != null) {
        return aNum.compareTo(bNum);
      }
      // SemVer 2.0.0 §11.4.3: 纯数字标识符优先级低于含非数字字符的标识符。
      if (aNum != null) return -1;
      if (bNum != null) return 1;
      return a.compareTo(b);
    }
    return preRelease.length.compareTo(other.preRelease.length);
  }

  String get canonical {
    final base = '$major.$minor.$patch';
    if (preRelease.isEmpty) return base;
    return '$base-${preRelease.join('.')}';
  }

  @override
  String toString() =>
      buildMetadata == null ? canonical : '$canonical+$buildMetadata';

  @override
  bool operator ==(Object other) =>
      other is SemanticVersion && compareTo(other) == 0;

  @override
  int get hashCode =>
      Object.hash(major, minor, patch, Object.hashAll(preRelease));
}

/// 某个 Android ABI 对应的安装包资产信息。
class UpdateApkAsset {
  const UpdateApkAsset({
    required this.abi,
    required this.url,
    required this.sha256,
    this.sizeBytes,
  });

  final String abi;
  final String url;

  /// 小写 64 位十六进制 SHA-256 摘要；用于下载完成后强制完整性校验。
  final String sha256;

  /// 安装包字节数（可选，用于下载前展示体积与进度估算）。
  final int? sizeBytes;
}

/// 发布版本元数据（由 `update-manifest.json` 或 GitHub Releases API 解析得到）。
class AppReleaseInfo {
  const AppReleaseInfo({
    required this.version,
    required this.tag,
    required this.isPrerelease,
    required this.notes,
    required this.releaseUrl,
    required this.androidAssets,
    this.publishedAt,
  });

  final String version;
  final String tag;
  final bool isPrerelease;
  final String notes;
  final String releaseUrl;
  final Map<String, UpdateApkAsset> androidAssets;
  final DateTime? publishedAt;

  /// 按设备 `Build.SUPPORTED_ABIS` 优先级选择最匹配的 APK，未命中时兜底 `universal`。
  UpdateApkAsset? selectAndroidAsset(List<String> supportedAbis) {
    for (final rawAbi in supportedAbis) {
      final abi = rawAbi.trim();
      final match = androidAssets[abi];
      if (match != null) return match;
    }
    return androidAssets['universal'];
  }
}

/// 更新检查的纯策略判定（冷却时间、静默期、版本比较与跳过版本）。
abstract final class UpdateCheckPolicy {
  static const Duration defaultAutoCheckCooldown = Duration(hours: 24);
  static const Duration defaultSnoozeDuration = Duration(days: 7);

  /// 是否处于用户主动设置的静默期内；系统时钟大幅回拨超过静默上限时保守放行。
  static bool isSnoozed({
    required DateTime now,
    required DateTime? snoozedUntil,
    Duration maxDuration = defaultSnoozeDuration,
  }) {
    if (snoozedUntil == null) return false;
    final remaining = snoozedUntil.difference(now);
    if (remaining <= Duration.zero) return false;
    if (remaining > maxDuration) return false;
    return true;
  }

  /// 自动检查是否到达冷却阈值且未处于静默期；系统时钟回拨时保守放行。
  static bool shouldAutoCheck({
    required DateTime now,
    required DateTime? lastCheckedAt,
    DateTime? snoozedUntil,
    Duration cooldown = defaultAutoCheckCooldown,
  }) {
    if (isSnoozed(now: now, snoozedUntil: snoozedUntil)) return false;
    if (lastCheckedAt == null) return true;
    final elapsed = now.difference(lastCheckedAt);
    if (elapsed.isNegative) return true;
    return elapsed >= cooldown;
  }

  /// 判断 [candidate] 是否构成对 [currentVersion] 的有效更新。
  ///
  /// - 稳定版通道自动过滤 `isPrerelease == true`；
  /// - 预发布通道同时接受正式版与预发布版，按 SemVer 比较取更新者；
  /// - 自动检查时若用户已选择忽略 [skippedVersion]，返回 `false`；
  ///   手动检查可传 `skippedVersion: null` 强制提示。
  static bool isUpdateAvailable({
    required String currentVersion,
    required AppReleaseInfo candidate,
    required UpdateChannel channel,
    String? skippedVersion,
  }) {
    if (channel == UpdateChannel.stable && candidate.isPrerelease) {
      return false;
    }
    final current = SemanticVersion.tryParse(currentVersion);
    final next = SemanticVersion.tryParse(candidate.version);
    if (current == null || next == null) return false;
    if (next.compareTo(current) <= 0) return false;

    if (skippedVersion != null && skippedVersion.trim().isNotEmpty) {
      final skipped = SemanticVersion.tryParse(skippedVersion);
      if (skipped != null && skipped.compareTo(next) == 0) {
        return false;
      }
    }
    return true;
  }
}
