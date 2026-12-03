import 'package:flutter/services.dart';
import 'package:yomu_platform/src/external_roots_models.dart';

/// SMB (v2/v3) 原生连接参数（严禁 SMBv1）。
final class SmbConnectionParams {
  const SmbConnectionParams({
    required this.rootId,
    required this.host,
    this.port = 445,
    this.shareName = '',
    this.domain = '',
    this.username = '',
    this.password = '',
  });

  final String rootId;
  final String host;
  final int port;
  final String shareName;
  final String domain;
  final String username;
  final String password;

  Map<String, Object?> toMap() => <String, Object?>{
    'rootId': rootId,
    'host': host,
    'port': port,
    'shareName': shareName,
    'domain': domain,
    'username': username,
    'password': password,
  };
}

/// SMB 服务器暴露的单个共享卷描述。
final class SmbShareInfo {
  const SmbShareInfo({required this.name, this.remark = ''});

  final String name;
  final String remark;
}

/// SMB 目录列举返回的单个条目。
final class SmbEntryInfo {
  const SmbEntryInfo({
    required this.relativePath,
    required this.name,
    required this.isDirectory,
    this.sizeBytes = 0,
    this.lastModifiedMs = 0,
  });

  final String relativePath;
  final String name;
  final bool isDirectory;
  final int sizeBytes;
  final int lastModifiedMs;
}

/// 平台原生 SMB (v2/v3) 客户端通道契约（`yomu/smb`，ADR 0012）。
abstract interface class SmbBridge {
  /// 测试与 SMB 共享或目录的连通性与认证。
  Future<bool> testConnection(
    SmbConnectionParams params, {
    String remotePath = '/',
  });

  /// 枚举 SMB 主机上的可见磁盘共享列表（过滤 `IPC$` 等隐藏管理共享）。
  Future<List<SmbShareInfo>> listShares(SmbConnectionParams params);

  /// 枚举指定共享子目录下的条目（`recursive: true` 用于整棵子树扫描）。
  Future<List<SmbEntryInfo>> listDirectory(
    SmbConnectionParams params, {
    String remotePath = '/',
    bool recursive = false,
  });

  /// 最近一次对指定 `rootId` 执行递归 `listDirectory` 的完整性状态。
  ExternalTreeListingStatus lastListingStatus(String rootId);

  /// 查询共享内单个文件的总字节长度。
  Future<int?> fileLength(SmbConnectionParams params, String relativePath);

  /// 原位读取共享内文件 `[offset, offset + length)` 区间字节（零整文件拷贝）。
  Future<Uint8List?> readFileRange(
    SmbConnectionParams params,
    String relativePath,
    int offset,
    int length,
  );

  /// 关闭并释放指定 `rootId` 对应的底层 SMB 连接池。
  Future<void> closeSession(String rootId);
}

/// 基于 `yomu/smb` MethodChannel 的 SMB 桥接实现。
final class ChannelSmbBridge implements SmbBridge {
  ChannelSmbBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('yomu/smb');

  final MethodChannel _channel;
  final Map<String, ExternalTreeListingStatus> _lastListingStatus =
      <String, ExternalTreeListingStatus>{};

  @override
  ExternalTreeListingStatus lastListingStatus(String rootId) =>
      _lastListingStatus[rootId] ?? const ExternalTreeListingStatus();

  @override
  Future<bool> testConnection(
    SmbConnectionParams params, {
    String remotePath = '/',
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>(
        'testConnection',
        <String, Object?>{...params.toMap(), 'remotePath': remotePath},
      );
      return ok ?? false;
    } on MissingPluginException {
      throw const ExternalRootException(
        ExternalRootErrorKind.unsupported,
        'SMB native plugin is not available on this platform',
      );
    } on PlatformException catch (e) {
      throw _mapSmbPlatformException(e);
    }
  }

