import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_mount_bridge.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/session/certificate_prompt.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/remote_mount/remote_mount_config.dart'
    show
        MountCredentials,
        SmbMountConfig,
        WebDavMountConfig,
        normalizeRemoteMountPath;
export 'package:yomu/src/session/certificate_prompt.dart'
    show CertificatePrompt;

/// 远程目录浏览器里的单个条目纯视图模型（不含任何协议细节）。
final class RemoteDirectoryEntryView {
  const RemoteDirectoryEntryView({
    required this.name,
    required this.fullPath,
    required this.isDirectory,
    this.isComicFile = false,
  });

  final String name;
  final String fullPath;
  final bool isDirectory;
  final bool isComicFile;
}

/// 远程挂载连接测试的纯 UI 语义结果（屏蔽 `komga_api` 证书类型）。
final class RemoteProbeViewResult {
  const RemoteProbeViewResult({
    required this.ok,
    this.rangeSupported = true,
    this.errorKind,
    this.errorMessage = '',
    this.certificatePrompt,
    this.certificateSha256,
  });

  final bool ok;
  final bool rangeSupported;
  final ExternalRootErrorKind? errorKind;
  final String errorMessage;
  final CertificatePrompt? certificatePrompt;
  final String? certificateSha256;
}

/// 供远程挂载配置与目录浏览弹窗调用的无状态动作门面（遵循 UI 分层不变量）。
final class RemoteMountActions {
  RemoteMountActions({
    required WebDavMountBridge webdav,
    required MountCredentialStore credentials,
  }) : _webdav = webdav,
       _credentials = credentials;

  final WebDavMountBridge _webdav;
  final MountCredentialStore _credentials;

  Future<MountCredentials> loadCredentials(String rootId) =>
      _credentials.read(rootId);

  Future<RemoteProbeViewResult> testWebDav({
    required String baseUrl,
    required String remotePath,
    required MountCredentials credentials,
    String? pinnedFingerprint,
  }) async {
    final res = await _webdav.testEndpoint(
      baseUrl: baseUrl,
      remotePath: remotePath,
      credentials: credentials,
      pinnedFingerprint: pinnedFingerprint,
    );
    final cert = res.untrustedCertificate;
    return RemoteProbeViewResult(
      ok: res.ok,
      rangeSupported: res.rangeSupported,
      errorKind: res.errorKind,
      errorMessage: res.errorMessage,
      certificatePrompt: cert != null ? CertificatePrompt.from(cert) : null,
      certificateSha256: cert?.derSha256,
    );
  }

  Future<List<RemoteDirectoryEntryView>> listWebDavChildren({
    required String baseUrl,
    required String remotePath,
    required MountCredentials credentials,
    String? pinnedFingerprint,
  }) async {
    final normParent = normalizeRemoteMountPath(remotePath);
    final raw = await _webdav.listDirectoryChildren(
      baseUrl: baseUrl,
      remotePath: normParent,
      credentials: credentials,
      pinnedFingerprint: pinnedFingerprint,
    );
    final items = <RemoteDirectoryEntryView>[
      for (final item in raw)
        RemoteDirectoryEntryView(
          name: item.displayName,
          fullPath: normParent == '/'
              ? '/${item.displayName}'
              : '$normParent/${item.displayName}',
          isDirectory: item.isDirectory,
          isComicFile:
              !item.isDirectory &&
              isExternalScannableComicFile(item.displayName),
        ),
    ];
    items.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return naturalCompare(a.name, b.name);
    });
    return items;
  }
}

final Provider<RemoteMountActions> remoteMountActionsProvider =
    Provider<RemoteMountActions>(
      (Ref ref) => RemoteMountActions(
        webdav: ref.watch(webDavMountBridgeProvider),
        credentials: ref.watch(mountCredentialStoreProvider),
      ),
    );
