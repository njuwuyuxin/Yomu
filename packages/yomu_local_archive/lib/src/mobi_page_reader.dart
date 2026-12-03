import 'dart:typed_data';

import 'package:yomu_local_archive/src/archive_errors.dart';
import 'package:yomu_local_archive/src/byte_source.dart';
import 'package:yomu_local_archive/src/chapter_extractor.dart';
import 'package:yomu_local_archive/src/comic_info_parser.dart';
import 'package:yomu_local_archive/src/image_dimensions.dart';
import 'package:yomu_local_archive/src/mobi_binary.dart';
import 'package:yomu_local_archive/src/mobi_header.dart';
import 'package:yomu_local_archive/src/zip_page_reader.dart';

/// PalmDB 固定头长度（78 字节，含 2 字节记录数）。
const int _pdbHeaderLength = 78;

/// PalmDB 每条记录信息固定 8 字节：4 字节偏移 + 1 字节属性 + 3 字节唯一 ID。
const int _pdbRecordInfoLength = 8;

/// 嗅探 MOBI 图片宽高时最多读取的记录头字节数（覆盖带 EXIF/ICC 的 JPEG）。
const int _mobiDimensionProbeBytes = 32768;

/// 图片记录头嗅探字节数（覆盖 BMP / WebP 头部）。
const int _mobiImageHeadBytes = 32;

