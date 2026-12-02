import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/mounted_root_summary.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/external_roots_providers.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/local_library_scan_state.dart';
import 'package:yomu/src/providers/local_scan_log_provider.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/providers/source_registry_provider.dart'
    show externalDirectoryScannerProvider, mountedRootsRepositoryProvider;

/// 已挂载外部漫画目录的实时流（经由 [MountedRootsRepository]，屏蔽底层数据库与 Drift 行类型）。
final StreamProvider<List<MountedRootSummary>> mountedRootsProvider =
    StreamProvider<List<MountedRootSummary>>((Ref ref) {
      return ref.watch(mountedRootsRepositoryProvider).watchRoots();
    });

/// 本地书库扫描控制器：专注扫描执行状态机（单根 / 全根增量扫描、进度与取消控制），
/// 挂载根的持久化与卸载生命周期委派给 [MountedRootsRepository]。
class LocalLibraryScanController extends Notifier<LocalLibraryScanState> {
  ScanCancellationToken? _activeCancel;

  @override
  LocalLibraryScanState build() => const LocalLibraryScanState();

  void _refreshShelf() => invalidateLocalCatalogProviders(ref);

  /// 请求中止当前正在进行的目录扫描（已扫描入库的书籍保留作为断点）。
  void cancelScan() {
    final token = _activeCancel;
    if (token == null || token.isCancelled) return;
    token.cancel();
    state = state.copyWith(cancelling: true);
  }

  /// 拉起系统目录选择器挂载外部目录并立即执行首次扫描。
  Future<ExternalScanSummary?> mountExternalDirectory() async {
    if (state.scanning) return null;
    final root = await ref
        .read(mountedRootsRepositoryProvider)
        .pickAndMountLocalDirectory();
    if (root == null) return null;
    return scanSingleRoot(root);
  }

  /// 保存或更新一个远程（WebDAV / SMB）挂载目录及其凭据，并可选立即触发扫描。
  Future<ExternalScanSummary?> saveRemoteMountedRoot(
    MountedExternalRoot root, {
    required MountCredentials credentials,
    bool scanNow = true,
  }) async {
    final target = await ref
        .read(mountedRootsRepositoryProvider)
        .saveRemoteRoot(root, credentials: credentials);
    if (!scanNow) {
      _refreshShelf();
      return null;
    }
    return scanSingleRoot(target);
  }

  /// 为指定本地目录创建 `.nomedia` 文件并写回状态（远程挂载目录自动忽略）。
  Future<bool> ensureNomedia(MountedRootSummary summary) =>
      ref.read(mountedRootsRepositoryProvider).ensureNomedia(summary);

