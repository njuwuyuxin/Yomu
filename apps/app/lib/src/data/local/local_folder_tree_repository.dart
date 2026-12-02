import 'dart:async';

import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_folder_tree.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 本地书库文件夹树构建仓储：组合编目库（[LocalCatalogDatabase]）与进度库（[ProgressDatabase]），
/// 屏蔽底层表结构，向 Provider 层暴露文件夹树快照与统一变更通知流。
final class LocalFolderTreeRepository {
  const LocalFolderTreeRepository({
    required LocalCatalogDatabase catalogDb,
    required ProgressDatabase progressDb,
  }) : _catalogDb = catalogDb,
       _progressDb = progressDb;

  final LocalCatalogDatabase _catalogDb;
  final ProgressDatabase _progressDb;

  /// 汇聚编目、挂载根与本地进度的变更流（任意一处变动即触发树重建）。
  Stream<void> watchChanges() {
    late StreamController<void> controller;
    StreamSubscription<Object?>? subCatalog;
    StreamSubscription<Object?>? subRoots;
    StreamSubscription<Object?>? subProgress;
    controller = StreamController<void>(
      onListen: () {
        subCatalog = _catalogDb.localCatalogUpdates().listen(
          (_) => controller.add(null),
        );
        subRoots = _catalogDb.mountedRootsUpdates().listen(
          (_) => controller.add(null),
        );
        subProgress = _progressDb.localProgressUpdates().listen(
          (_) => controller.add(null),
        );
      },
      onCancel: () async {
        await subCatalog?.cancel();
        await subRoots?.cancel();
        await subProgress?.cancel();
        await controller.close();
      },
    );
    return controller.stream;
  }

  /// 构建完整的本地书库逻辑文件夹树（含外部原位挂载目录树与受管导入目录）。
  Future<LocalFolderNode> buildTree(String importedGroupLabel) async {
    final books = await _catalogDb.select(_catalogDb.localBooksRows).get();
    if (books.isEmpty) {
      return const LocalFolderNode(
        path: '',
        name: '',
        subfolders: <LocalFolderNode>[],
        books: <LocalFolderBookItem>[],
        totalBooksCount: 0,
      );
    }

    final seriesRows = await _catalogDb
        .select(_catalogDb.localSeriesRows)
        .get();
    final seriesById = <String, LocalSeriesRow>{
      for (final s in seriesRows) s.id: s,
    };
    final rootRows = await _catalogDb.allMountedRoots();
    final rootNameById = <String, String>{
      for (final r in rootRows) r.id: r.displayName,
    };
    final progressByBook = await _progressDb.localReadProgressMap(
      books.map((LocalBooksRow b) => b.id),
    );

    final items = <LocalFolderBookItem>[];
    for (final b in books) {
      final series = seriesById[b.seriesId];
      final seriesTitle = series?.title ?? '';
      final direction = ReadingDirection.parse(series?.readingDirection);
      final segments = folderSegmentsForLocalBook(
        mountRootId: b.mountRootId,
        sourceRelativePath: b.sourceRelativePath,
        mountRootDisplayName: b.mountRootId == null
            ? null
            : rootNameById[b.mountRootId!],
        seriesTitle: seriesTitle,
        importedGroupLabel: importedGroupLabel,
      );
      items.add(
        LocalFolderBookItem(
          book: Book(
            id: b.id,
            seriesId: b.seriesId,
            seriesTitle: seriesTitle,
            name: b.name,
            number: b.number,
            pagesCount: b.pagesCount,
            mediaProfile: MediaProfile.divina,
            readProgress: progressByBook[b.id],
            sizeBytes: b.sizeBytes,
            sourceKey: kLocalSourceKey,
          ),
          direction: direction,
          folderSegments: segments,
          numberSort: b.numberSort,
          isCloudPlaceholder: b.isCloudPlaceholder,
          isRemoteMounted: LocalStorageKind.parse(b.storageKind).isRemote,
        ),
      );
    }

    return buildLocalFolderTree(items);
  }
}
