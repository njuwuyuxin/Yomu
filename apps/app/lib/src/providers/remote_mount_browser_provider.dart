import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu/src/data/remote_mount/smb/smb_mount_bridge.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_http_helpers.dart';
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
    required SmbMountBridge smb,
    required MountCredentialStore credentials,
  }) : _webdav = webdav,
       _smb = smb,
       _credentials = credentials;

  final WebDavMountBridge _webdav;
  final SmbMountBridge _smb;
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
    return _sortDirectoryViews(<RemoteDirectoryEntryView>[
      for (final item in raw)
        RemoteDirectoryEntryView(
          name: item.displayName,
          fullPath: webDavRemotePathFromHref(
            baseUrl: baseUrl,
            resourceHref: item.href,
          ),
          isDirectory: item.isDirectory,
          isComicFile:
              !item.isDirectory &&
              (isExternalScannableComicFile(
                    lastWebDavDecodedSegment(Uri.parse(item.href).path),
                  ) ||
                  isExternalScannableComicFile(item.displayName)),
        ),
    ]);
  }

  Future<RemoteProbeViewResult> testSmb({
    required SmbMountConfig config,
    required MountCredentials credentials,
  }) async {
    try {
      final ok = await _smb.testEndpoint(
        config: config,
        credentials: credentials,
      );
      return RemoteProbeViewResult(
        ok: ok,
        errorKind: ok ? null : ExternalRootErrorKind.networkUnreachable,
      );
    } on ExternalRootException catch (e) {
      return RemoteProbeViewResult(
        ok: false,
        errorKind: e.kind,
        errorMessage: e.message,
      );
    }
  }

  Future<List<RemoteDirectoryEntryView>> listSmbChildren({
    required SmbMountConfig config,
    required MountCredentials credentials,
    required String remotePath,
  }) async {
    final normParent = normalizeRemoteMountPath(remotePath);
    final raw = await _smb.listDirectoryChildren(
      config: config,
      credentials: credentials,
      remotePath: normParent,
    );
    return _sortDirectoryViews(<RemoteDirectoryEntryView>[
      for (final item in raw)
        RemoteDirectoryEntryView(
          name: item.name,
          fullPath: normParent == '/'
              ? '/${item.name}'
              : '$normParent/${item.name}',
          isDirectory: item.isDirectory,
          isComicFile:
              !item.isDirectory && isExternalScannableComicFile(item.name),
        ),
    ]);
  }

  List<RemoteDirectoryEntryView> _sortDirectoryViews(
    List<RemoteDirectoryEntryView> items,
  ) {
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
        smb: ref.watch(smbMountBridgeProvider),
        credentials: ref.watch(mountCredentialStoreProvider),
      ),
    );
