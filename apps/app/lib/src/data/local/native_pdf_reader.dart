import 'dart:async';
import 'dart:typed_data';

import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 基于平台原生 PDF 引擎（Android `PdfRenderer` / iOS `PDFKit`）的漫画读取器适配器（LMB-11）。
///
/// 实现统一 [ComicArchiveReader] 接口，零拷贝按需光栅化指定页，并支持：
/// - 缩略图快速渲染（480px 宽）；
/// - 标准阅读渲染（1600px 宽）；
/// - 缩放后高清重绘（最高 2800px 宽）；
/// - 超长条漫单页（`h/w > 3.0`）自动按分镜留白切分为无缝连续的虚拟页，并按裁剪区间高清渲染；
/// - PDF 内嵌大纲直接映射为单本书内部章节目录（切分后自动重映射到虚拟页码）。
final class NativePdfComicReader implements ComicArchiveReader {
  NativePdfComicReader._({
    required NativePdfBridge bridge,
    required String filePath,
    required List<ArchivePageEntry> pages,
    required List<PdfPageSlice> slices,
    required ComicInfoMetadata? metadata,
    required List<ArchiveChapter> chapters,
    String? password,
    FutureOr<void> Function()? onClose,
  }) : _bridge = bridge,
       _filePath = filePath,
       _password = password,
       _onClose = onClose,
       _slices = List<PdfPageSlice>.unmodifiable(slices),
       pages = List<ArchivePageEntry>.unmodifiable(pages),
       embeddedMetadata = metadata,
       chapters = List<ArchiveChapter>.unmodifiable(chapters);

  static const int defaultThumbnailWidthPx = 480;
  static const int defaultDisplayWidthPx = 1600;
  static const int defaultZoomHdWidthPx = 2800;

  static Future<NativePdfComicReader> open(
    NativePdfBridge bridge,
    String filePath, {
    String? password,
    FutureOr<void> Function()? onClose,
  }) async {
    final PdfDocumentInfo info;
    try {
      info = await bridge.inspect(filePath, password: password);
    } on PdfPlatformException catch (e) {
      throw _mapPdfError(e);
    }

    if (info.pageCount <= 0) {
      throw const ArchiveException(ArchiveErrorKind.noImages, 'Empty PDF');
    }

    final pages = <ArchivePageEntry>[];
    final slices = <PdfPageSlice>[];
    var anySplit = false;

    for (var i = 0; i < info.pageCount; i++) {
      final metrics = i < info.pages.length ? info.pages[i] : null;
      final wPt = metrics?.widthPt ?? 800;
      final hPt = metrics?.heightPt ?? 1200;
      final gutters = <TallPageGutterBand>[
        if (metrics != null)
          for (final band in metrics.gutterBands)
            TallPageGutterBand(startPt: band.startPt, endPt: band.endPt),
      ];
      final pageSlices = computeTallPdfPageSlices(
        physicalPageNumber: i + 1,
        widthPt: wPt,
        heightPt: hPt,
        gutters: gutters,
      );
      if (pageSlices.length > 1) anySplit = true;
      for (final slice in pageSlices) {
        slices.add(slice);
        pages.add(
          ArchivePageEntry(
            number: pages.length + 1,
            entryName: slice.toEntryName(),
            uncompressedSize: 0,
            width: slice.pageWidthPt * 2,
            height: slice.sliceHeightPt * 2,
            mediaType: 'image/png',
          ),
        );
      }
    }

    final chapters = <ArchiveChapter>[];
    final seenPages = <int>{};
    for (final item in info.outline) {
      final clampedPhysical = item.startPage.clamp(1, info.pageCount);
      final mapped = remapPhysicalPageToVirtual(clampedPhysical, slices);
      if (seenPages.add(mapped)) {
        chapters.add(ArchiveChapter(title: item.title, startPage: mapped));
      }
    }
    chapters.sort((a, b) => a.startPage.compareTo(b.startPage));

    final hasMeta = info.title != null || info.author != null || anySplit;
    final metadata = hasMeta
        ? ComicInfoMetadata(
            title: info.title,
            authors: info.author != null
                ? <String>[info.author!]
                : const <String>[],
            readingDirection: anySplit
                ? ReadingDirection.webtoon
                : ReadingDirection.unknown,
          )
        : null;

    return NativePdfComicReader._(
      bridge: bridge,
      filePath: filePath,
      pages: pages,
      slices: slices,
      metadata: metadata,
      chapters: chapters,
      password: password,
      onClose: onClose,
    );
  }