  @override
  Future<List<SmbShareInfo>> listShares(SmbConnectionParams params) async {
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'listShares',
        params.toMap(),
      );
      if (raw == null) return const <SmbShareInfo>[];
      final out = <SmbShareInfo>[];
      for (final item in raw) {
        if (item is! Map<Object?, Object?>) continue;
        final name = item['name'];
        if (name is! String || name.isEmpty) continue;
        out.add(
          SmbShareInfo(name: name, remark: (item['remark'] as String?) ?? ''),
        );
      }
      return out;
    } on MissingPluginException {
      throw const ExternalRootException(
        ExternalRootErrorKind.unsupported,
        'SMB native plugin is not available on this platform',
      );
    } on PlatformException catch (e) {
      throw _mapSmbPlatformException(e);
    }
  }

  @override
  Future<List<SmbEntryInfo>> listDirectory(
    SmbConnectionParams params, {
    String remotePath = '/',
    bool recursive = false,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'listDirectory',
        <String, Object?>{
          ...params.toMap(),
          'remotePath': remotePath,
          'recursive': recursive,
        },
      );
      final parsed = parseSmbDirectoryListing(raw);
      if (recursive) {
        _lastListingStatus[params.rootId] = parsed.status;
      }
      return parsed.entries;
    } on MissingPluginException {
      throw const ExternalRootException(
        ExternalRootErrorKind.unsupported,
        'SMB native plugin is not available on this platform',
      );
    } on PlatformException catch (e) {
      throw _mapSmbPlatformException(e);
    }
  }

  @override
  Future<int?> fileLength(
    SmbConnectionParams params,
    String relativePath,
  ) async {
    try {
      return await _channel.invokeMethod<int>('fileLength', <String, Object?>{
        ...params.toMap(),
        'relativePath': relativePath,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      throw _mapSmbPlatformException(e);
    }
  }

  @override
  Future<Uint8List?> readFileRange(
    SmbConnectionParams params,
    String relativePath,
    int offset,
    int length,
  ) async {
    if (length <= 0) return Uint8List(0);
    try {
      return await _channel.invokeMethod<Uint8List>(
        'readFileRange',
        <String, Object?>{
          ...params.toMap(),
          'relativePath': relativePath,
          'offset': offset,
          'length': length,
        },
      );
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      throw _mapSmbPlatformException(e);
    }
  }

  @override
  Future<void> closeSession(String rootId) async {
    _lastListingStatus.remove(rootId);
    try {
      await _channel.invokeMethod<void>('closeSession', <String, Object?>{
        'rootId': rootId,
      });
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }
}

/// SMB 目录枚举结果（含条目与完整性状态）。
final class SmbDirectoryListing {
  const SmbDirectoryListing({
    required this.entries,
    this.status = const ExternalTreeListingStatus(),
  });

  final List<SmbEntryInfo> entries;
  final ExternalTreeListingStatus status;
}

/// 兼容两种原生返回：新版 `Map{entries, complete, unreadableDirs, depthLimited}` 与旧版条目数组。
SmbDirectoryListing parseSmbDirectoryListing(Object? raw) {
  if (raw is Map<Object?, Object?>) {
    final depthLimited = raw['depthLimited'] == true;
    final complete = raw['complete'] != false && !depthLimited;
    final unreadableDirs = (raw['unreadableDirs'] as int?) ?? 0;
    return SmbDirectoryListing(
      entries: _parseSmbEntries(raw['entries']),
      status: ExternalTreeListingStatus(
        complete: complete,
        unreadableDirs: unreadableDirs,
        depthLimited: depthLimited,
      ),
    );
  }
  return SmbDirectoryListing(entries: _parseSmbEntries(raw));
}

List<SmbEntryInfo> _parseSmbEntries(Object? raw) {
  if (raw is! List<Object?>) return const <SmbEntryInfo>[];
  final out = <SmbEntryInfo>[];
  for (final item in raw) {
    if (item is! Map<Object?, Object?>) continue;
    final rel = item['relativePath'];
    final name = item['name'];
    if (rel is! String || name is! String) continue;
    out.add(
      SmbEntryInfo(
        relativePath: rel,
        name: name,
        isDirectory: item['isDirectory'] == true,
        sizeBytes: (item['sizeBytes'] as int?) ?? 0,
        lastModifiedMs: (item['lastModifiedMs'] as int?) ?? 0,
      ),
    );
  }
  return out;
}

ExternalRootException _mapSmbPlatformException(PlatformException e) {
  final kind = switch (e.code) {
    'AUTH_FAILED' => ExternalRootErrorKind.authFailed,
    'NOT_FOUND' => ExternalRootErrorKind.notFound,
    'NETWORK_ERROR' => ExternalRootErrorKind.networkUnreachable,
    'TREE_INCOMPLETE' => ExternalRootErrorKind.treeIncomplete,
    'UNSUPPORTED' => ExternalRootErrorKind.unsupported,
    _ => ExternalRootErrorKind.ioError,
  };
  return ExternalRootException(kind, e.message ?? e.code);
}
