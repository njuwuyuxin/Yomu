import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/local/local_cover_service.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu_domain/yomu_domain.dart';

export 'package:yomu/src/data/local/local_cover_service.dart'
    show CustomCoverEncoder, LocalSeriesCoverSheetData;
export 'package:yomu/src/providers/source_registry_provider.dart'
    show customCoverImageEncoderProvider;

/// 读取指定本地系列的封面设置面板数据（经由 [LocalCoverService]，不直连数据库）。
final localSeriesCoverSheetDataProvider = FutureProvider.autoDispose
    .family<LocalSeriesCoverSheetData, String>((Ref ref, String seriesId) {
      return ref
          .watch(localCoverServiceProvider)
          .loadSeriesCoverSheetData(seriesId);
    });

/// 本地漫画封面命令控制器（统一收口阅读器设封、单行本选封与自定义图片上传）。
final Provider<LocalCoverActions> localCoverActionsProvider =
    Provider<LocalCoverActions>(LocalCoverActions.new);

final class LocalCoverActions {
  const LocalCoverActions(this._ref);

  final Ref _ref;

  /// 将阅读器当前页设为书籍及所属本地系列的封面。
  Future<ActionResult<bool>> setCoverFromBookPage({
    required String bookId,
    required String seriesId,
    required int pageNumber,
  }) => guardAction<bool>(() async {
    final ok = await _ref
        .read(localCoverServiceProvider)
        .setCoverFromBookPage(
          bookId: bookId,
          seriesId: seriesId,
          pageNumber: pageNumber,
        );
    if (ok) {
      _ref.invalidate(
        bookCoverProvider((sourceKey: kLocalSourceKey, id: bookId)),
      );
      _ref.invalidate(
        seriesCoverProvider((sourceKey: kLocalSourceKey, id: seriesId)),
      );
      invalidateLocalCatalogProviders(_ref, includeCuration: true);
    }
    return ok;
  }, tag: 'LocalCoverActions.setCoverFromBookPage');

  /// 将指定单行本 [bookId] 的封面设为所属本地系列 [seriesId] 的系列封面。
  Future<ActionResult<bool>> setSeriesCoverFromBook({
    required String seriesId,
    required String bookId,
  }) => guardAction<bool>(() async {
    final ok = await _ref
        .read(localCoverServiceProvider)
        .setSeriesCoverFromBook(seriesId: seriesId, bookId: bookId);
    if (ok) {
      invalidateLocalCatalogProviders(_ref, includeCuration: true);
    }
    return ok;
  }, tag: 'LocalCoverActions.setSeriesCoverFromBook');

  /// 将给定的本地图片字节编码落盘并设为 [seriesId] 的系列封面。
  Future<ActionResult<bool>> setSeriesCustomCoverBytes({
    required String seriesId,
    required Uint8List imageBytes,
  }) => guardAction<bool>(() async {
    final ok = await _ref
        .read(localCoverServiceProvider)
        .setSeriesCustomCoverBytes(seriesId: seriesId, imageBytes: imageBytes);
    if (ok) {
      invalidateLocalCatalogProviders(_ref, includeCuration: true);
    }
    return ok;
  }, tag: 'LocalCoverActions.setSeriesCustomCoverBytes');

  /// 唤起系统图片选择器，将用户选中的图片设为 [seriesId] 的系列封面。
  Future<ActionResult<void>> pickAndSetSeriesCustomCover({
    required String seriesId,
  }) async {
    final result = await _ref
        .read(localCoverServiceProvider)
        .pickAndSetSeriesCustomCover(seriesId: seriesId);
    if (result.isSuccess) {
      invalidateLocalCatalogProviders(_ref, includeCuration: true);
    }
    return result;
  }
}
