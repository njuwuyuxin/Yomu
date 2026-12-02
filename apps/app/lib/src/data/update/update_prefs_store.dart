import 'dart:convert';

import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yomu/src/data/secure_storage.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 本机自更新偏好与检查状态（与跨设备用户设置备份隔离，不污染 `AppSettings`）。
class UpdatePrefs {
  const UpdatePrefs({
    this.autoCheckEnabled = true,
    this.channel = UpdateChannel.stable,
    this.channelSelectorUnlocked = false,
    this.skippedVersion,
    this.lastCheckedAtMs,
    this.snoozedUntilMs,
    this.releasesApiEtag,
  });

  static const UpdatePrefs defaults = UpdatePrefs();

  final bool autoCheckEnabled;
  final UpdateChannel channel;
  final bool channelSelectorUnlocked;
  final String? skippedVersion;
  final int? lastCheckedAtMs;

  /// 用户点击「七天内不提示新版本」后记录的静默截止时间（UTC 毫秒时间戳）。
  final int? snoozedUntilMs;

  /// Pre-release 通道查询 GitHub Releases API 时的 `ETag`，用于命中 304 节省配额。
  final String? releasesApiEtag;

  DateTime? get lastCheckedAt => lastCheckedAtMs == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(lastCheckedAtMs!, isUtc: true);

  DateTime? get snoozedUntil => snoozedUntilMs == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(snoozedUntilMs!, isUtc: true);

  UpdatePrefs copyWith({
    bool? autoCheckEnabled,
    UpdateChannel? channel,
    bool? channelSelectorUnlocked,
    Object? skippedVersion = _unset,
    Object? lastCheckedAtMs = _unset,
    Object? snoozedUntilMs = _unset,
    Object? releasesApiEtag = _unset,
  }) => UpdatePrefs(
    autoCheckEnabled: autoCheckEnabled ?? this.autoCheckEnabled,
    channel: channel ?? this.channel,
    channelSelectorUnlocked:
        channelSelectorUnlocked ?? this.channelSelectorUnlocked,
    skippedVersion: identical(skippedVersion, _unset)
        ? this.skippedVersion
        : skippedVersion as String?,
    lastCheckedAtMs: identical(lastCheckedAtMs, _unset)
        ? this.lastCheckedAtMs
        : lastCheckedAtMs as int?,
    snoozedUntilMs: identical(snoozedUntilMs, _unset)
        ? this.snoozedUntilMs
        : snoozedUntilMs as int?,
    releasesApiEtag: identical(releasesApiEtag, _unset)
        ? this.releasesApiEtag
        : releasesApiEtag as String?,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'autoCheckEnabled': autoCheckEnabled,
    'channel': channel.code,
    'channelSelectorUnlocked': channelSelectorUnlocked,
    if (skippedVersion != null && skippedVersion!.isNotEmpty)
      'skippedVersion': skippedVersion,
    if (lastCheckedAtMs != null) 'lastCheckedAtMs': lastCheckedAtMs,
    if (snoozedUntilMs != null) 'snoozedUntilMs': snoozedUntilMs,
    if (releasesApiEtag != null && releasesApiEtag!.isNotEmpty)
      'releasesApiEtag': releasesApiEtag,
  };

  factory UpdatePrefs.fromJson(Map<String, Object?> json) {
    final channel = updateChannelFromCode(
      json['channel'] is String ? json['channel']! as String : null,
    );
    return UpdatePrefs(
      autoCheckEnabled: json['autoCheckEnabled'] is bool
          ? json['autoCheckEnabled']! as bool
          : true,
      channel: channel,
      channelSelectorUnlocked: json['channelSelectorUnlocked'] is bool
          ? json['channelSelectorUnlocked']! as bool
          : channel == UpdateChannel.prerelease,
      skippedVersion: _nonEmptyString(json['skippedVersion']),
      lastCheckedAtMs: json['lastCheckedAtMs'] is int
          ? json['lastCheckedAtMs']! as int
          : null,
      snoozedUntilMs: json['snoozedUntilMs'] is int
          ? json['snoozedUntilMs']! as int
          : null,
      releasesApiEtag: _nonEmptyString(json['releasesApiEtag']),
    );
  }

  static const Object _unset = Object();
}

String? _nonEmptyString(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

abstract interface class UpdatePrefsStore {
  Future<UpdatePrefs> load();
  Future<void> update(UpdatePrefs Function(UpdatePrefs current) mutate);
}

class SecureUpdatePrefsStore implements UpdatePrefsStore {
  SecureUpdatePrefsStore({FlutterSecureStorage? storage})
    : _storage = storage ?? createAppSecureStorage();

  static const String _key = 'yomu.update_prefs.v1';

  final FlutterSecureStorage _storage;
  Future<void> _queue = Future<void>.value();

  @override
  Future<UpdatePrefs> load() async {
    final String? raw;
    try {
      raw = await _storage.read(key: _key);
    } on Exception {
      return UpdatePrefs.defaults;
    }
    if (raw == null || raw.isEmpty) return UpdatePrefs.defaults;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return UpdatePrefs.defaults;
      return UpdatePrefs.fromJson(decoded);
    } on FormatException {
      return UpdatePrefs.defaults;
    }
  }

  @override
  Future<void> update(UpdatePrefs Function(UpdatePrefs current) mutate) {
    final next = _queue.then((_) async {
      final updated = mutate(await load());
      try {
        await _storage.write(key: _key, value: jsonEncode(updated.toJson()));
      } on Exception catch (error) {
        AppLogger.instance.warning(
          'UpdatePrefsStore',
          'write failed',
          error: error,
        );
      }
    });
    _queue = next;
    return next;
  }
}

class InMemoryUpdatePrefsStore implements UpdatePrefsStore {
  InMemoryUpdatePrefsStore([this.prefs = UpdatePrefs.defaults]);

  UpdatePrefs prefs;

  @override
  Future<UpdatePrefs> load() async => prefs;

  @override
  Future<void> update(UpdatePrefs Function(UpdatePrefs current) mutate) async {
    prefs = mutate(prefs);
  }
}
