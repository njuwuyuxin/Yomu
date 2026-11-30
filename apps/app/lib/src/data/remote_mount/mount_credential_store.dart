import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu/src/data/secure_storage.dart';

/// 网盘外部挂载根目录的认证凭据安全存储（Android Keystore / iOS Keychain）。
///
/// 按 `rootId` 隔离存取 `{username, password}`；卸载目录时同步清除对应条目。
final class MountCredentialStore {
  MountCredentialStore({FlutterSecureStorage? storage})
    : _storage = storage ?? createAppSecureStorage(),
      _memory = null;

  /// 无平台插件依赖的内存实现（供单测与离线测试使用）。
  MountCredentialStore.inMemory([Map<String, MountCredentials>? seed])
    : _storage = null,
      _memory = <String, MountCredentials>{...?seed};

  static const String _keyPrefix = 'yomu_mount_cred_v1_';

  final FlutterSecureStorage? _storage;
  final Map<String, MountCredentials>? _memory;

  Future<MountCredentials> read(String rootId) async {
    if (rootId.isEmpty) return const MountCredentials();
    final mem = _memory;
    if (mem != null) return mem[rootId] ?? const MountCredentials();
    try {
      final raw = await _storage!.read(key: '$_keyPrefix$rootId');
      if (raw == null || raw.isEmpty) return const MountCredentials();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        return MountCredentials.fromJson(decoded);
      }
      return const MountCredentials();
    } on MissingPluginException {
      return const MountCredentials();
    } on PlatformException {
      return const MountCredentials();
    } on FormatException {
      return const MountCredentials();
    }
  }

  Future<void> save(String rootId, MountCredentials credentials) async {
    if (rootId.isEmpty) return;
    if (credentials.isAnonymous) {
      await delete(rootId);
      return;
    }
    final mem = _memory;
    if (mem != null) {
      mem[rootId] = credentials;
      return;
    }
    try {
      await _storage!.write(
        key: '$_keyPrefix$rootId',
        value: jsonEncode(credentials.toJson()),
      );
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  Future<void> delete(String rootId) async {
    if (rootId.isEmpty) return;
    final mem = _memory;
    if (mem != null) {
      mem.remove(rootId);
      return;
    }
    try {
      await _storage!.delete(key: '$_keyPrefix$rootId');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }
}