/// 判断路径是否为 MOBI / AZW / PRC 电子书（供扫描与导入扩展名过滤复用）。
///
/// 真实容器仍以 `BOOKMOBI` 魔数为准：伪后缀会被 `sniffContainerMagic` 纠正。
bool isMobiComicPath(String rawPath) {
  final norm = rawPath.replaceAll(r'\', '/').trim();
  if (norm.isEmpty || norm.endsWith('/')) return false;
  final segments = norm.split('/');
  for (final seg in segments) {
    if (seg.isEmpty) continue;
    if (seg == '__MACOSX' || seg.startsWith('.')) return false;
  }
  final lower = segments.last.toLowerCase();
  return lower.endsWith('.mobi') ||
      lower.endsWith('.azw') ||
      lower.endsWith('.prc');
}

/// 漫画型 `MOBI` / `AZW`（PalmDOC + MOBI 头 + EXTH）纯 Dart 随机读取器。
///
/// 格式要点（见 `docs/local-archive-formats.md`）：
/// - PalmDB 记录表提供每个记录的文件偏移，图片记录一条一图且顺序即阅读顺序；
/// - 图片记录本身不参与 PalmDOC 压缩，因此可按偏移 \(O(1)\) 直接读取原图字节；
/// - EXTH 201 / 202 分别给出封面与缩略图相对图片区起始记录的偏移，缩略图不能当页；
/// - EXTH 503 / 100 / 101 / 103 / 105 / 527 提供标题、作者、出版社、简介、标签与阅读方向；
/// - 带 DRM 的 MOBI（PalmDOC 加密标志非 0）无法用密码解开，明确拒绝而不是假装可解锁。
final class MobiComicReader implements ComicArchiveReader {
  MobiComicReader._({
    required RandomAccessByteSource source,
    required List<ArchivePageEntry> pages,
    required ComicInfoMetadata metadata,
  }) : _source = source,
       pages = List<ArchivePageEntry>.unmodifiable(pages),
       embeddedMetadata = metadata;

  /// 顺序扫描 PalmDB 记录表与图片记录，建立页表并解析 EXTH 元数据。
  static Future<MobiComicReader> open(
    RandomAccessByteSource source, {
    bool sniffDimensions = true,
  }) async {
    try {
      final totalLength = await source.length();
      if (totalLength <= 0) {
        throw const ArchiveException(ArchiveErrorKind.emptyFile);
      }
      if (totalLength < _pdbHeaderLength) {
        throw const ArchiveException(
          ArchiveErrorKind.corruptedArchive,
          'File smaller than PalmDB header',
        );
      }

      final pdbHeader = await source.readRange(0, _pdbHeaderLength);
      if (!_hasBookMobiSignature(pdbHeader)) {
        throw const ArchiveException(
          ArchiveErrorKind.unsupportedContainer,
          'Not a MOBI book (missing BOOKMOBI signature)',
        );
      }

      final recordCount = mobiU16(pdbHeader, 76);
      if (recordCount <= 0) {
        throw const ArchiveException(
          ArchiveErrorKind.corruptedArchive,
          'PalmDB has no records',
        );
      }
      final tableEnd = _pdbHeaderLength + recordCount * _pdbRecordInfoLength;
      if (tableEnd > totalLength) {
        throw const ArchiveException(
          ArchiveErrorKind.corruptedArchive,
          'PalmDB record table exceeds file length',
        );
      }

      final table = await source.readRange(
        _pdbHeaderLength,
        recordCount * _pdbRecordInfoLength,
      );
      final offsets = <int>[];
      for (var i = 0; i < recordCount; i++) {
        final offset = mobiU32(table, i * _pdbRecordInfoLength);
        if (offset < _pdbHeaderLength || offset >= totalLength) {
          throw const ArchiveException(
            ArchiveErrorKind.corruptedArchive,
            'PalmDB record offset out of bounds',
          );
        }
        if (offsets.isNotEmpty && offset < offsets.last) {
          throw const ArchiveException(
            ArchiveErrorKind.corruptedArchive,
            'PalmDB record offsets are not monotonic',
          );
        }
        offsets.add(offset);
      }

      final lengths = <int>[];
      for (var i = 0; i < recordCount; i++) {
        final end = i + 1 < recordCount ? offsets[i + 1] : totalLength;
        lengths.add(end - offsets[i]);
      }

      final record0 = await source.readRange(offsets.first, lengths.first);
      final header = parseMobiHeader(record0);

      final coverRecord = _relativeRecord(
        header.firstImageIndex,
        header.coverOffset,
        recordCount,
      );
      final thumbRecord = _relativeRecord(
        header.firstImageIndex,
        header.thumbOffset,
        recordCount,
      );
      // 只排除“与封面明确不同的缩略图记录”。没有 EXTH 201 时无法确认首图是封面还是
      // 缩略图，宁可多保留一页也不冒丢掉唯一页的风险。
      final skipRecord =
          (coverRecord != null &&
              thumbRecord != null &&
              thumbRecord != coverRecord)
          ? thumbRecord
          : null;

      var scanStart = header.firstImageIndex;
      if (scanStart == mobiNoIndex ||
          scanStart <= 0 ||
          scanStart >= recordCount) {
        scanStart = header.textRecordCount + 1;
      }
      if (scanStart <= 0 || scanStart >= recordCount) scanStart = 1;

      final pages = <ArchivePageEntry>[];
      var coverPageIndex = -1;
      for (var record = scanStart; record < recordCount; record++) {
        final length = lengths[record];
        if (length < 8) continue;
        if (record == skipRecord) continue;

        final head = await source.readRange(
          offsets[record],
          length < _mobiImageHeadBytes ? length : _mobiImageHeadBytes,
        );
        final kind = sniffMobiImageKind(head);
        if (kind == null) continue;

        ImageSize? dims;
        if (sniffDimensions) {
          final probeLength = length < _mobiDimensionProbeBytes
              ? length
              : _mobiDimensionProbeBytes;
          final probe = probeLength <= head.length
              ? head
              : await source.readRange(offsets[record], probeLength);
          dims = sniffImageDimensions(probe);
        }

        final pageNumber = pages.length + 1;
        if (record == coverRecord) coverPageIndex = pageNumber - 1;
        pages.add(
          ArchivePageEntry(
            number: pageNumber,
            entryName: _pageEntryName(pageNumber, kind.extension),
            uncompressedSize: length,
            compressedSize: length,
            localHeaderOffset: offsets[record],
            compressionMethod: 0,
            width: dims?.width,
            height: dims?.height,
            mediaType: kind.mediaType,
          ),
        );
      }

      if (pages.isEmpty) {
        throw const ArchiveException(ArchiveErrorKind.noImages);
      }

      final metadata = ComicInfoMetadata(
        title: header.title,
        authors: header.authors,
        publisher: header.publisher,
        summary: header.summary,
        tags: header.tags,
        releaseDate: header.releaseDate,
        readingDirection: header.readingDirection,
        frontCoverPageIndex: coverPageIndex >= 0 ? coverPageIndex : null,
      );

      return MobiComicReader._(
        source: source,
        pages: pages,
        metadata: metadata,
      );
    } on Object {
      await source.close();
      rethrow;
    }
  }

  final RandomAccessByteSource _source;

  @override
  final List<ArchivePageEntry> pages;

  @override
  Uint8List? get comicInfoBytes => null;

  @override
  final ComicInfoMetadata embeddedMetadata;

  @override
  List<ArchiveChapter> get chapters => const <ArchiveChapter>[];

  @override
  Future<Uint8List> readPage(int pageNumber) async {
    if (pageNumber < 1 || pageNumber > pages.length) {
      throw ArchiveException(
        ArchiveErrorKind.pageOutOfRange,
        'Page $pageNumber out of 1..${pages.length}',
      );
    }
    final entry = pages[pageNumber - 1];
    final bytes = await _source.readRange(
      entry.localHeaderOffset,
      entry.uncompressedSize,
    );
    if (bytes.length < entry.uncompressedSize) {
      throw const ArchiveException(
        ArchiveErrorKind.corruptedArchive,
        'Truncated MOBI image record',
      );
    }
    return bytes;
  }

  @override
  Future<Uint8List?> readCoverImage() async => null;

  @override
  Future<void> close() => _source.close();
}

bool _hasBookMobiSignature(Uint8List header) {
  if (header.length < 68) return false;
  return mobiAsciiEquals(header, 60, 'BOOK') &&
      mobiAsciiEquals(header, 64, 'MOBI');
}

int? _relativeRecord(
  int firstImageIndex,
  int? relativeOffset,
  int recordCount,
) {
  if (relativeOffset == null ||
      firstImageIndex == mobiNoIndex ||
      firstImageIndex <= 0) {
    return null;
  }
  final record = firstImageIndex + relativeOffset;
  return (record > 0 && record < recordCount) ? record : null;
}

String _pageEntryName(int pageNumber, String extension) =>
    'image_${pageNumber.toString().padLeft(5, '0')}$extension';
