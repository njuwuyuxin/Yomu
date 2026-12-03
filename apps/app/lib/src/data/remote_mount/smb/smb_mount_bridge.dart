import 'dart:typed_data';

import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// SMB (v2/v3) 外部目录挂载桥接实现（实现 [ExternalRootsBridge] 与 [ExternalTreeListingBridge]，支持主备主机切换）。
final class SmbMountBridge
    implements ExternalRootsBridge, ExternalTreeListingBridge {
  SmbMountBridge({
    required SmbBridge smb,
    required MountCredentialStore credentials,
  }) : _smb = smb,
       _credentials = credentials;

  final SmbBridge _smb;
  final MountCredentialStore _credentials;

  /// 按 `rootId` 记住当前活跃主机（主地址 vs 备用地址）。
  final Map<String, bool> _usingFallback = <String, bool>{};

  /// 最近一次 `listTree` 的枚举完整性状态（按 `rootId`）。
  final Map<String, ExternalTreeListingStatus> _lastListingStatus =
      <String, ExternalTreeListingStatus>{};

  Future<bool> testEndpoint({
    required SmbMountConfig config,
    required MountCredentials credentials,
    String rootId = '_probe',
  }) => _smb.testConnection(
    _paramsFor(rootId, config, credentials, useFallback: false),
    remotePath: config.remotePath,
  );

  Future<List<SmbShareInfo>> listShares({
    required String host,
    int port = 445,
    String domain = '',
    required MountCredentials credentials,
  }) => _smb.listShares(
    SmbConnectionParams(
      rootId: '_shares_${host}_$port',
      host: host.trim(),
      port: port,
      domain: domain.trim(),
      username: credentials.username,
      password: credentials.password,
    ),
  );

  Future<List<SmbEntryInfo>> listDirectoryChildren({
    required SmbMountConfig config,
    required MountCredentials credentials,
    required String remotePath,
    String rootId = '_browse',
  }) => _smb.listDirectory(
    _paramsFor(rootId, config, credentials, useFallback: false),
    remotePath: normalizeRemoteMountPath(remotePath),
    recursive: false,
  );

  @override
  Future<MountedExternalRoot?> pickDirectory() async => null;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async {
    final cfg = _requireConfig(root);
    final creds = await _credentials.read(root.id);
    _lastListingStatus.remove(root.id);
    final entries = await _runWithFailover<List<SmbEntryInfo>>(
      root.id,
      cfg,
      creds,
      (SmbConnectionParams params) => _smb.listDirectory(
        params,
        remotePath: cfg.remotePath,
        recursive: true,
      ),
    );
    _lastListingStatus[root.id] = _smb.lastListingStatus(root.id);
    final normRoot = normalizeRemoteMountPath(cfg.remotePath);
    return <ExternalTreeEntry>[
      for (final e in entries)
        ExternalTreeEntry(
          uri: buildSmbFileUri(
            cfg,
            shareRelativePath: _joinSharePath(normRoot, e.relativePath),
          ),
          relativePath: e.relativePath,
          name: e.name,
          isDirectory: e.isDirectory,
          sizeBytes: e.sizeBytes,
          lastModifiedMs: e.lastModifiedMs,
        ),
    ];
  }

  @override
  ExternalTreeListingStatus lastListingStatus(MountedExternalRoot root) =>
      _lastListingStatus[root.id] ?? const ExternalTreeListingStatus();

  @override
  Future<bool> checkPermission(MountedExternalRoot root) async {
    final cfg = SmbMountConfig.tryParse(
      root.configJson,
      fallbackUri: root.uriOrBookmark,
    );
    if (cfg == null) return false;
    final creds = await _credentials.read(root.id);
    try {
      return await _runWithFailover<bool>(
        root.id,
        cfg,
        creds,
        (SmbConnectionParams params) =>
            _smb.testConnection(params, remotePath: cfg.remotePath),
      );
    } on ExternalRootException {
      return false;
    }
  }

  @override
  Future<bool> ensureNomedia(MountedExternalRoot root) async => false;

  @override
  Future<int?> fileLength(String uri, {MountedExternalRoot? root}) async {
    if (root == null) return null;
    final cfg = _requireConfig(root);
    final creds = await _credentials.read(root.id);
    final shareRel = extractSmbShareRelativePath(uri, cfg.shareName);
    return _runWithFailover<int?>(
      root.id,
      cfg,
      creds,
      (SmbConnectionParams params) => _smb.fileLength(params, shareRel),
    );
  }

  @override
  Future<Uint8List?> readFileRange(
    String uri,
    int offset,
    int length, {
    MountedExternalRoot? root,
  }) async {
    if (length <= 0) return Uint8List(0);
    if (root == null) return null;
    final cfg = _requireConfig(root);
    final creds = await _credentials.read(root.id);
    final shareRel = extractSmbShareRelativePath(uri, cfg.shareName);
    return _runWithFailover<Uint8List?>(
      root.id,
      cfg,
      creds,
      (SmbConnectionParams params) =>
          _smb.readFileRange(params, shareRel, offset, length),
    );
  }

  @override
  Future<bool> triggerCloudDownload(
    String uri, {
    MountedExternalRoot? root,
  }) async => false;

  @override
  Future<void> releasePermission(MountedExternalRoot root) async {
    _usingFallback.remove(root.id);
    _lastListingStatus.remove(root.id);
    await _smb.closeSession(root.id);
  }

  Future<T> _runWithFailover<T>(
    String rootId,
    SmbMountConfig cfg,
    MountCredentials creds,
    Future<T> Function(SmbConnectionParams params) action,
  ) async {
    final useFb = _usingFallback[rootId] == true && cfg.fallbackHost != null;
    try {
      return await action(_paramsFor(rootId, cfg, creds, useFallback: useFb));
    } on ExternalRootException catch (e) {
      if (e.kind == ExternalRootErrorKind.networkUnreachable &&
          cfg.fallbackHost != null) {
        final nextFb = !useFb;
        _usingFallback[rootId] = nextFb;
        return action(_paramsFor(rootId, cfg, creds, useFallback: nextFb));
      }
      rethrow;
    }
  }

  SmbConnectionParams _paramsFor(
    String rootId,
    SmbMountConfig cfg,
    MountCredentials creds, {
    required bool useFallback,
  }) {
    final host = (useFallback && cfg.fallbackHost != null)
        ? cfg.fallbackHost!
        : cfg.host;
    final port = (useFallback && cfg.fallbackHost != null)
        ? cfg.fallbackPort
        : cfg.port;
    return SmbConnectionParams(
      rootId: rootId,
      host: host,
      port: port,
      shareName: cfg.shareName,
      domain: cfg.domain,
      username: creds.username,
      password: creds.password,
    );
  }

  SmbMountConfig _requireConfig(MountedExternalRoot root) {
    final cfg = SmbMountConfig.tryParse(
      root.configJson,
      fallbackUri: root.uriOrBookmark,
    );
    if (cfg == null) {
      throw const ExternalRootException(
        ExternalRootErrorKind.ioError,
        'Invalid SMB mount configuration',
      );
    }
    return cfg;
  }
}

