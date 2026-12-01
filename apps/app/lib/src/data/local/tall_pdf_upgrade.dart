import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/local/native_pdf_reader.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 将 `LocalPagesRow` 列表映射为 [ArchivePageEntry] 列表。
List<ArchivePageEntry> localPageRowsToArchiveEntries(
  List<LocalPagesRow> rows,
) => <ArchivePageEntry>[
  for (final p in rows)
    ArchivePageEntry(
      number: p.pageNumber,
      entryName: p.entryName,
      uncompressedSize: p.uncompressedSize,
      compressedSize: p.compressedSize,
      localHeaderOffset: p.localHeaderOffset,
      compressionMethod: p.compressionMethod,
      width: p.width,
      height: p.height,
      mediaType: p.mediaType,
    ),
];

/// 将 [ArchivePageEntry] 列表映射为携带 `fromTallStrip` 标记的 [PageInfo] 列表。
List<PageInfo> archiveEntriesToPageInfos(List<ArchivePageEntry> entries) =>
    <PageInfo>[
      for (final e in entries)
        PageInfo(
          number: e.number,
          width: e.width,
          height: e.height,
          mediaType: e.mediaType,
          sizeBytes: e.uncompressedSize,
          fromTallStrip: isPdfSliceEntryName(e.entryName),
        ),
    ];

/// 将已缓存的 `LocalPagesRow` 列表映射为 [PageInfo] 列表。
List<PageInfo> localPageRowsToPageInfos(List<LocalPagesRow> rows) => <PageInfo>[
  for (final p in rows)
    PageInfo(
      number: p.pageNumber,
      width: p.width,
      height: p.height,
      mediaType: p.mediaType,
      sizeBytes: p.uncompressedSize,
      fromTallStrip: isPdfSliceEntryName(p.entryName),
    ),
];

/// 判断已入库的本地 PDF 页表是否仍停留在未切分的旧超长单页状态（需一次性静默升级）。
bool needsTallPdfSliceUpgrade(
  LocalBooksRow bookRow,
  List<LocalPagesRow> indexed,
) {
  if (!LocalStorageKind.parse(bookRow.storageKind).isPdf) return false;
  if (indexed.isEmpty) return false;
  for (final row in indexed) {
    if (isPdfSliceEntryName(row.entryName)) return false;
    final w = row.width ?? 0;
    final h = row.height ?? 0;
    if (shouldSplitTallPdfPage(widthPt: w, heightPt: h)) return true;
  }
  return false;
}

/// 若系列阅读方向仍为 `unknown` 且未人工锁定，则自动升级为 `webtoon`。
Future<void> upgradeSeriesDirectionToWebtoonIfUnknown(
  ProgressDatabase db,
  String seriesId,
) async {
  final series = await db.localSeriesRowById(seriesId);
  if (series == null ||
      series.metadataLocked ||
      series.readingDirection != ReadingDirection.unknown.name) {
    return;
  }
  await (db.update(
    db.localSeriesRows,
  )..where((t) => t.id.equals(series.id))).write(
    LocalSeriesRowsCompanion(
      readingDirection: Value<String>(ReadingDirection.webtoon.name),
      updatedAt: Value<DateTime>(DateTime.now().toUtc()),
    ),
  );
}

/// 将旧版本已入库的超长单页 PDF 静默升级为智能留白虚拟分页：
/// - 回填虚拟页表、总页数与重映射后的章节目录；
/// - 若存在未读完的旧物理页进度，映射到对应物理页的首片虚拟页；
/// - 若所属系列方向仍为 `unknown` 且未锁定，自动升级为 `webtoon`；
/// - 若已有旧压扁封面缩略图，用第 1 片正常比例图覆盖刷新。
Future<void> persistUpgradedTallPdfBook({
  required ProgressDatabase db,
  required LocalComicsStorage storage,
  required LocalBooksRow bookRow,
  required NativePdfComicReader reader,
  CoverThumbnailEncoder coverEncoder = encodeDefaultCoverThumbnail,
}) async {
  await db.backfillLocalBookPagesAndChapters(
    bookId: bookRow.id,
    pages: reader.pages,
    chapters: reader.chapters,
  );

  // 同步重映射未读完的旧物理页进度（例如旧第 2/2 页 → 物理第 2 页的首片虚拟页）。
  final existingProgress = await db.record(bookRow.id, scope: kLocalSourceKey);
  if (existingProgress != null &&
      !existingProgress.completed &&
      existingProgress.page > 1 &&
      reader.slices.isNotEmpty) {
    final remapped = remapPhysicalPageToVirtual(
      existingProgress.page,
      reader.slices,
    );
    if (remapped != existingProgress.page) {
      await (db.update(db.localProgress)..where(
            (t) =>
                t.scope.equals(kLocalSourceKey) & t.bookId.equals(bookRow.id),
          ))
          .write(LocalProgressCompanion(page: Value<int>(remapped)));
    }
  }

  if (reader.hasTallSlices) {
    await upgradeSeriesDirectionToWebtoonIfUnknown(db, bookRow.seriesId);
  }

  // 刷新旧的压扁封面缩略图（失败不影响正文阅读）。
  final coverPath = bookRow.coverThumbPath;
  if (coverPath != null && coverPath.isNotEmpty && reader.pages.isNotEmpty) {
    try {
      final raw = await reader.renderAtWidth(
        1,
        targetWidthPx: NativePdfComicReader.defaultThumbnailWidthPx,
      );
      final encoded = await coverEncoder(
        raw,
        direction: ReadingDirection.webtoon,
      );
      if (encoded != null && encoded.isNotEmpty) {
        final file = await storage.resolveFile(coverPath);
        await file.parent.create(recursive: true);
        await file.writeAsBytes(encoded, flush: true);
      }
    } on Exception catch (error) {
      debugPrint(
        'persistUpgradedTallPdfBook: refresh cover(${bookRow.id}) failed: $error',
      );
    }
  }
}