  /// 利用数据库已缓存的页尺寸与分片键直接构造，打开阅读器时零 inspect 延迟。
  factory NativePdfComicReader.fromIndexedPages(
    NativePdfBridge bridge,
    String filePath,
    List<ArchivePageEntry> indexedPages, {
    String? password,
    FutureOr<void> Function()? onClose,
  }) {
    final slices = <PdfPageSlice>[];
    for (var i = 0; i < indexedPages.length; i++) {
      final entry = indexedPages[i];
      final parsed = parsePdfSliceEntryName(entry.entryName);
      if (parsed != null) {
        final widthPt = ((entry.width ?? 1600) / 2).round().clamp(1, 100000);
        slices.add(
          PdfPageSlice(
            physicalPageNumber: parsed.physicalPageNumber,
            sliceIndex: i,
            topPt: parsed.topPt,
            bottomPt: parsed.bottomPt,
            pageWidthPt: widthPt,
            pageHeightPt: parsed.totalHeightPt,
          ),
        );
      } else {
        final widthPt = ((entry.width ?? 1600) / 2).round().clamp(1, 100000);
        final heightPt = ((entry.height ?? 2400) / 2).round().clamp(1, 100000);
        slices.add(
          PdfPageSlice(
            physicalPageNumber: entry.number,
            sliceIndex: 0,
            topPt: 0,
            bottomPt: heightPt,
            pageWidthPt: widthPt,
            pageHeightPt: heightPt,
          ),
        );
      }
    }
    return NativePdfComicReader._(
      bridge: bridge,
      filePath: filePath,
      pages: indexedPages,
      slices: slices,
      metadata: null,
      chapters: const <ArchiveChapter>[],
      password: password,
      onClose: onClose,
    );
  }

  final NativePdfBridge _bridge;
  final String _filePath;
  final String? _password;
  final FutureOr<void> Function()? _onClose;
  final List<PdfPageSlice> _slices;
  bool _closed = false;

  /// 虚拟页切片元数据（与 [pages] 一一对应，供旧进度重映射与调试使用）。
  List<PdfPageSlice> get slices => _slices;

  /// 本 PDF 是否包含经虚拟切分的超长条漫页。
  bool get hasTallSlices => _slices.any((s) => !s.isFullPage);

  @override
  final List<ArchivePageEntry> pages;

  @override
  Uint8List? get comicInfoBytes => null;

  @override
  final ComicInfoMetadata? embeddedMetadata;

  @override
  final List<ArchiveChapter> chapters;

  @override
  Future<Uint8List> readPage(int pageNumber) =>
      renderAtWidth(pageNumber, targetWidthPx: defaultDisplayWidthPx);

  /// 按指定宽度像素光栅化单页或虚拟分片（供缩略图 480px、阅读 1600px 或缩放高清 2800px 使用）。
  Future<Uint8List> renderAtWidth(
    int pageNumber, {
    required int targetWidthPx,
  }) async {
    if (pageNumber < 1 || pageNumber > pages.length) {
      throw ArchiveException(
        ArchiveErrorKind.pageOutOfRange,
        'PDF page $pageNumber out of 1..${pages.length}',
      );
    }
    final slice = _slices[pageNumber - 1];
    try {
      return await _bridge.renderPage(
        filePath: _filePath,
        pageNumber: slice.physicalPageNumber,
        targetWidthPx: targetWidthPx,
        clipTopFraction: slice.isFullPage ? null : slice.clipTopFraction,
        clipBottomFraction: slice.isFullPage ? null : slice.clipBottomFraction,
        password: _password,
      );
    } on PdfPlatformException catch (e) {
      throw _mapPdfError(e);
    }
  }

  @override
  Future<Uint8List?> readCoverImage() async => null;

  @override
  Future<void> close() async {
    try {
      await _bridge.closeDocument(_filePath);
    } finally {
      if (!_closed) {
        _closed = true;
        await _onClose?.call();
      }
    }
  }

  static ArchiveException _mapPdfError(PdfPlatformException e) {
    final kind = switch (e.kind) {
      PdfOpenErrorKind.invalidPassword => ArchiveErrorKind.encryptedArchive,
      PdfOpenErrorKind.passwordUnsupported =>
        ArchiveErrorKind.encryptedPdfUnsupported,
      PdfOpenErrorKind.corrupted => ArchiveErrorKind.corruptedArchive,
      PdfOpenErrorKind.unsupported => ArchiveErrorKind.unsupportedContainer,
      PdfOpenErrorKind.ioError => ArchiveErrorKind.ioError,
    };
    return ArchiveException(kind, e.message);
  }
}
