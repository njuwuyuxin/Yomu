import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/remote_mount/composite_external_roots_bridge.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/data/remote_mount/smb/smb_mount_bridge.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_mount_bridge.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
export 'package:yomu/src/data/remote_mount/remote_mount_config.dart';

/// 网盘挂载凭据安全存储 Provider（测试可覆盖注入内存实现）。
final Provider<MountCredentialStore> mountCredentialStoreProvider =
    Provider<MountCredentialStore>((Ref _) => MountCredentialStore());

/// WebDAV 挂载桥接 Provider（供连接测试、目录浏览器与组合路由共享）。
final Provider<WebDavMountBridge> webDavMountBridgeProvider =
    Provider<WebDavMountBridge>(
      (Ref ref) => WebDavMountBridge(
        credentials: ref.watch(mountCredentialStoreProvider),
      ),
    );

/// SMB 原生通道桥接 Provider（测试可覆盖注入假桥）。
final Provider<SmbBridge> smbBridgeProvider = Provider<SmbBridge>(
  (Ref _) => ChannelSmbBridge(),
);

/// SMB 挂载桥接 Provider（供连接测试、目录浏览器与组合路由共享）。
final Provider<SmbMountBridge> smbMountBridgeProvider =
    Provider<SmbMountBridge>(
      (Ref ref) => SmbMountBridge(
        smb: ref.watch(smbBridgeProvider),
        credentials: ref.watch(mountCredentialStoreProvider),
      ),
    );

/// 外部挂载目录组合桥接 Provider（路由到本地 SAF/iOS/目录、WebDAV 或 SMB；测试可覆盖注入假桥）。
final Provider<ExternalRootsBridge> externalRootsBridgeProvider =
    Provider<ExternalRootsBridge>(
      (Ref ref) => CompositeExternalRootsBridge(
        local: ChannelExternalRootsBridge(),
        webdav: ref.watch(webDavMountBridgeProvider),
        smb: ref.watch(smbMountBridgeProvider),
      ),
    );