  /// 安全卸载外部挂载目录并刷新书架（绝不删外部源文件）。
  Future<void> unmountRoot(MountedRootSummary summary) async {
    await ref.read(mountedRootsRepositoryProvider).unmountRoot(summary);
    _refreshShelf();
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
    final log = ref.read(localScanLogProvider.notifier);
    log.begin(rootName: root.displayName);
    try {
      final summary = await _runScannerTask(
        () => ref
            .read(externalDirectoryScannerProvider)
            .scanRoot(
              root,
              cancelToken: token,
              onProgress: (ExternalScanProgress p) => _onProgress(log, p),
              onEvent: (ExternalScanEvent e) => _onEvent(log, e),
            ),
      );
      if (!ref.mounted) return summary;
      state = LocalLibraryScanState(scanning: false, lastSummary: summary);
      log.complete(summary);
      _refreshShelf();
      return summary;
    } on ExternalRootException catch (error) {
      AppLogger.instance.warning(
        'LocalLibraryScan',
        'scanSingleRoot(rootId=${root.id}, kind=${root.kind.name}) remote error',
        error: error,
      );
      if (ref.mounted) {
        state = LocalLibraryScanState(
          scanning: false,
          hasError: true,
          lastErrorKind: error.kind,
        );
        log.recordRootFailure(
          rootId: root.id,
          rootName: root.displayName,
          error: error,
        );
        log.fail(errorKind: error.kind);
        _refreshShelf();
      }
      return null;
    } on Object catch (error, stack) {
      AppLogger.instance.error(
        'LocalLibraryScan',
        'scanSingleRoot(rootId=${root.id}, kind=${root.kind.name}) failed',
        error: error,
        stackTrace: stack,
      );
      if (ref.mounted) {
        final failureKind = error is Exception
            ? mapToShelfFailure(error).kind
            : ShelfFailureKind.unexpected;
        state = LocalLibraryScanState(
          scanning: false,
          hasError: true,
          lastFailureKind: failureKind,
        );
        log.recordRootFailure(
          rootId: root.id,
          rootName: root.displayName,
          error: error,
        );
        log.fail();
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
    final log = ref.read(localScanLogProvider.notifier);
    log.begin();
    var totalSummary = const ExternalScanSummary();
    ExternalRootException? lastRemoteError;
    try {
      final scanner = ref.read(externalDirectoryScannerProvider);

      if (Platform.isIOS) {
        const filesRootName = 'Files · Yomu';
        log.enterRoot(filesRootName);
        try {
          final docs = await getApplicationDocumentsDirectory();
          totalSummary =
              totalSummary +
              await scanner.discoverAndScanDocumentsDirectory(
                docs,
                onProgress: (ExternalScanProgress p) => _onProgress(log, p),
                onEvent: (ExternalScanEvent e) => _onEvent(log, e),
                cancelToken: token,
              );
        } on Exception catch (error) {
          AppLogger.instance.warning(
            'LocalLibraryScan',
            'iOS Documents scan skipped',
            error: error,
          );
        }
      }

      final roots = await ref
          .read(mountedRootsRepositoryProvider)
          .listEnabledExternalRoots();
      for (final root in roots) {
        if (token.isCancelled) break;
        if (Platform.isIOS && root.id == kIosFilesRootId) continue;
        if (!ref.mounted) break;
        state = state.copyWith(currentRootName: root.displayName);
        log.enterRoot(root.displayName);
        try {
          final summary = await scanner.scanRoot(
            root,
            cancelToken: token,
            onProgress: (ExternalScanProgress p) => _onProgress(log, p),
            onEvent: (ExternalScanEvent e) => _onEvent(log, e),
          );
          totalSummary = totalSummary + summary;
        } on ExternalRootException catch (error) {
          lastRemoteError = error;
          AppLogger.instance.warning(
            'LocalLibraryScan',
            'root unreachable (rootId=${root.id}, kind=${root.kind.name})',
            error: error,
          );
          log.recordRootFailure(
            rootId: root.id,
            rootName: root.displayName,
            error: error,
          );
        }
      }

      if (!ref.mounted) return totalSummary;
      state = LocalLibraryScanState(
        scanning: false,
        lastSummary: totalSummary,
        hasError: lastRemoteError != null,
        lastErrorKind: lastRemoteError?.kind,
      );
      log.complete(totalSummary);
      _refreshShelf();
      return totalSummary;
    } on Object catch (error, stack) {
      AppLogger.instance.error(
        'LocalLibraryScan',
        'scanAllRoots failed',
        error: error,
        stackTrace: stack,
      );
      if (ref.mounted) {
        final failureKind = error is Exception
            ? mapToShelfFailure(error).kind
            : ShelfFailureKind.unexpected;
        state = LocalLibraryScanState(
          scanning: false,
          hasError: true,
          lastFailureKind: failureKind,
        );
        log.fail();
        _refreshShelf();
      }
      return null;
    } finally {
      if (identical(_activeCancel, token)) _activeCancel = null;
    }
  }

  Future<ExternalScanSummary> _runScannerTask(
    Future<ExternalScanSummary> Function() task,
  ) => task();

  void _onProgress(LocalScanLogController log, ExternalScanProgress progress) {
    if (!ref.mounted) return;
    state = state.copyWith(scanned: progress.scanned, total: progress.total);
    log.progress(scanned: progress.scanned, total: progress.total);
  }

  void _onEvent(LocalScanLogController log, ExternalScanEvent event) {
    if (ref.mounted) log.append(event);
  }
}

final NotifierProvider<LocalLibraryScanController, LocalLibraryScanState>
localLibraryScanProvider =
    NotifierProvider<LocalLibraryScanController, LocalLibraryScanState>(
      LocalLibraryScanController.new,
    );
