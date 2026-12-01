import 'dart:io';

import 'package:flutter/services.dart';
import 'package:yomu_platform/src/external_roots_local.dart';
import 'package:yomu_platform/src/external_roots_models.dart';

export 'package:yomu_platform/src/external_roots_models.dart';

/// 基于 `yomu/external_roots` MethodChannel + 普通文件系统本地目录兜底的实现。
class ChannelExternalRootsBridge
    implements ExternalRootsBridge, ExternalTreeListingBridge {
  ChannelExternalRootsBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('yomu/external_roots');

  final MethodChannel _channel;

  /// 最近一次 `listTree` 的完整性（按挂载根 id），供增量扫描决定能否清理索引。
  final Map<String, ExternalTreeListingStatus> _lastListingStatus =
      <String, ExternalTreeListingStatus>{};

  @override
  Future<MountedExternalRoot?> pickDirectory() async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'pickDirectory',
      );
      if (raw == null) return null;
      final uri = raw['uriOrBookmark'];
      final name = raw['displayName'];
      final kindRaw = raw['kind'];
      if (uri is! String || uri.isEmpty) return null;
      final kind = kindRaw is String
          ? ExternalRootKind.parse(kindRaw)
          : ExternalRootKind.localDirectory;
      return MountedExternalRoot(
        id: 'root_${DateTime.now().microsecondsSinceEpoch}',
        displayName: (name is String && name.trim().isNotEmpty)
            ? name.trim()
            : uri.replaceAll(r'\', '/').split('/').last,
        uriOrBookmark: uri,
        kind: kind,
        hasNomedia: raw['hasNomedia'] == true,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async {
    final listing = await _listTreeWithStatus(root);
    _lastListingStatus[root.id] = listing.status;
    return listing.entries;
  }

  @override
  ExternalTreeListingStatus lastListingStatus(MountedExternalRoot root) =>
      _lastListingStatus[root.id] ?? const ExternalTreeListingStatus();

  Future<ExternalTreeListing> _listTreeWithStatus(
    MountedExternalRoot root,
  ) async {
    if (root.kind.isRemote) {
      throw ExternalRootException(
        ExternalRootErrorKind.unsupported,
        'Remote root ${root.kind.name} requires a remote bridge',
      );
    }
    if (root.kind == ExternalRootKind.localDirectory) {
      return listLocalDirectoryTree(root.uriOrBookmark);
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'listTree',
        <String, Object?>{
          'uriOrBookmark': root.uriOrBookmark,
          'kind': root.kind.name,
        },
      );
      return _parseListing(raw);
    } on MissingPluginException {
      throw const ExternalRootException(
        ExternalRootErrorKind.unsupported,
        'External directory listing is not available on this platform',
      );
    } on PlatformException catch (error) {
      final kind = error.code == 'PERMISSION_DENIED'
          ? ExternalRootErrorKind.permissionRevoked
          : ExternalRootErrorKind.ioError;
      throw ExternalRootException(kind, error.message ?? error.code);
    }
  }

  ExternalTreeListing _parseListing(Object? raw) =>
      parseExternalTreeListing(raw);

  @override
  Future<bool> checkPermission(MountedExternalRoot root) async {
    if (root.kind.isRemote) return false;
    if (root.kind == ExternalRootKind.localDirectory) {
      return Directory(root.uriOrBookmark).exists();
    }
    try {
      final ok = await _channel.invokeMethod<bool>(
        'checkPermission',
        <String, Object?>{
          'uriOrBookmark': root.uriOrBookmark,
          'kind': root.kind.name,
        },
      );
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> ensureNomedia(MountedExternalRoot root) async {
    if (!root.kind.supportsNomedia) return false;
    if (root.kind == ExternalRootKind.localDirectory) {
      try {
        final marker = File('${root.uriOrBookmark}/.nomedia');
        if (!await marker.exists()) {
          await marker.create(recursive: true);
        }
        return true;
      } on FileSystemException {
        return false;
      }
    }
    try {
      final ok = await _channel.invokeMethod<bool>(
        'ensureNomedia',
        <String, Object?>{
          'uriOrBookmark': root.uriOrBookmark,
          'kind': root.kind.name,
        },
      );
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<int?> fileLength(String uri, {MountedExternalRoot? root}) async {
    if (root != null && root.kind.isRemote) return null;
    if (!uri.startsWith('content://') &&
        (root == null || root.kind == ExternalRootKind.localDirectory)) {
      if (!_isAbsoluteLocalPath(uri)) {
        throw ExternalRootException(
          ExternalRootErrorKind.ioError,
          'Refusing to read a non-absolute external path: $uri',
        );
      }
      try {
        return await File(uri).length();
      } on FileSystemException {
        return null;
      }
    }
    try {
      return await _channel.invokeMethod<int>('fileLength', <String, Object?>{
        'uri': uri,
        'rootUriOrBookmark': root?.uriOrBookmark,
        'kind': root?.kind.name,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      _rethrowIfPermissionDenied(error, uri);
      return null;
    }
  }

  @override
  Future<Uint8List?> readFileRange(
    String uri,
    int offset,
    int length, {
    MountedExternalRoot? root,
  }) async {
    if (length <= 0) return Uint8List(0);
    if (root != null && root.kind.isRemote) return null;
    if (!uri.startsWith('content://') &&
        (root == null || root.kind == ExternalRootKind.localDirectory)) {
      if (!_isAbsoluteLocalPath(uri)) {
        throw ExternalRootException(
          ExternalRootErrorKind.ioError,
          'Refusing to read a non-absolute external path: $uri',
        );
      }
      RandomAccessFile? raf;
      try {
        raf = await File(uri).open();
        await raf.setPosition(offset);
        return await raf.read(length);
      } on FileSystemException catch (error) {
        final code = error.osError?.errorCode;
        if (code == 5 || code == 13) {
          throw ExternalRootException(
            ExternalRootErrorKind.permissionRevoked,
            error.message,
          );
        }
        return null;
      } finally {
        await raf?.close();
      }
    }
    try {
      return await _channel.invokeMethod<Uint8List>(
        'readFileRange',
        <String, Object?>{
          'uri': uri,
          'offset': offset,
          'length': length,
          'rootUriOrBookmark': root?.uriOrBookmark,
          'kind': root?.kind.name,
        },
      );
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      _rethrowIfPermissionDenied(error, uri);
      return null;
    }
  }

  static bool _isAbsoluteLocalPath(String path) =>
      path.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);

  static void _rethrowIfPermissionDenied(PlatformException error, String uri) {
    if (error.code == 'PERMISSION_DENIED') {
      throw ExternalRootException(
        ExternalRootErrorKind.permissionRevoked,
        error.message ?? uri,
      );
    }
  }

  @override
  Future<bool> triggerCloudDownload(
    String uri, {
    MountedExternalRoot? root,
  }) async {
    if (root != null && root.kind.isRemote) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'triggerCloudDownload',
        <String, Object?>{
          'uri': uri,
          'rootUriOrBookmark': root?.uriOrBookmark,
          'kind': root?.kind.name,
        },
      );
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> releasePermission(MountedExternalRoot root) async {
    if (root.kind == ExternalRootKind.localDirectory || root.kind.isRemote) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('releasePermission', <String, Object?>{
        'uriOrBookmark': root.uriOrBookmark,
        'kind': root.kind.name,
      });
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }
}

/// 兼容两种原生返回：新版 `Map{entries, complete, ...}` 与旧版条目数组。
ExternalTreeListing parseExternalTreeListing(Object? raw) {
  if (raw is Map<Object?, Object?>) {
    final entriesRaw = raw['entries'];
    return ExternalTreeListing(
      entries: entriesRaw is List<Object?>
          ? <ExternalTreeEntry>[
              for (final item in entriesRaw)
                if (parseExternalTreeEntry(item) case final ExternalTreeEntry e)
                  e,
            ]
          : const <ExternalTreeEntry>[],
      complete: raw['complete'] != false,
      unreadableDirs: (raw['unreadableDirs'] as int?) ?? 0,
      depthLimited: raw['depthLimited'] == true,
    );
  }
  return ExternalTreeListing(
    entries: raw is List<Object?>
        ? <ExternalTreeEntry>[
            for (final item in raw)
              if (parseExternalTreeEntry(item) case final ExternalTreeEntry e)
                e,
          ]
        : const <ExternalTreeEntry>[],
  );
}
