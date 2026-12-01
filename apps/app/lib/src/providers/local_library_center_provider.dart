import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/mounted_root_summary.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/providers/archive_password_provider.dart';
import 'package:yomu/src/providers/cache_providers.dart';
import 'package:yomu/src/providers/external_roots_providers.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/local_library_scan_state.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/local/external_directory_scanner.dart';
export 'package:yomu/src/data/local/external_roots_dao.dart';
export 'package:yomu/src/data/local/mounted_root_summary.dart';
export 'package:yomu/src/providers/external_roots_providers.dart';
export 'package:yomu/src/providers/local_library_scan_state.dart';

final Provider<ExternalDirectoryScanner> externalDirectoryScannerProvider =
    Provider<ExternalDirectoryScanner>((Ref ref) {
      return ExternalDirectoryScanner(
        db: ref.watch(progressDatabaseProvider),
        storage: ref.watch(localComicsStorageProvider),
        bridge: ref.watch(externalRootsBridgeProvider),
        passwordStore: ref.watch(archivePasswordStoreProvider),
      );
    });

MountedRootSummary _summaryFromRow(LocalMountedRootsRow row) {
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

/// 已挂载外部漫画目录的实时流（对外仅暴露纯视图模型 [MountedRootSummary]，屏蔽 Drift 行类型）。
///
/// 同一外部目录（协议 + URI/路径）只展示一次：历史遗留的重复挂载行在这里收敛，
/// 否则管理页会把同一个目录显示成两行（其中一行卸载后仍以幽灵行残留）。
final StreamProvider<List<MountedRootSummary>> mountedRootsProvider =
    StreamProvider<List<MountedRootSummary>>((Ref ref) async* {
      final db = ref.watch(progressDatabaseProvider);
      Future<List<MountedRootSummary>> readRoots() async =>
          dedupeMountedRoots((await db.allMountedRoots()).map(_summaryFromRow));

      yield await readRoots();
      await for (final _ in db.mountedRootsUpdates()) {
        yield await readRoots();
      }
    });

/// 本地书库扫描控制器：外部目录挂载、增量扫描、取消扫描、`.nomedia` 保护与安全卸载。
class LocalLibraryScanController extends Notifier<LocalLibraryScanState> {
  ScanCancellationToken? _activeCancel;

  @override
  LocalLibraryScanState build() => const LocalLibraryScanState();

  /// 请求中止当前正在进行的目录扫描（已扫描入库的书籍保留作为断点）。
  void cancelScan() {
    final token = _activeCancel;
    if (token == null || token.isCancelled) return;
    token.cancel();
    state = state.copyWith(cancelling: true);
  }

  /// 拉起系统目录选择器（Android SAF / iOS Folder Picker）挂载外部目录并立即执行首次扫描。
  Future<ExternalScanSummary?> mountExternalDirectory() async {
    if (state.scanning) return null;
    final bridge = ref.read(externalRootsBridgeProvider);
    final picked = await bridge.pickDirectory();
    if (picked == null) return null;

    var hasNomedia = picked.hasNomedia;
    if (!hasNomedia && picked.kind.supportsNomedia) {
      hasNomedia = await bridge.ensureNomedia(picked);
    }
    final db = ref.read(progressDatabaseProvider);
    final root = await _reuseMountedRootReference(
      db,
      picked.copyWith(hasNomedia: hasNomedia),
    );
    await db.upsertMountedRoot(root);
    return scanSingleRoot(root);
  }

  /// 保存或更新一个远程（WebDAV / SMB）挂载目录及其凭据，并可选立即触发扫描。
  Future<ExternalScanSummary?> saveRemoteMountedRoot(
    MountedExternalRoot root, {
    required MountCredentials credentials,
    bool scanNow = true,
  }) async {
    final db = ref.read(progressDatabaseProvider);
    // 编辑既有挂载根时保留它自己的 id；新建挂载则按外部引用复用已挂载的根，
    // 避免同一地址被保存成两个根（列表出现两个同名目录）。
    final isNewRoot = await db.mountedRootById(root.id) == null;
    final target = isNewRoot
        ? await _reuseMountedRootReference(db, root)
        : root;
    await ref.read(mountCredentialStoreProvider).save(target.id, credentials);
    await db.upsertMountedRoot(target);
    if (!scanNow) {
      _refreshShelf();
      return null;
    }
    return scanSingleRoot(target);
  }

  /// 同一外部目录（协议 + URI/路径）只保留一个挂载根。
  ///
  /// 再次选择同一目录时复用最早那一行的 id（扫描、阅读进度与文件夹树都挂在它上面），
  /// 并清掉历史遗留的重复行及其索引，避免「同一个目录显示两次」。
  Future<MountedExternalRoot> _reuseMountedRootReference(
    ProgressDatabase db,
    MountedExternalRoot root,
  ) async {
    final existing = await db.mountedRootsForReference(
      uriOrBookmark: root.uriOrBookmark,
      kind: root.kind,
    );
    if (existing.isEmpty) return root;

    final kept = existing.first;
    for (final duplicate in existing.skip(1)) {
      await _purgeRootIndex(db, mountedRootFromRow(duplicate));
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

  /// 对单个已挂载目录执行增量扫描。
  Future<ExternalScanSummary?> scanSingleRoot(MountedExternalRoot root) async {
    if (state.scanning) return null;
    final token = ScanCancellationToken();
    _activeCancel = token;
    state = LocalLibraryScanState(
      scanning: true,
      currentRootName: root.displayName,
    );
    try {
      final scanner = ref.read(externalDirectoryScannerProvider);
      final summary = await scanner.scanRoot(
        root,
        cancelToken: token,
        onProgress: (ExternalScanProgress p) {
          if (!ref.mounted) return;
          state = state.copyWith(scanned: p.scanned, total: p.total);
        },
      );
      if (!ref.mounted) return summary;
      state = LocalLibraryScanState(scanning: false, lastSummary: summary);
      _refreshShelf();
      return summary;
    } on ExternalRootException catch (error) {
      debugPrint(
        'LocalLibraryScan: scanSingleRoot(${root.displayName}) remote error: $error',
      );
      if (ref.mounted) {
        state = LocalLibraryScanState(
          scanning: false,
          lastError: error.message.isEmpty ? error.kind.name : error.message,
          lastErrorKind: error.kind,
        );
        _refreshShelf();
      }
      return null;
    } on Object catch (error, stack) {
      debugPrint(
        'LocalLibraryScan: scanSingleRoot(${root.displayName}) failed: $error\n$stack',
      );
      if (ref.mounted) {
        state = LocalLibraryScanState(
          scanning: false,
          lastError: error.toString(),
        );
        _refreshShelf();
      }
      return null;
    } finally {
      if (identical(_activeCancel, token)) _activeCancel = null;
    }
  }

  /// 增量扫描所有已挂载外部目录（含 iOS `Files.app` 目录自发现；单个远程根断网不中断其余根）。
  Future<ExternalScanSummary?> scanAllRoots() async {
    if (state.scanning) return null;
    final token = ScanCancellationToken();
    _activeCancel = token;
    state = const LocalLibraryScanState(scanning: true);
    var totalSummary = const ExternalScanSummary();
    ExternalRootException? lastRemoteError;
    try {
      final db = ref.read(progressDatabaseProvider);
      final scanner = ref.read(externalDirectoryScannerProvider);

      if (Platform.isIOS) {
        try {
          final docs = await getApplicationDocumentsDirectory();
          totalSummary =
              totalSummary +
              await scanner.discoverAndScanDocumentsDirectory(docs);
        } on Exception catch (error) {
          debugPrint('LocalLibraryScan: iOS Documents scan skipped: $error');
        }
      }

      final roots = await db.allMountedRoots();
      for (final row in roots) {
        if (!row.enabled || token.isCancelled) continue;
        if (Platform.isIOS && row.id == kIosFilesRootId) continue;
        if (!ref.mounted) break;
        state = state.copyWith(currentRootName: row.displayName);
        try {
          final summary = await scanner.scanRoot(
            mountedRootFromRow(row),
            cancelToken: token,
            onProgress: (ExternalScanProgress p) {
              if (!ref.mounted) return;
              state = state.copyWith(scanned: p.scanned, total: p.total);
            },
          );
          totalSummary = totalSummary + summary;
        } on ExternalRootException catch (error) {
          lastRemoteError = error;
          debugPrint(
            'LocalLibraryScan: root ${row.displayName} unreachable: $error',
          );
        }
      }

      if (!ref.mounted) return totalSummary;
      state = LocalLibraryScanState(
        scanning: false,
        lastSummary: totalSummary,
        lastError: lastRemoteError?.message,
        lastErrorKind: lastRemoteError?.kind,
      );
      _refreshShelf();
      return totalSummary;
    } on Object catch (error, stack) {
      debugPrint('LocalLibraryScan: scanAllRoots failed: $error\n$stack');
      if (ref.mounted) {
        state = LocalLibraryScanState(
          scanning: false,
          lastError: error.toString(),
        );
        _refreshShelf();
      }
      return null;
    } finally {
      if (identical(_activeCancel, token)) _activeCancel = null;
    }
  }

  /// 为指定本地目录创建 `.nomedia` 文件并写回状态（远程挂载目录自动忽略）。
  Future<bool> ensureNomedia(MountedRootSummary summary) async {
    if (!summary.kind.supportsNomedia) return false;
    final root = summary.toExternalRoot();
    final ok = await ref.read(externalRootsBridgeProvider).ensureNomedia(root);
    if (ok) {
      await ref
          .read(progressDatabaseProvider)
          .updateMountedRootScanStats(
            rootId: summary.id,
            booksCount: summary.booksCount,
            hasNomedia: true,
          );
    }
    return ok;
  }

  /// 安全卸载外部挂载目录（仅清库索引、缩略图缓存与钥匙串凭据，绝不删外部源文件）。
  ///
  /// 同一外部目录的历史重复挂载行会被一起卸载，避免卸载一行后另一行继续残留。
  Future<void> unmountRoot(MountedRootSummary summary) async {
    final root = summary.toExternalRoot();
    final db = ref.read(progressDatabaseProvider);
    final duplicates = await db.mountedRootsForReference(
      uriOrBookmark: root.uriOrBookmark,
      kind: root.kind,
    );
    final targets = duplicates.isEmpty
        ? <MountedExternalRoot>[root]
        : <MountedExternalRoot>[
            for (final row in duplicates) mountedRootFromRow(row),
          ];
    for (final target in targets) {
      await _purgeRootIndex(db, target);
    }
    await ref.read(externalRootsBridgeProvider).releasePermission(root);
    _refreshShelf();
  }

  /// 删除单个挂载根的本机索引、缩略图、远程页缓存与钥匙串凭据（绝不触碰外部源文件）。
  Future<void> _purgeRootIndex(
    ProgressDatabase db,
    MountedExternalRoot root,
  ) async {
    final storage = ref.read(localComicsStorageProvider);
    final coverPaths = await db.unmountExternalRootFromDb(root.id);
    for (final rel in coverPaths) {
      try {
        final f = await storage.resolveFile(rel);
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        // 缩略图清理失败不阻断卸载。
      }
    }
    if (root.kind.isRemote) {
      await ref.read(remotePageDiskCacheProvider).clearRoot(root.id);
      await ref.read(remoteStagingCacheProvider).clearRoot(root.id);
    }
    await ref.read(mountCredentialStoreProvider).delete(root.id);
  }

  void _refreshShelf() {
    invalidateLocalCatalogProviders(ref);
  }
}

final NotifierProvider<LocalLibraryScanController, LocalLibraryScanState>
localLibraryScanProvider =
    NotifierProvider<LocalLibraryScanController, LocalLibraryScanState>(
      LocalLibraryScanController.new,
    );
