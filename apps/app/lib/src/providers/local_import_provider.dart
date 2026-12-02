import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/cache/http_cache_tables.dart';
import 'package:yomu/src/data/local/comic_file_picker.dart';
import 'package:yomu/src/data/local/local_archive_import_stream.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comic_importer.dart';
import 'package:yomu/src/providers/active_source_provider.dart';
import 'package:yomu/src/providers/archive_password_provider.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/local/comic_file_picker.dart';
export 'package:yomu/src/data/local/local_comic_importer.dart';

/// 本地导入状态快照（供书架进度胶囊与结果 SnackBar 订阅）。
final class LocalImportState {
  const LocalImportState({
    this.busy = false,
    this.cancelling = false,
    this.completed = 0,
    this.total = 0,
    this.currentName = '',
    this.lastResult,
  });

  final bool busy;
  final bool cancelling;
  final int completed;
  final int total;
  final String currentName;
  final LocalImportBatchResult? lastResult;

  LocalImportState copyWith({
    bool? busy,
    bool? cancelling,
    int? completed,
    int? total,
    String? currentName,
    LocalImportBatchResult? lastResult,
    bool clearLastResult = false,
  }) => LocalImportState(
    busy: busy ?? this.busy,
    cancelling: cancelling ?? this.cancelling,
    completed: completed ?? this.completed,
    total: total ?? this.total,
    currentName: currentName ?? this.currentName,
    lastResult: clearLastResult ? null : (lastResult ?? this.lastResult),
  );
}

final Provider<ComicFilePicker> comicFilePickerProvider =
    Provider<ComicFilePicker>((Ref ref) => const PlatformComicFilePicker());

final Provider<LocalComicImporter> localComicImporterProvider =
    Provider<LocalComicImporter>((Ref ref) {
      return LocalComicImporter(
        db: ref.watch(progressDatabaseProvider),
        storage: ref.watch(localComicsStorageProvider),
        passwordStore: ref.watch(archivePasswordStoreProvider),
      );
    });

/// 本机已导入漫画的空间占用统计（Drift 表变更后自动响应式更新）。
final FutureProvider<CacheUsage> localStorageUsageProvider =
    FutureProvider<CacheUsage>((Ref ref) async {
      final db = ref.watch(progressDatabaseProvider);
      final sub = db.localCatalogUpdates().listen((_) => ref.invalidateSelf());
      ref.onDispose(sub.cancel);
      final usage = await db.localStorageUsage();
      return CacheUsage(bytes: usage.totalBytes, entries: usage.booksCount);
    });

/// 本地导入控制器：编排系统选择器、流式入库、清理临时缓存与刷新书架。
class LocalImportController extends Notifier<LocalImportState> {
  ImportCancellationToken? _activeCancelToken;

  @override
  LocalImportState build() {
    ref.onDispose(() => _activeCancelToken?.cancel());
    return const LocalImportState();
  }

  ComicFilePicker get _picker => ref.read(comicFilePickerProvider);
  LocalComicImporter get _importer => ref.read(localComicImporterProvider);

  /// 取消当前正在进行的批量导入任务，尽快释放 `busy` 状态允许发起新的导入（P2-8）。
  void cancelImport() {
    final token = _activeCancelToken;
    if (token == null || !state.busy) return;
    token.cancel();
    state = state.copyWith(cancelling: true);
  }

  ImportCancellationToken _beginTask({
    required int total,
    String currentName = '',
  }) {
    final token = ImportCancellationToken();
    _activeCancelToken = token;
    state = LocalImportState(
      busy: true,
      completed: 0,
      total: total,
      currentName: currentName,
    );
    return token;
  }

  Future<LocalImportBatchResult?> pickAndImportArchives({
    ArchivePasswordPromptCallback? onPasswordPrompt,
  }) async {
    if (state.busy) return null;
    final picked = await _picker.pickArchiveFiles();
    if (picked.isEmpty) return null;

    final token = _beginTask(
      total: picked.length,
      currentName: picked.first.name,
    );
    try {
      final result = await _importer.importArchiveFiles(
        picked,
        onProgress: _onProgress,
        onPasswordPrompt: onPasswordPrompt,
        cancelToken: token,
      );
      await _picker.clearTemporaryCache();
      await _finishImport(result);
      return result;
    } on Object {
      state = state.copyWith(busy: false, cancelling: false, currentName: '');
      rethrow;
    } finally {
      if (identical(_activeCancelToken, token)) _activeCancelToken = null;
    }
  }