/// 构造 SMB 文件的规范化持久化 URI（无凭据，UTF-8 路径百分号编码）。
String buildSmbFileUri(
  SmbMountConfig cfg, {
  required String shareRelativePath,
}) {
  final portSuffix = cfg.port == 445 ? '' : ':${cfg.port}';
  final segments = shareRelativePath
      .replaceAll(r'\', '/')
      .split('/')
      .where((s) => s.isNotEmpty)
      .map(Uri.encodeComponent)
      .join('/');
  final shareEnc = Uri.encodeComponent(cfg.shareName);
  return 'smb://${cfg.host}$portSuffix/$shareEnc/$segments';
}

/// 从 `smb://host/share/path/to/file.cbz` 提取相对于共享根的路径（`path/to/file.cbz`）。
String extractSmbShareRelativePath(String rawUri, String shareName) {
  final uri = Uri.tryParse(rawUri);
  if (uri == null || uri.scheme.toLowerCase() != 'smb') {
    return rawUri.replaceAll(r'\', '/');
  }
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return '';
  if (segments.first.toLowerCase() == shareName.toLowerCase()) {
    return segments.sublist(1).join('/');
  }
  return segments.join('/');
}

String _joinSharePath(String rootPath, String relPath) {
  final cleanRoot = rootPath == '/'
      ? ''
      : rootPath.startsWith('/')
      ? rootPath.substring(1)
      : rootPath;
  final cleanRel = relPath.startsWith('/') ? relPath.substring(1) : relPath;
  if (cleanRoot.isEmpty) return cleanRel;
  if (cleanRel.isEmpty) return cleanRoot;
  return '$cleanRoot/$cleanRel';
}
