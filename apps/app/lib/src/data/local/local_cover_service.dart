import 'dart:io';
import 'dart:typed_data';

import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/local/comic_file_picker.dart';
import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu/src/data/local/local_catalog_cover_dao.dart';
import 'package:yomu/src/data/local/local_catalog_edit_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_library_repository.dart';
import 'package:yomu/src/data/local/local_reader_repository.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 自定义封面编码函数签名（单测可注入纯 Dart 假编码避免 Skia 异步死锁）。
typedef CustomCoverEncoder = Future<Uint8List?> Function(Uint8List imageBytes);

/// 本地系列封面设置抽屉的只读数据快照（系列全部分卷 + 当前封面来源）。
final class LocalSeriesCoverSheetData {
  const LocalSeriesCoverSheetData({
    required this.books,
    required this.coverBookId,
    required this.customCoverPath,
  });

  final List<Book> books;
  final String? coverBookId;
  final String? customCoverPath;

  bool get hasCustomCover =>
      customCoverPath != null && customCoverPath!.isNotEmpty;

  /// 当前生效的单行本封面 ID；使用自定义上传图片或系列无分卷时返回 `null`。
  String? get activeVolumeBookId {
    if (hasCustomCover || books.isEmpty) return null;
    if (coverBookId != null && books.any((Book b) => b.id == coverBookId)) {
      return coverBookId;
    }
    return books.first.id;
  }
}

const int _maxCustomCoverBytes = 50 * 1024 * 1024;

/// 本地漫画封面管理服务：统一收口「阅读器当前页设封」「选单行本封面」「上传自定义图片」
/// 与封面抽屉数据读取，替代原分散在 `LocalCatalogMutator` 与 `extension LocalSeriesCoverMutator` 中的实现。
final class LocalCoverService {
  LocalCoverService({
    required LocalCatalogDatabase db,
    required LocalComicsStorage storage,
    required LocalLibraryRepository libraryRepository,
    required LocalReaderRepository readerRepository,
    required ComicFilePicker filePicker,
    CustomCoverEncoder customEncoder = encodeCustomCoverImage,
  }) : _db = db,
       _storage = storage,
       _libraryRepository = libraryRepository,
       _readerRepository = readerRepository,
       _filePicker = filePicker,
       _customEncoder = customEncoder;

  final LocalCatalogDatabase _db;
  final LocalComicsStorage _storage;
  final LocalLibraryRepository _libraryRepository;
  final LocalReaderRepository _readerRepository;
  final ComicFilePicker _filePicker;
  final CustomCoverEncoder _customEncoder;

  /// 读取指定本地系列的封面配置与全部分卷列表。
  Future<LocalSeriesCoverSheetData> loadSeriesCoverSheetData(
    String seriesId,
  ) async {
    final booksPage = await _libraryRepository.books(seriesId, size: 10000);
    final config = await _db.localSeriesCoverConfig(seriesId);
    return LocalSeriesCoverSheetData(
      books: booksPage.items,
      coverBookId: config?.coverBookId,
      customCoverPath: config?.customCoverPath,
    );
  }

  /// 将阅读器当前页图像字节设为本地书籍及所属系列的封面（LMA-11）。
  Future<bool> setCoverFromBookPage({
    required String bookId,
    required String seriesId,
    required int pageNumber,
  }) async {
    if (await _db.localBookRowById(bookId) == null) return false;
    final rawBytes = await _readerRepository.pageImage(bookId, pageNumber);
    final encoded = await encodeDefaultCoverThumbnail(
      rawBytes,
      direction: ReadingDirection.unknown,
    );
    final payload = (encoded != null && encoded.isNotEmpty)
        ? encoded
        : rawBytes;

    final safeBook = bookId.replaceAll(':', '_');
    final ext = coverFileExtensionForBytes(payload);
    final relPath =
        'covers/custom_${safeBook}_${DateTime.now().microsecondsSinceEpoch}.$ext';
    final file = await _storage.resolveFile(relPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(payload, flush: true);

    await _db.setLocalCoverPaths(
      bookId: bookId,
      seriesId: seriesId,
      coverRelativePath: relPath,
    );
    return true;
  }

  /// 将指定单行本 [bookId] 的封面设为所属本地系列 [seriesId] 的系列封面。
  Future<bool> setSeriesCoverFromBook({
    required String seriesId,
    required String bookId,
  }) async {
    final result = await _db.setLocalSeriesCoverBook(
      seriesId: seriesId,
      bookId: bookId,
    );
    if (!result.updated) return false;
    await _deleteCoverFileIfPresent(result.obsoleteCoverPath);
    return true;
  }

  /// 将给定的本地图片字节编码落盘并设为 [seriesId] 的系列封面。
  Future<bool> setSeriesCustomCoverBytes({
    required String seriesId,
    required Uint8List imageBytes,
  }) async {
    if (imageBytes.isEmpty) return false;
    if (await _db.localSeriesRowById(seriesId) == null) return false;

    final encoded = await _customEncoder(imageBytes);
    if (encoded == null || encoded.isEmpty) return false;

    final safeSeries = seriesId.replaceAll(':', '_');
    final ext = coverFileExtensionForBytes(encoded);
    final relPath =
        'covers/custom_series_${safeSeries}_${DateTime.now().microsecondsSinceEpoch}.$ext';
    final file = await _storage.resolveFile(relPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(encoded, flush: true);

    final result = await _db.replaceLocalSeriesCustomCover(
      seriesId: seriesId,
      coverRelativePath: relPath,
    );
    if (!result.updated) {
      await _deleteCoverFileIfPresent(relPath);
      return false;
    }
    await _deleteCoverFileIfPresent(result.obsoleteCoverPath);
    return true;
  }

  /// 唤起系统图片选择器，将用户选中的图片设为 [seriesId] 的系列封面。
  ///
  /// 明确区分用户取消（[ActionCancelled]）、无效/超大图片或 I/O 失败（[ActionFailure]）与更新成功（[ActionSuccess]）。
  Future<ActionResult<void>> pickAndSetSeriesCustomCover({
    required String seriesId,
  }) async {
    final picked = await _filePicker.pickSingleImage();
    if (picked == null) return const ActionCancelled<void>();

    try {
      final builder = BytesBuilder(copy: false);
      var totalBytes = 0;
      await for (final chunk in picked.openRead()) {
        totalBytes += chunk.length;
        if (totalBytes > _maxCustomCoverBytes) {
          return const ActionFailure<void>(PageImageDecodeFailure());
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      if (bytes.isEmpty) {
        return const ActionFailure<void>(EmptyFileFailure());
      }
      final ok = await setSeriesCustomCoverBytes(
        seriesId: seriesId,
        imageBytes: bytes,
      );
      if (!ok) {
        return const ActionFailure<void>(PageImageDecodeFailure());
      }
      return const ActionSuccess<void>(null);
    } on Exception catch (error, stack) {
      AppLogger.instance.error(
        'LocalCoverService',
        'pick custom cover failed',
        error: error,
        stackTrace: stack,
      );
      return ActionFailure<void>(mapToShelfFailure(error));
    } finally {
      await _filePicker.clearTemporaryCache();
    }
  }

  Future<void> _deleteCoverFileIfPresent(String? relativePath) async {
    if (relativePath == null || relativePath.isEmpty) return;
    try {
      final file = await _storage.resolveFile(relativePath);
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException catch (error) {
      AppLogger.instance.warning(
        'LocalCoverService',
        'delete old cover skipped',
        error: error,
      );
    }
  }
}
