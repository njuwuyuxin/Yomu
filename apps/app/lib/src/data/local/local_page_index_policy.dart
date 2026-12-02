import 'package:yomu/src/data/local/external_folder_reader.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/local/native_pdf_reader.dart';
import 'package:yomu/src/data/local/tall_pdf_upgrade.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

/// 惰性索引或加密锁定的书籍首次成功打开后，按页表持久化策略回填页表与章节目录。
Future<void> backfillLazyBookIfNeeded({
  required LocalCatalogDatabase db,
  required LocalBooksRow row,
  required List<ArchivePageEntry> entries,
  required ComicArchiveReader reader,
}) async {
  if (entries.isEmpty && row.pagesCount == 0 && reader.pages.isNotEmpty) {
    final kind = LocalStorageKind.parse(row.storageKind);
    final persistedPages = shouldPersistLocalPages(reader, kind)
        ? (reader is NativePdfComicReader
              ? reader.pages
              : compactPagesForStorage(reader.pages))
        : const <ArchivePageEntry>[];
    await db.backfillLocalBookPagesAndChapters(
      bookId: row.id,
      pages: persistedPages,
      pagesCount: reader.pages.length,
      chapters: reader.chapters,
    );
    if (reader is NativePdfComicReader && reader.hasTallSlices) {
      await upgradeSeriesDirectionToWebtoonIfUnknown(db, row.seriesId);
    }
  }
}

/// 紧凑页表前缀压缩标记：后续页与首页共享长目录前缀时仅保存 `^<尾部文件名>`。
const String kCompactPagePrefixMarker = '^';

const int _minCompactPrefixLength = 24;

/// 判断某本书是否需要在 `local_pages_rows` 中持久化逐页索引。
///
/// 为了减轻墨水屏等小存储设备的 SQLite 体积压力：
/// - CBZ / ZIP / EPUB / TAR / CBR / CB7、受管图片目录、本地路径外部散图目录与普通 PDF
///   打开阅读器时均可毫秒级实时解析页表，扫描期 **0 行落盘**（仅保存 `pagesCount`）；
/// - 仅两类特例保留持久化页表：
///   1) 做过位图留白带切分的超长条漫 PDF（避免每次打开重复光栅化探测）；
///   2) 需按单页独立 URI 访问的外部散图目录（Android SAF `content://`、WebDAV、SMB）。
bool shouldPersistLocalPages(ComicArchiveReader reader, LocalStorageKind kind) {
  if (reader is NativePdfComicReader) {
    return reader.hasTallSlices;
  }
  if (reader is ExternalFolderComicReader && reader.pages.isNotEmpty) {
    return _isRemoteOrSafUri(reader.pages.first.entryName);
  }
  if (kind == LocalStorageKind.remoteFolder && reader.pages.isNotEmpty) {
    return true;
  }
  return false;
}

/// 将外部 URI 散图目录页表做紧凑编码：剥离重复的目录前缀并省略可由扩展名推导的 `mediaType`。
List<ArchivePageEntry> compactPagesForStorage(
  List<ArchivePageEntry> pages, {
  bool stripDerivableMediaType = true,
}) {
  if (pages.isEmpty) return const <ArchivePageEntry>[];
  final sharedPrefix = pages.length >= 2
      ? _extractDirectoryPrefix(pages.first.entryName)
      : '';
  final canCompact = sharedPrefix.length >= _minCompactPrefixLength;

  return <ArchivePageEntry>[
    for (var i = 0; i < pages.length; i++)
      _compactSingleEntry(
        pages[i],
        index: i,
        sharedPrefix: canCompact ? sharedPrefix : '',
        stripDerivableMediaType: stripDerivableMediaType,
      ),
  ];
}

/// 将 `local_pages_rows` 中的紧凑记录透明展开为完整 [ArchivePageEntry] 列表。
List<ArchivePageEntry> expandStoredLocalPages(List<LocalPagesRow> rows) {
  if (rows.isEmpty) return const <ArchivePageEntry>[];
  final basePrefix = _extractDirectoryPrefix(rows.first.entryName);

  return <ArchivePageEntry>[
    for (final p in rows) _expandSingleRow(p, basePrefix: basePrefix),
  ];
}

ArchivePageEntry _compactSingleEntry(
  ArchivePageEntry entry, {
  required int index,
  required String sharedPrefix,
  required bool stripDerivableMediaType,
}) {
  var storedName = entry.entryName;
  if (index > 0 &&
      sharedPrefix.isNotEmpty &&
      storedName.startsWith(sharedPrefix) &&
      storedName.length > sharedPrefix.length) {
    final suffix = storedName.substring(sharedPrefix.length);
    if (!suffix.startsWith(kCompactPagePrefixMarker)) {
      storedName = '$kCompactPagePrefixMarker$suffix';
    }
  }
  final derivedMime = mediaTypeForPath(entry.entryName);
  final storedMime = stripDerivableMediaType && entry.mediaType == derivedMime
      ? null
      : entry.mediaType;
  return ArchivePageEntry(
    number: entry.number,
    entryName: storedName,
    uncompressedSize: entry.uncompressedSize,
    compressedSize: entry.compressedSize,
    localHeaderOffset: entry.localHeaderOffset,
    compressionMethod: entry.compressionMethod,
    width: entry.width,
    height: entry.height,
    mediaType: storedMime,
  );
}

ArchivePageEntry _expandSingleRow(
  LocalPagesRow row, {
  required String basePrefix,
}) {
  final rawName = row.entryName;
  final expandedName =
      rawName.startsWith(kCompactPagePrefixMarker) && basePrefix.isNotEmpty
      ? '$basePrefix${rawName.substring(kCompactPagePrefixMarker.length)}'
      : rawName;
  return ArchivePageEntry(
    number: row.pageNumber,
    entryName: expandedName,
    uncompressedSize: row.uncompressedSize,
    compressedSize: row.compressedSize,
    localHeaderOffset: row.localHeaderOffset,
    compressionMethod: row.compressionMethod,
    width: row.width,
    height: row.height,
    mediaType: row.mediaType ?? mediaTypeForPath(expandedName),
  );
}

/// 提取 URI 或路径的目录前缀（保留末尾 `/` 或 URL 编码的 `%2F` / `%2f`）。
String _extractDirectoryPrefix(String entryName) {
  final slashIdx = entryName.lastIndexOf('/');
  final upperEncIdx = entryName.lastIndexOf('%2F');
  final lowerEncIdx = entryName.lastIndexOf('%2f');
  final encIdx = upperEncIdx > lowerEncIdx ? upperEncIdx : lowerEncIdx;

  final slashEnd = slashIdx >= 0 ? slashIdx + 1 : -1;
  final encEnd = encIdx >= 0 ? encIdx + 3 : -1;
  final cut = slashEnd > encEnd ? slashEnd : encEnd;
  if (cut <= 0 || cut >= entryName.length) return '';
  return entryName.substring(0, cut);
}

bool _isRemoteOrSafUri(String value) => value.contains('://');
