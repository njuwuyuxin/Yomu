import 'package:drift/drift.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';

/// 本地系列当前封面来源快照（优先 `customCoverPath`，否则取 `coverBookId` 或首卷）。
final class LocalSeriesCoverConfig {
  const LocalSeriesCoverConfig({
    required this.coverBookId,
    required this.customCoverPath,
  });

  final String? coverBookId;
  final String? customCoverPath;

  bool get hasCustomCover =>
      customCoverPath != null && customCoverPath!.isNotEmpty;
}

/// 更新本地系列封面后的事务结果（包含可安全回收的孤立旧封面相对路径）。
final class LocalSeriesCoverUpdateResult {
  const LocalSeriesCoverUpdateResult({
    required this.updated,
    this.obsoleteCoverPath,
  });

  final bool updated;

  /// 原自定义封面若已不再被任何书籍缩略图或其他系列引用，则返回供外层删除磁盘文件。
  final String? obsoleteCoverPath;
}

/// [LocalCatalogDatabase] 的本地系列手动封面设置扩展。
extension LocalCatalogCoverDao on LocalCatalogDatabase {
  /// 查询本地系列当前的封面配置；系列不存在时返回 `null`。
  Future<LocalSeriesCoverConfig?> localSeriesCoverConfig(
    String seriesId,
  ) async {
    final row = await (select(
      localSeriesRows,
    )..where((t) => t.id.equals(seriesId))).getSingleOrNull();
    if (row == null) return null;
    return LocalSeriesCoverConfig(
      coverBookId: row.coverBookId,
      customCoverPath: row.customCoverPath,
    );
  }

  /// 将本地系列的封面切换为该系列下指定单行本 [bookId] 的封面，并清除自定义封面路径。
  Future<LocalSeriesCoverUpdateResult> setLocalSeriesCoverBook({
    required String seriesId,
    required String bookId,
  }) {
    return transaction(() async {
      final series = await (select(
        localSeriesRows,
      )..where((t) => t.id.equals(seriesId))).getSingleOrNull();
      if (series == null) {
        return const LocalSeriesCoverUpdateResult(updated: false);
      }

      final book =
          await (select(localBooksRows)..where(
                (t) => t.id.equals(bookId) & t.seriesId.equals(seriesId),
              ))
              .getSingleOrNull();
      if (book == null) {
        return const LocalSeriesCoverUpdateResult(updated: false);
      }

      final oldCustomPath = series.customCoverPath;
      await (update(
        localSeriesRows,
      )..where((t) => t.id.equals(seriesId))).write(
        LocalSeriesRowsCompanion(
          coverBookId: Value<String?>(bookId),
          customCoverPath: const Value<String?>(null),
          updatedAt: Value<DateTime>(DateTime.now().toUtc()),
        ),
      );

      final obsolete = await _findOrphanedCustomCoverPath(
        oldCustomPath,
        excludeSeriesId: seriesId,
      );
      return LocalSeriesCoverUpdateResult(
        updated: true,
        obsoleteCoverPath: obsolete,
      );
    });
  }

  /// 替换本地系列的自定义封面图片相对路径，并返回已孤立可回收的旧封面路径。
  Future<LocalSeriesCoverUpdateResult> replaceLocalSeriesCustomCover({
    required String seriesId,
    required String coverRelativePath,
  }) {
    return transaction(() async {
      final series = await (select(
        localSeriesRows,
      )..where((t) => t.id.equals(seriesId))).getSingleOrNull();
      if (series == null) {
        return const LocalSeriesCoverUpdateResult(updated: false);
      }

      final oldCustomPath = series.customCoverPath;
      await (update(
        localSeriesRows,
      )..where((t) => t.id.equals(seriesId))).write(
        LocalSeriesRowsCompanion(
          customCoverPath: Value<String?>(coverRelativePath),
          updatedAt: Value<DateTime>(DateTime.now().toUtc()),
        ),
      );

      final obsolete = oldCustomPath == coverRelativePath
          ? null
          : await _findOrphanedCustomCoverPath(
              oldCustomPath,
              excludeSeriesId: seriesId,
            );
      return LocalSeriesCoverUpdateResult(
        updated: true,
        obsoleteCoverPath: obsolete,
      );
    });
  }

  Future<String?> _findOrphanedCustomCoverPath(
    String? oldPath, {
    required String excludeSeriesId,
  }) async {
    if (oldPath == null || oldPath.isEmpty) return null;

    final usedByBook =
        await (select(localBooksRows)
              ..where((t) => t.coverThumbPath.equals(oldPath))
              ..limit(1))
            .getSingleOrNull();
    if (usedByBook != null) return null;

    final usedByOtherSeries =
        await (select(localSeriesRows)
              ..where(
                (t) =>
                    t.id.isNotValue(excludeSeriesId) &
                    t.customCoverPath.equals(oldPath),
              )
              ..limit(1))
            .getSingleOrNull();
    if (usedByOtherSeries != null) return null;

    return oldPath;
  }
}
