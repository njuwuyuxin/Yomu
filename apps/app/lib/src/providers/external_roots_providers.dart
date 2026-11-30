import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/remote_mount/composite_external_roots_bridge.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/data/remote_mount/remote_book_offline_saver.dart';
import 'package:yomu/src/data/remote_mount/smb/smb_mount_bridge.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_mount_bridge.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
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

/// 将远程挂载书籍流式保存到本机受管沙盒（RM-10）。
final Provider<RemoteBookOfflineSaver> remoteBookOfflineSaverProvider =
    Provider<RemoteBookOfflineSaver>(
      (Ref ref) => RemoteBookOfflineSaver(
        db: ref.watch(progressDatabaseProvider),
        storage: ref.watch(localComicsStorageProvider),
        bridge: ref.watch(externalRootsBridgeProvider),
      ),
    );

/// 供 UI 派发的「将远程挂载书籍保存到本机离线阅读」动作（保存后自动关句柄并刷新本地编目）。
final Provider<Future<bool> Function(String bookId)>
saveRemoteBookOfflineActionProvider =
    Provider<Future<bool> Function(String bookId)>((Ref ref) {
      return (String bookId) async {
        final saved = await ref
            .read(remoteBookOfflineSaverProvider)
            .saveBookToLocalSandbox(bookId);
        if (saved) {
          await ref.read(localReaderRepositoryProvider).closeBookHandle(bookId);
          invalidateLocalCatalogProviders(ref);
          ref.invalidate(isRemoteMountedBookProvider(bookId));
        }
        return saved;
      };
    });

/// 查询某本书当前是否属于 WebDAV / SMB 远程原位挂载书。
final FutureProvider<bool> Function(String bookId) isRemoteMountedBookProvider =
    FutureProvider.autoDispose.family<bool, String>((
      Ref ref,
      String bookId,
    ) async {
      final db = ref.watch(progressDatabaseProvider);
      final row = await db.localBookRowById(bookId);
      if (row == null || row.mountRootId == null) return false;
      return LocalStorageKind.parse(row.storageKind).isRemote;
    });
