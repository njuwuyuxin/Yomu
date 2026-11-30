import 'dart:typed_data';

import 'package:komga_api/komga_api.dart' show TlsTrust;
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_client.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_xml_parser.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// WebDAV 外部目录挂载桥接实现（实现 [ExternalRootsBridge]，含内外网主备双地址自动切换）。
final class WebDavMountBridge implements ExternalRootsBridge {
  WebDavMountBridge({
    required MountCredentialStore credentials,
    WebDavClient? client,
    Duration primaryFailoverProbeTimeout = const Duration(milliseconds: 1500),
  }) : _credentials = credentials,
       _client = client ?? WebDavClient(),
       _primaryFailoverProbeTimeout = primaryFailoverProbeTimeout;

  final MountCredentialStore _credentials;
  final WebDavClient _client;
  final Duration _primaryFailoverProbeTimeout;

  /// 按 `rootId` 记住当前活跃的接入端点（主地址还是备用地址），避免每次请求重复探测。
  final Map<String, _ResolvedWebDavEndpoint> _activeEndpoints =
      <String, _ResolvedWebDavEndpoint>{};

  /// 探测单个配置与凭据是否可用（供挂载表单「测试连接」与自签名证书 TOFU 流程使用）。
  Future<WebDavProbeResult> testEndpoint({
    required String baseUrl,
    required String remotePath,
    required MountCredentials credentials,
    String? pinnedFingerprint,
  }) {
    final trust = pinnedFingerprint != null && pinnedFingerprint.isNotEmpty
        ? TlsTrust.pinned(pinnedFingerprint)
        : TlsTrust.probe();
    return _client.probe(
      baseUrl: baseUrl,
      remotePath: remotePath,
      credentials: credentials,
      tlsTrust: trust,
    );
  }

  /// 浏览远程目录的直接子文件夹与文件（供「选择挂载子目录」弹窗使用）。
  Future<List<WebDavResource>> listDirectoryChildren({
    required String baseUrl,
    required String remotePath,
    required MountCredentials credentials,
    String? pinnedFingerprint,
  }) {
    return _client.listChildren(
      baseUrl: baseUrl,
      remotePath: remotePath,
      credentials: credentials,
      tlsTrust: _trustFor(pinnedFingerprint),
    );
  }

  @override
  Future<MountedExternalRoot?> pickDirectory() async => null;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async {
    final cfg = _requireConfig(root);
    final creds = await _credentials.read(root.id);
    final endpoint = await _resolveActiveEndpoint(root.id, cfg, creds);
    try {
      return await _client.listTree(
        baseUrl: endpoint.baseUrl,
        remotePath: cfg.remotePath,
        credentials: creds,
        tlsTrust: endpoint.trust,
      );
    } on ExternalRootException catch (e) {
      if (e.kind == ExternalRootErrorKind.networkUnreachable &&
          cfg.fallbackUrl != null) {
        _activeEndpoints.remove(root.id);
        final next = await _resolveActiveEndpoint(
          root.id,
          cfg,
          creds,
          preferFallback: !endpoint.isFallback,
        );
        return _client.listTree(
          baseUrl: next.baseUrl,
          remotePath: cfg.remotePath,
          credentials: creds,
          tlsTrust: next.trust,
        );
      }
      rethrow;
    }
  }

  @override
  Future<bool> checkPermission(MountedExternalRoot root) async {
    final cfg = WebDavMountConfig.tryParse(
      root.configJson,
      fallbackUri: root.uriOrBookmark,
    );
    if (cfg == null) return false;
    final creds = await _credentials.read(root.id);
    final primary = await _client.probe(
      baseUrl: cfg.primaryUrl,
      remotePath: cfg.remotePath,
      credentials: creds,
      tlsTrust: _trustFor(cfg.certificateFingerprint),
      timeoutOverride: cfg.fallbackUrl != null
          ? _primaryFailoverProbeTimeout
          : null,
    );
    if (primary.ok) return true;
    final fb = cfg.fallbackUrl;
    if (fb == null) return false;
    final backup = await _client.probe(
      baseUrl: fb,
      remotePath: cfg.remotePath,
      credentials: creds,
      tlsTrust: _trustFor(cfg.fallbackCertificateFingerprint),
    );
    return backup.ok;
  }

  @override
  Future<bool> ensureNomedia(MountedExternalRoot root) async => false;

