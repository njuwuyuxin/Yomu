import 'dart:typed_data';

import 'package:yomu_platform/yomu_platform.dart';

/// 组合外部挂载根目录桥接器：按 `root.kind` 透明路由到本地（SAF/iOS/目录）、WebDAV 或 SMB 桥接实现。
final class CompositeExternalRootsBridge
    implements ExternalRootsBridge, ExternalTreeListingBridge {
  CompositeExternalRootsBridge({
    required ExternalRootsBridge local,
    ExternalRootsBridge? webdav,
    ExternalRootsBridge? smb,
  }) : _local = local,
       _webdav = webdav,
       _smb = smb;

  final ExternalRootsBridge _local;
  final ExternalRootsBridge? _webdav;
  final ExternalRootsBridge? _smb;

  ExternalRootsBridge _resolve(MountedExternalRoot? root, {String? uri}) {
    final kind = root?.kind;
    if (kind == ExternalRootKind.webdav) {
      return _webdav ??
          (throw const ExternalRootException(
            ExternalRootErrorKind.unsupported,
            'WebDAV bridge is not configured',
          ));
    }
    if (kind == ExternalRootKind.smb) {
      return _smb ??
          (throw const ExternalRootException(
            ExternalRootErrorKind.unsupported,
            'SMB bridge is not configured',
          ));
    }
    if (kind == null && uri != null) {
      final lower = uri.toLowerCase();
      if ((lower.startsWith('http://') || lower.startsWith('https://')) &&
          _webdav != null) {
        return _webdav;
      }
      if (lower.startsWith('smb://') && _smb != null) {
        return _smb;
      }
    }
    return _local;
  }

  @override
  Future<MountedExternalRoot?> pickDirectory() => _local.pickDirectory();

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async =>
      _resolve(root).listTree(root);

  @override
  ExternalTreeListingStatus lastListingStatus(MountedExternalRoot root) {
    final bridge = _resolve(root);
    if (bridge is ExternalTreeListingBridge) {
      return (bridge as ExternalTreeListingBridge).lastListingStatus(root);
    }
    return const ExternalTreeListingStatus();
  }

  @override
  Future<bool> checkPermission(MountedExternalRoot root) async {
    if (root.kind == ExternalRootKind.webdav && _webdav == null) return false;
    if (root.kind == ExternalRootKind.smb && _smb == null) return false;
    return _resolve(root).checkPermission(root);
  }

  @override
  Future<bool> ensureNomedia(MountedExternalRoot root) {
    if (!root.kind.supportsNomedia) return Future<bool>.value(false);
    return _local.ensureNomedia(root);
  }

  @override
  Future<int?> fileLength(String uri, {MountedExternalRoot? root}) async =>
      _resolve(root, uri: uri).fileLength(uri, root: root);

  @override
  Future<Uint8List?> readFileRange(
    String uri,
    int offset,
    int length, {
    MountedExternalRoot? root,
  }) async =>
      _resolve(root, uri: uri).readFileRange(uri, offset, length, root: root);

  @override
  Future<bool> triggerCloudDownload(
    String uri, {
    MountedExternalRoot? root,
  }) async => _resolve(root, uri: uri).triggerCloudDownload(uri, root: root);

  @override
  Future<void> releasePermission(MountedExternalRoot root) async {
    if (root.kind == ExternalRootKind.webdav && _webdav == null) return;
    if (root.kind == ExternalRootKind.smb && _smb == null) return;
    await _resolve(root).releasePermission(root);
  }
}
