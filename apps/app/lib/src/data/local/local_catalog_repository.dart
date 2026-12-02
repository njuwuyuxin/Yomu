import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:yomu/src/data/local/local_catalog_delete_dao.dart';
import 'package:yomu/src/data/local/local_catalog_edit_dao.dart';
import 'package:yomu/src/data/local/local_catalog_ids.dart';
import 'package:yomu/src/data/local/local_catalog_organize_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

/// 本地漫画编目写仓储：统一封装元数据编辑、系列整理与带沙盒清理的删除事务。
///
/// 与只读的 `LocalLibraryRepository` 职责互补：Provider 与 UI 不再直接操作底层 DAO 或沙盒目录。
final class LocalCatalogRepository {
  LocalCatalogRepository({
    required ProgressDatabase db,
    required LocalComicsStorage storage,
    required Future<void> Function(String bookId) onBeforeDeleteBook,
  }) : _db = db,
       _storage = storage,
       _onBeforeDeleteBook = onBeforeDeleteBook;

  final ProgressDatabase _db;
  final LocalComicsStorage _storage;
  final Future<void> Function(String bookId) _onBeforeDeleteBook;

  String _nextSeriesId() => generateLocalEntityId('s');

  /// 修改本地系列元数据并锁定（避免后续扫描回退覆盖）。
  Future<void> editSeries(
    String seriesId, {
    required String title,
    String? summary,
    List<String>? authors,
    List<String>? tags,
    ReadingDirection? readingDirection,
  }) {
    return _db.updateLocalSeriesMetadata(
      seriesId,
      title: title,
      summary: summary,
      authors: authors,
      tags: tags,
      readingDirection: readingDirection,
    );
  }

  /// 修改本地单本书籍标题与卷号。
  Future<void> editBook(
    String bookId, {
    required String name,
    required String number,
  }) {
    return _db.updateLocalBookMetadata(bookId, name: name, number: number);
  }

  /// 将多个本地系列合并为一个系列。
  Future<void> mergeSeries({
    required List<String> sourceSeriesIds,
    required String targetSeriesId,
    String? mergedTitle,
  }) {
    return _db.mergeLocalSeriesInto(
      sourceSeriesIds: sourceSeriesIds,
      targetSeriesId: targetSeriesId,
      mergedTitle: mergedTitle,
    );
  }

  /// 将多卷系列中的单册拆分为独立系列；已是单卷或不存在时返回 `null`。
  Future<String?> splitBookToOwnSeries(String bookId) {
    return _db.splitLocalBookToStandaloneSeries(
      bookId,
      generateSeriesId: _nextSeriesId,
    );
  }

  /// 将一本或多本本地书籍移入已有目标系列，返回因移空而被清理的原系列 ID 集合。
  Future<Set<String>> moveBooksToSeries({
    required List<String> bookIds,
    required String targetSeriesId,
  }) {
    return _db.moveLocalBooksToSeries(
      bookIds: bookIds,
      targetSeriesId: targetSeriesId,
    );
  }

  /// 新建本地系列并将指定书籍迁入其中。
  Future<({String newSeriesId, Set<String> emptiedSeriesIds})?>
  moveBooksToNewSeries({required List<String> bookIds, required String title}) {
    return _db.moveLocalBooksToNewSeries(
      bookIds: bookIds,
      title: title,
      generateSeriesId: _nextSeriesId,
    );
  }

  /// 分析本地书库，产出零散系列「智能整理」建议（只读不改库）。
  Future<List<SeriesMergeSuggestion>> analyzeAutoOrganizeSuggestions() =>
      _db.analyzeLocalAutoOrganizeSuggestions();

  /// 应用用户确认后的「智能整理」建议列表，返回成功合并的组数。
  Future<int> applyAutoOrganizeSuggestions(
    List<SeriesMergeSuggestion> suggestions,
  ) => _db.applyAutoOrganizeSuggestions(suggestions);

  /// 删除单本本地书籍、释放阅读句柄并清理沙盒文件；返回所属系列是否因变空而一并移除。
  Future<bool> deleteBook(String bookId) async {
    await _onBeforeDeleteBook(bookId);
    final deleted = await _db.deleteLocalBookFromDb(bookId);
    if (deleted == null) return false;
    await _purgePhysicalFiles(deleted);
    await _db.reclaimSpace();
    return deleted.seriesDeleted;
  }

  /// 批量删除一个或多个本地系列及其全部沙盒文件，返回实际移除的系列数。
  Future<int> deleteSeries(Iterable<String> seriesIds) async {
    var removedCount = 0;
    for (final sid in seriesIds) {
      final books = await _db.queryLocalSeriesBooks(sid, size: 10000);
      for (final b in books.items) {
        await _onBeforeDeleteBook(b.id);
      }
      final deleted = await _db.deleteLocalSeriesFromDb(sid);
      if (deleted != null) {
        removedCount++;
        await _purgePhysicalFiles(deleted);
      }
    }
    if (removedCount > 0) {
      await _db.reclaimSpace();
    }
    return removedCount;
  }

  Future<void> _purgePhysicalFiles(DeletedLocalPaths paths) async {
    for (final rel in paths.bookRelativePaths) {
      try {
        final targetFile = await _storage.resolveFile(rel);
        // 统一清理 `books/<safeBookFolder>` 整棵子目录，避免空目录残留。
        final bookContainerDir = targetFile.parent;
        if (await bookContainerDir.exists() &&
            bookContainerDir.path.replaceAll(r'\', '/').contains('/books/')) {
          await bookContainerDir.delete(recursive: true);
        } else if (await targetFile.exists()) {
          await targetFile.delete(recursive: true);
        } else {
          final targetDir = await _storage.resolveDirectory(rel);
          if (await targetDir.exists()) {
            await targetDir.parent.delete(recursive: true);
          }
        }
      } on FileSystemException catch (error) {
        // 磁盘文件已不存在时跳过，不中断其余清理。
        debugPrint('LocalCatalogRepository: delete book file skipped: $error');
      }
    }
    for (final coverRel in paths.coverRelativePaths) {
      try {
        final coverFile = await _storage.resolveFile(coverRel);
        if (await coverFile.exists()) {
          await coverFile.delete();
        }
      } on FileSystemException catch (error) {
        debugPrint('LocalCatalogRepository: delete cover file skipped: $error');
      }
    }
  }
}
