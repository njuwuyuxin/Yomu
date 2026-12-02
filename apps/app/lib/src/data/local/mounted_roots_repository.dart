import 'dart:io';

import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/mounted_root_summary.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu/src/data/remote_mount/remote_page_disk_cache.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 外部挂载根目录的持久化与生命周期仓储（LMB-08 / RM-07）。
///
/// 统一收口目录选择、`.nomedia` 保护、远程配置/凭据写入、历史重复根收敛、
/// 实时订阅以及安全卸载（清索引、缩略图、远程缓存、钥匙串凭据与对应用户阅读资产，绝不触碰用户源文件）。
final class MountedRootsRepository {
  MountedRootsRepository({
    required LocalCatalogDatabase db,
    ProgressDatabase? progressDb,
    required LocalComicsStorage storage,
    required ExternalRootsBridge bridge,
    required MountCredentialStore credentialStore,
    required RemotePageDiskCache remotePageCache,
    required RemoteStagingCache remoteStagingCache,
  }) : _db = db,
       _progressDb = progressDb,
       _storage = storage,
       _bridge = bridge,
       _credentialStore = credentialStore,
       _remotePageCache = remotePageCache,
       _remoteStagingCache = remoteStagingCache;

  final LocalCatalogDatabase _db;
  final ProgressDatabase? _progressDb;
  final LocalComicsStorage _storage;
  final ExternalRootsBridge _bridge;
  final MountCredentialStore _credentialStore;
  final RemotePageDiskCache _remotePageCache;
  final RemoteStagingCache _remoteStagingCache;

  /// 已挂载外部目录的实时视图模型流（按「协议 + 外部引用」收敛历史重复挂载行）。
  Stream<List<MountedRootSummary>> watchRoots() async* {
    yield await listRoots();
    await for (final _ in _db.mountedRootsUpdates()) {
      yield await listRoots();
    }
  }

  /// 读取当前全部已挂载外部目录的去重视图模型列表。
  Future<List<MountedRootSummary>> listRoots() async =>
      dedupeMountedRoots((await _db.allMountedRoots()).map(_summaryFromRow));

  /// 读取全部处于启用状态的挂载根（供全库增量扫描使用）。
  Future<List<MountedExternalRoot>> listEnabledExternalRoots() async {
    final rows = await _db.allMountedRoots();
    return <MountedExternalRoot>[
      for (final row in rows)
        if (row.enabled) mountedRootFromRow(row),
    ];
  }

  /// 唤起系统目录选择器（Android SAF / iOS Folder Picker）并持久化挂载根。
  /// 用户取消选择时返回 `null`。
  Future<MountedExternalRoot?> pickAndMountLocalDirectory() async {
    final picked = await _bridge.pickDirectory();
    if (picked == null) return null;

    var hasNomedia = picked.hasNomedia;
    if (!hasNomedia && picked.kind.supportsNomedia) {
      hasNomedia = await _bridge.ensureNomedia(picked);
    }
    final root = await _reuseMountedRootReference(
      picked.copyWith(hasNomedia: hasNomedia),
    );
    await _db.upsertMountedRoot(root);
    return root;
  }

  /// 保存或更新一个远程（WebDAV / SMB）挂载目录及其凭据，返回实际生效的挂载根。
  Future<MountedExternalRoot> saveRemoteRoot(
    MountedExternalRoot root, {
    required MountCredentials credentials,
  }) async {
    // 编辑既有挂载根时保留它自己的 id；新建挂载则按外部引用复用已挂载的根，
    // 避免同一地址被保存成两个根（列表出现两个同名目录）。
    final isNewRoot = await _db.mountedRootById(root.id) == null;
    final target = isNewRoot ? await _reuseMountedRootReference(root) : root;
    await _credentialStore.save(target.id, credentials);
    await _db.upsertMountedRoot(target);
    return target;
  }

  /// 为指定本地目录创建 `.nomedia` 保护文件并写回状态（远程目录直接返回 `false`）。
  Future<bool> ensureNomedia(MountedRootSummary summary) async {
    if (!summary.kind.supportsNomedia) return false;
    final root = summary.toExternalRoot();
    final ok = await _bridge.ensureNomedia(root);
    if (ok) {
      await _db.updateMountedRootScanStats(
        rootId: summary.id,
        booksCount: summary.booksCount,
        hasNomedia: true,
      );
    }
    return ok;
  }

  /// 安全卸载外部挂载目录（合并清理同一外部引用的历史重复根，绝不删外部源文件）。
  Future<void> unmountRoot(MountedRootSummary summary) async {
    final root = summary.toExternalRoot();
    final duplicates = await _db.mountedRootsForReference(
      uriOrBookmark: root.uriOrBookmark,
      kind: root.kind,
    );
    final targets = duplicates.isEmpty
        ? <MountedExternalRoot>[root]
        : <MountedExternalRoot>[
            for (final row in duplicates) mountedRootFromRow(row),
          ];
    for (final target in targets) {
      await _purgeRootIndex(target);
    }
    await _bridge.releasePermission(root);
  }

  /// 同一外部目录（协议 + URI/路径）只保留一个挂载根，并清理历史遗留的重复行及其索引。
  Future<MountedExternalRoot> _reuseMountedRootReference(
    MountedExternalRoot root,
  ) async {
    final existing = await _db.mountedRootsForReference(
      uriOrBookmark: root.uriOrBookmark,
      kind: root.kind,
    );
    if (existing.isEmpty) return root;

    final kept = existing.first;
    for (final duplicate in existing.skip(1)) {
      await _purgeRootIndex(mountedRootFromRow(duplicate));
    }
    return MountedExternalRoot(
      id: kept.id,
      displayName: root.displayName.isEmpty
          ? kept.displayName
          : root.displayName,
      uriOrBookmark: root.uriOrBookmark,
      kind: root.kind,
      hasNomedia: root.hasNomedia || kept.hasNomedia,
      configJson: root.configJson ?? kept.configJson,
    );
  }

  /// 删除单个挂载根的本机索引、缩略图、远程页缓存与钥匙串凭据（绝不触碰外部源文件）。
  Future<void> _purgeRootIndex(MountedExternalRoot root) async {
    final cleanup = await _db.unmountExternalRootFromDb(root.id);
    await _progressDb?.purgeLocalBookAssets(cleanup.deletedBookIds);
    await _progressDb?.unpinLocalSeries(cleanup.deletedSeriesIds);
    for (final rel in cleanup.coverPaths) {
      try {
        final f = await _storage.resolveFile(rel);
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        // 缩略图清理失败不阻断卸载。
      }
    }
    if (root.kind.isRemote) {
      await _remotePageCache.clearRoot(root.id);
      await _remoteStagingCache.clearRoot(root.id);
    }
    await _credentialStore.delete(root.id);
    await _db.reclaimSpace();
  }

  static MountedRootSummary _summaryFromRow(LocalMountedRootsRow row) {
    final external = mountedRootFromRow(row);
    return MountedRootSummary(
      id: row.id,
      displayName: row.displayName,
      uriOrBookmark: row.uriOrBookmark,
      kind: external.kind,
      enabled: row.enabled,
      hasNomedia: row.hasNomedia,
      booksCount: row.booksCount,
      createdAt: row.createdAt,
      configJson: row.configJson,
    );
  }
}