  Future<LocalImportBatchResult?> pickAndImportDirectory({
    ArchivePasswordPromptCallback? onPasswordPrompt,
  }) async {
    if (state.busy) return null;

    // Android / iOS 通过原生 SAF / Security-Scoped Bookmark 目录选择器直接读取整目录，
    // 避免退化到系统相册选择器触发“仅能访问所选照片”提示与 100 张上限。
    if (Platform.isAndroid || Platform.isIOS) {
      final bridge = ref.read(externalRootsBridgeProvider);
      final pickedRoot = await bridge.pickDirectory();
      if (pickedRoot == null) return null;
      return _importPickedExternalRoot(
        pickedRoot,
        bridge,
        onPasswordPrompt: onPasswordPrompt,
      );
    }

    final dirPath = await _picker.pickComicDirectory();
    if (dirPath == null || dirPath.isEmpty) return null;

    final token = _beginTask(total: 1);
    try {
      final result = await _importer.importDirectory(
        dirPath,
        onProgress: _onProgress,
        onPasswordPrompt: onPasswordPrompt,
        cancelToken: token,
      );
      await _finishImport(result);
      return result;
    } on Object {
      state = state.copyWith(busy: false, cancelling: false, currentName: '');
      rethrow;
    } finally {
      if (identical(_activeCancelToken, token)) _activeCancelToken = null;
    }
  }

  /// 将通过外部目录桥接选中的目录快照导入受管沙盒并在未挂载时自动释放临时权限。
  Future<LocalImportBatchResult?> importExternalDirectoryRoot(
    MountedExternalRoot pickedRoot, {
    ArchivePasswordPromptCallback? onPasswordPrompt,
  }) async {
    if (state.busy) return null;
    final bridge = ref.read(externalRootsBridgeProvider);
    return _importPickedExternalRoot(
      pickedRoot,
      bridge,
      onPasswordPrompt: onPasswordPrompt,
    );
  }

  Future<LocalImportBatchResult> _importPickedExternalRoot(
    MountedExternalRoot pickedRoot,
    ExternalRootsBridge bridge, {
    ArchivePasswordPromptCallback? onPasswordPrompt,
  }) async {
    final token = _beginTask(total: 1, currentName: pickedRoot.displayName);
    try {
      final result = pickedRoot.kind == ExternalRootKind.localDirectory
          ? await _importer.importDirectory(
              pickedRoot.uriOrBookmark,
              onProgress: _onProgress,
              onPasswordPrompt: onPasswordPrompt,
              cancelToken: token,
            )
          : await _importer.importExternalDirectory(
              pickedRoot,
              bridge,
              onProgress: _onProgress,
              onPasswordPrompt: onPasswordPrompt,
              cancelToken: token,
            );
      await _finishImport(result);
      return result;
    } on Object {
      state = state.copyWith(busy: false, cancelling: false, currentName: '');
      rethrow;
    } finally {
      if (identical(_activeCancelToken, token)) _activeCancelToken = null;
      if (pickedRoot.kind != ExternalRootKind.localDirectory && ref.mounted) {
        final mounted = await ref
            .read(mountedRootsRepositoryProvider)
            .listRoots();
        final alreadyMounted = mounted.any(
          (MountedRootSummary r) => r.uriOrBookmark == pickedRoot.uriOrBookmark,
        );
        if (!alreadyMounted) {
          await bridge.releasePermission(pickedRoot);
        }
      }
    }
  }

  /// 直接导入外部传入的单个文件路径（供系统「用 Yomu 打开」Intent 调用，LMA-12）。
  Future<LocalImportBatchResult?> importExternalFile(
    String filePath, {
    String? fileName,
  }) async {
    if (state.busy) return null;
    final resolvedName =
        fileName ?? filePath.replaceAll(r'\', '/').split('/').last;
    final token = _beginTask(total: 1, currentName: resolvedName);
    try {
      final result = await _importer.importArchiveFiles(
        <PickedComicFile>[
          PickedComicFile.fromFile(File(filePath), name: resolvedName),
        ],
        onProgress: _onProgress,
        cancelToken: token,
      );
      await _finishImport(result, switchToLocal: true);
      return result;
    } on Object {
      state = state.copyWith(busy: false, cancelling: false, currentName: '');
      rethrow;
    } finally {
      if (identical(_activeCancelToken, token)) _activeCancelToken = null;
    }
  }

  void _onProgress(int completed, int total, String currentName) {
    if (!ref.mounted) return;
    state = state.copyWith(
      completed: completed,
      total: total,
      currentName: currentName,
    );
  }

  Future<void> _finishImport(
    LocalImportBatchResult result, {
    bool switchToLocal = false,
  }) async {
    if (!ref.mounted) return;
    state = LocalImportState(busy: false, lastResult: result);
    if (result.importedCount <= 0) return;

    if (switchToLocal) {
      await ref
          .read(activeSourceProvider.notifier)
          .selectSource(kLocalSourceKey);
    }
    invalidateLocalCatalogProviders(ref);
  }
}

final NotifierProvider<LocalImportController, LocalImportState>
localImportProvider = NotifierProvider<LocalImportController, LocalImportState>(
  LocalImportController.new,
);
