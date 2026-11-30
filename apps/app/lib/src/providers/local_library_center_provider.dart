import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/mounted_root_summary.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/remote_mount/composite_external_roots_bridge.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_mount_bridge.dart';
import 'package:yomu/src/providers/cache_providers.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/local/external_directory_scanner.dart';
export 'package:yomu/src/data/local/external_roots_dao.dart';
export 'package:yomu/src/data/local/mounted_root_summary.dart';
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

/// 外部挂载目录组合桥接 Provider（路由到本地 SAF/iOS/目录、WebDAV 或 SMB；测试可覆盖注入假桥）。
final Provider<ExternalRootsBridge> externalRootsBridgeProvider =
    Provider<ExternalRootsBridge>(
      (Ref ref) => CompositeExternalRootsBridge(
        local: ChannelExternalRootsBridge(),
        webdav: ref.watch(webDavMountBridgeProvider),
      ),
    );

final Provider<ExternalDirectoryScanner> externalDirectoryScannerProvider =
    Provider<ExternalDirectoryScanner>((Ref ref) {
      return ExternalDirectoryScanner(
        db: ref.watch(progressDatabaseProvider),
        storage: ref.watch(localComicsStorageProvider),
        bridge: ref.watch(externalRootsBridgeProvider),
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
final StreamProvider<List<MountedRootSummary>> mountedRootsProvider =
    StreamProvider<List<MountedRootSummary>>((Ref ref) async* {
      final db = ref.watch(progressDatabaseProvider);
      yield (await db.allMountedRoots()).map(_summaryFromRow).toList();
      await for (final _ in db.mountedRootsUpdates()) {
        yield (await db.allMountedRoots()).map(_summaryFromRow).toList();
      }
    });

/// 本地书库扫描控制器状态。
final class LocalLibraryScanState {
  const LocalLibraryScanState({
    this.scanning = false,
    this.cancelling = false,
    this.currentRootName = '',
    this.scanned = 0,
    this.total = 0,
    this.lastSummary,
    this.lastError,
    this.lastErrorKind,
  });

  final bool scanning;
  final bool cancelling;
  final String currentRootName;
  final int scanned;
  final int total;
  final ExternalScanSummary? lastSummary;
  final String? lastError;
  final ExternalRootErrorKind? lastErrorKind;

  LocalLibraryScanState copyWith({
    bool? scanning,
    bool? cancelling,
    String? currentRootName,
    int? scanned,
    int? total,
    ExternalScanSummary? lastSummary,
    String? lastError,
    ExternalRootErrorKind? lastErrorKind,
    bool clearLastError = false,
  }) => LocalLibraryScanState(
    scanning: scanning ?? this.scanning,
    cancelling: cancelling ?? this.cancelling,
    currentRootName: currentRootName ?? this.currentRootName,
    scanned: scanned ?? this.scanned,
    total: total ?? this.total,
    lastSummary: lastSummary ?? this.lastSummary,
    lastError: clearLastError ? null : (lastError ?? this.lastError),
    lastErrorKind: clearLastError
        ? null
        : (lastErrorKind ?? this.lastErrorKind),
  );
}

/// 本地书库管理中心控制器：外部目录挂载、增量扫描、取消扫描、`.nomedia` 保护与安全卸载。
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
    final root = picked.copyWith(hasNomedia: hasNomedia);
    await ref.read(progressDatabaseProvider).upsertMountedRoot(root);
    return scanSingleRoot(root);
  }

  /// 保存或更新一个远程（WebDAV / SMB）挂载目录及其凭据，并可选立即触发扫描。
  Future<ExternalScanSummary?> saveRemoteMountedRoot(
    MountedExternalRoot root, {
    required MountCredentials credentials,
    bool scanNow = true,
  }) async {
    await ref.read(mountCredentialStoreProvider).save(root.id, credentials);
    await ref.read(progressDatabaseProvider).upsertMountedRoot(root);
    if (!scanNow) {
      _refreshShelf();
      return null;
    }
    return scanSingleRoot(root);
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
  Future<void> unmountRoot(MountedRootSummary summary) async {
    final root = summary.toExternalRoot();
    final db = ref.read(progressDatabaseProvider);
    final storage = ref.read(localComicsStorageProvider);
    final coverPaths = await db.unmountExternalRootFromDb(summary.id);
    for (final rel in coverPaths) {
      try {
        final f = await storage.resolveFile(rel);
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        // 缩略图清理失败不阻断卸载。
      }
    }
    await ref.read(mountCredentialStoreProvider).delete(summary.id);
    if (root.kind.isRemote) {
      await ref.read(remotePageDiskCacheProvider).clearRoot(summary.id);
    }
    await ref.read(externalRootsBridgeProvider).releasePermission(root);
    _refreshShelf();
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
