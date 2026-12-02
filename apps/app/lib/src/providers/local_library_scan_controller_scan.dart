part of 'local_library_scan_controller.dart';

/// 单根 / 全部根扫描主流程（放在 part 里，让控制器主体保持精简）。
mixin LocalLibraryScanControllerScan on Notifier<LocalLibraryScanState> {
  ScanCancellationToken? _activeCancel;

  void _refreshShelf() => invalidateLocalCatalogProviders(ref);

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
      final scanner = ref.read(externalDirectoryScannerProvider);
      final summary = await scanner.scanRoot(
        root,
        cancelToken: token,
        onProgress: (ExternalScanProgress p) {
          if (!ref.mounted) return;
          state = state.copyWith(scanned: p.scanned, total: p.total);
          log.progress(scanned: p.scanned, total: p.total);
        },
        onEvent: (ExternalScanEvent event) {
          if (ref.mounted) log.append(event);
        },
      );
      if (!ref.mounted) return summary;
      state = LocalLibraryScanState(scanning: false, lastSummary: summary);
      log.complete(summary);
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
      debugPrint(
        'LocalLibraryScan: scanSingleRoot(${root.displayName}) failed: $error\n$stack',
      );
      if (ref.mounted) {
        state = LocalLibraryScanState(
          scanning: false,
          lastError: error.toString(),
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
      final db = ref.read(progressDatabaseProvider);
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
                onProgress: (ExternalScanProgress p) {
                  if (!ref.mounted) return;
                  state = state.copyWith(scanned: p.scanned, total: p.total);
                  log.progress(scanned: p.scanned, total: p.total);
                },
                onEvent: (ExternalScanEvent event) {
                  if (ref.mounted) log.append(event);
                },
                cancelToken: token,
              );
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
        log.enterRoot(row.displayName);
        try {
          final summary = await scanner.scanRoot(
            mountedRootFromRow(row),
            cancelToken: token,
            onProgress: (ExternalScanProgress p) {
              if (!ref.mounted) return;
              state = state.copyWith(scanned: p.scanned, total: p.total);
              log.progress(scanned: p.scanned, total: p.total);
            },
            onEvent: (ExternalScanEvent event) {
              if (ref.mounted) log.append(event);
            },
          );
          totalSummary = totalSummary + summary;
        } on ExternalRootException catch (error) {
          lastRemoteError = error;
          debugPrint(
            'LocalLibraryScan: root ${row.displayName} unreachable: $error',
          );
          log.recordRootFailure(
            rootId: row.id,
            rootName: row.displayName,
            error: error,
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
      log.complete(totalSummary);
      _refreshShelf();
      return totalSummary;
    } on Object catch (error, stack) {
      debugPrint('LocalLibraryScan: scanAllRoots failed: $error\n$stack');
      if (ref.mounted) {
        state = LocalLibraryScanState(
          scanning: false,
          lastError: error.toString(),
        );
        log.fail();
        _refreshShelf();
      }
      return null;
    } finally {
      if (identical(_activeCancel, token)) _activeCancel = null;
    }
  }
}