  @override
  Future<int?> fileLength(String uri, {MountedExternalRoot? root}) async {
    if (root == null) return null;
    final cfg = _requireConfig(root);
    final creds = await _credentials.read(root.id);
    final endpoint = await _resolveActiveEndpoint(root.id, cfg, creds);
    final targetUri = _rewriteUriToEndpoint(uri, endpoint.baseUrl);
    return _client.fileLength(
      fileUri: targetUri,
      credentials: creds,
      tlsTrust: endpoint.trust,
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
    final endpoint = await _resolveActiveEndpoint(root.id, cfg, creds);
    try {
      return await _client.readRange(
        fileUri: _rewriteUriToEndpoint(uri, endpoint.baseUrl),
        offset: offset,
        length: length,
        credentials: creds,
        tlsTrust: endpoint.trust,
      );
    } on ExternalRootException catch (e) {
      if (e.kind == ExternalRootErrorKind.networkUnreachable &&
          cfg.fallbackUrl != null) {
        _activeEndpoints.remove(root.id);
        final next = await _resolveActiveEndpoint(
          root.id,
          cfg,
          creds,
          preferFallback: !endpoint.isFallback,
        );
        return _client.readRange(
          fileUri: _rewriteUriToEndpoint(uri, next.baseUrl),
          offset: offset,
          length: length,
          credentials: creds,
          tlsTrust: next.trust,
        );
      }
      rethrow;
    }
  }

  @override
  Future<bool> triggerCloudDownload(
    String uri, {
    MountedExternalRoot? root,
  }) async => false;

  @override
  Future<void> releasePermission(MountedExternalRoot root) async {
    _activeEndpoints.remove(root.id);
  }

  WebDavMountConfig _requireConfig(MountedExternalRoot root) {
    final cfg = WebDavMountConfig.tryParse(
      root.configJson,
      fallbackUri: root.uriOrBookmark,
    );
    if (cfg == null) {
      throw const ExternalRootException(
        ExternalRootErrorKind.ioError,
        'Invalid WebDAV mount configuration',
      );
    }
    return cfg;
  }

  Future<_ResolvedWebDavEndpoint> _resolveActiveEndpoint(
    String rootId,
    WebDavMountConfig cfg,
    MountCredentials creds, {
    bool preferFallback = false,
  }) async {
    final cached = _activeEndpoints[rootId];
    if (cached != null && !preferFallback) return cached;

    final primary = _ResolvedWebDavEndpoint(
      baseUrl: cfg.primaryUrl,
      trust: _trustFor(cfg.certificateFingerprint),
      isFallback: false,
    );
    final fbUrl = cfg.fallbackUrl;
    if (fbUrl == null || fbUrl.isEmpty) {
      _activeEndpoints[rootId] = primary;
      return primary;
    }
    final fallback = _ResolvedWebDavEndpoint(
      baseUrl: fbUrl,
      trust: _trustFor(cfg.fallbackCertificateFingerprint),
      isFallback: true,
    );

    if (preferFallback) {
      _activeEndpoints[rootId] = fallback;
      return fallback;
    }

    // 配置了内外网双地址：用 1.5s 短超时优先探测主地址（LAN），失败无缝切备用（WAN）。
    final probe = await _client.probe(
      baseUrl: primary.baseUrl,
      remotePath: cfg.remotePath,
      credentials: creds,
      tlsTrust: primary.trust,
      timeoutOverride: _primaryFailoverProbeTimeout,
    );
    final chosen = probe.ok ? primary : fallback;
    _activeEndpoints[rootId] = chosen;
    return chosen;
  }

  TlsTrust _trustFor(String? fingerprint) =>
      (fingerprint != null && fingerprint.isNotEmpty)
      ? TlsTrust.pinned(fingerprint)
      : TlsTrust.strict();

  Uri _rewriteUriToEndpoint(String rawFileUri, String activeBaseUrl) {
    final file = Uri.parse(rawFileUri);
    final active = Uri.parse(stripUriUserInfo(activeBaseUrl));
    return file.replace(
      scheme: active.scheme,
      host: active.host,
      port: active.hasPort ? active.port : null,
    );
  }
}

final class _ResolvedWebDavEndpoint {
  const _ResolvedWebDavEndpoint({
    required this.baseUrl,
    required this.trust,
    required this.isFallback,
  });

  final String baseUrl;
  final TlsTrust trust;
  final bool isFallback;
}
