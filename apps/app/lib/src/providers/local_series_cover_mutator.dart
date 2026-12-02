import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu/src/data/local/local_catalog_cover_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/local_catalog_mutator_provider.dart';
import 'package:yomu/src/providers/local_import_provider.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 从设备相册/文件选择器上传自定义系列封面的结果。
enum SeriesCoverPickOutcome { updated, cancelled, failed }

/// 自定义封面编码器提供者（生产走 [encodeCustomCoverImage]，Widget 测试可注入纯 Dart 假编码避免 FakeAsync 下 Skia 死锁）。
final Provider<Future<Uint8List?> Function(Uint8List)>
customCoverImageEncoderProvider =
    Provider<Future<Uint8List?> Function(Uint8List)>(
      (Ref ref) => encodeCustomCoverImage,
    );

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
    if (coverBookId != null && books.any((b) => b.id == coverBookId)) {
      return coverBookId;
    }
    return books.first.id;
  }
}

/// 读取指定本地系列的封面设置面板数据（每次打开自动拉取最新快照，关闭自动释放）。
final localSeriesCoverSheetDataProvider = FutureProvider.autoDispose
    .family<LocalSeriesCoverSheetData, String>((
      Ref ref,
      String seriesId,
    ) async {
      final repo = ref.watch(localLibraryRepositoryProvider);
      final db = ref.watch(progressDatabaseProvider);
      final booksPage = await repo.books(seriesId, size: 10000);
      final config = await db.localSeriesCoverConfig(seriesId);
      return LocalSeriesCoverSheetData(
        books: booksPage.items,
        coverBookId: config?.coverBookId,
        customCoverPath: config?.customCoverPath,
      );
    });

const int _maxCustomCoverBytes = 50 * 1024 * 1024;

/// [LocalCatalogMutator] 的本地系列手动封面设置扩展（从单行本选封 / 上传自定义图片）。
extension LocalSeriesCoverMutator on LocalCatalogMutator {
  /// 将指定单行本 [bookId] 的封面设为所属本地系列 [seriesId] 的系列封面。
  Future<bool> setSeriesCoverFromBook({
    required String seriesId,
    required String bookId,
  }) async {
    final db = ref.read(progressDatabaseProvider);
    final result = await db.setLocalSeriesCoverBook(
      seriesId: seriesId,
      bookId: bookId,
    );
    if (!result.updated) return false;
    await _deleteCoverFileIfPresent(result.obsoleteCoverPath);
    invalidateLocalCatalogProviders(ref, includeCuration: true);
    return true;
  }

  /// 将给定的本地图片字节编码落盘并设为 [seriesId] 的系列封面。
  Future<bool> setSeriesCustomCoverBytes({
    required String seriesId,
    required Uint8List imageBytes,
  }) async {
    if (imageBytes.isEmpty) return false;
    final db = ref.read(progressDatabaseProvider);
    if (await db.localSeriesRowById(seriesId) == null) return false;

    final encode = ref.read(customCoverImageEncoderProvider);
    final encoded = await encode(imageBytes);
    if (encoded == null || encoded.isEmpty) return false;

    final storage = ref.read(localComicsStorageProvider);
    final safeSeries = seriesId.replaceAll(':', '_');
    final ext = coverFileExtensionForBytes(encoded);
    final relPath =
        'covers/custom_series_${safeSeries}_${DateTime.now().microsecondsSinceEpoch}.$ext';
    final file = await storage.resolveFile(relPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(encoded, flush: true);

    final result = await db.replaceLocalSeriesCustomCover(
      seriesId: seriesId,
      coverRelativePath: relPath,
    );
    if (!result.updated) {
      await _deleteCoverFileIfPresent(relPath);
      return false;
    }
    await _deleteCoverFileIfPresent(result.obsoleteCoverPath);
    invalidateLocalCatalogProviders(ref, includeCuration: true);
    return true;
  }

  /// 唤起系统图片选择器，将用户选中的图片设为 [seriesId] 的系列封面。
  Future<SeriesCoverPickOutcome> pickAndSetSeriesCustomCover({
    required String seriesId,
  }) async {
    final picker = ref.read(comicFilePickerProvider);
    final picked = await picker.pickSingleImage();
    if (picked == null) return SeriesCoverPickOutcome.cancelled;

    try {
      final builder = BytesBuilder(copy: false);
      var totalBytes = 0;
      await for (final chunk in picked.openRead()) {
        totalBytes += chunk.length;
        if (totalBytes > _maxCustomCoverBytes) {
          return SeriesCoverPickOutcome.failed;
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      if (bytes.isEmpty) return SeriesCoverPickOutcome.failed;
      final ok = await setSeriesCustomCoverBytes(
        seriesId: seriesId,
        imageBytes: bytes,
      );
      return ok
          ? SeriesCoverPickOutcome.updated
          : SeriesCoverPickOutcome.failed;
    } on FileSystemException catch (error) {
      debugPrint('LocalSeriesCoverMutator: read custom cover failed: $error');
      return SeriesCoverPickOutcome.failed;
    } on Exception catch (error) {
      debugPrint('LocalSeriesCoverMutator: set custom cover failed: $error');
      return SeriesCoverPickOutcome.failed;
    } finally {
      await picker.clearTemporaryCache();
    }
  }

  Future<void> _deleteCoverFileIfPresent(String? relativePath) async {
    if (relativePath == null || relativePath.isEmpty) return;
    try {
      final file = await ref
          .read(localComicsStorageProvider)
          .resolveFile(relativePath);
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException catch (error) {
      debugPrint('LocalSeriesCoverMutator: delete old cover skipped: $error');
    }
  }
}
