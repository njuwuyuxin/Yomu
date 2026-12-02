import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu/src/providers/source_scoped_providers.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 按显式 `sourceKey` 寻址单本书的章节与页级书签（强制非空，禁止回退激活源）。
typedef BookTocQuery = ({String sourceKey, String bookId});

/// 单本书内部章节目录（EPUB TOC / 多子目录 / `ComicInfo.xml` 书签，LMB-05）。
final bookChaptersProvider = FutureProvider.autoDispose
    .family<List<BookChapter>, BookTocQuery>((
      Ref ref,
      BookTocQuery query,
    ) async {
      if (!ref
          .watch(sourceCapabilitiesForKeyProvider(query.sourceKey))
          .supportsBookChapters) {
        return const <BookChapter>[];
      }
      return ref.watch(readerTocRepositoryProvider).bookChapters(query.bookId);
    });

/// 单本书的通用页级书签实时流（同时覆盖本机漫画与多台 Komga 远程漫画）。
final bookBookmarksProvider = StreamProvider.autoDispose
    .family<List<PageBookmark>, BookTocQuery>((Ref ref, BookTocQuery query) {
      return ref
          .watch(readerTocRepositoryProvider)
          .watchBookmarks(scope: query.sourceKey, bookId: query.bookId);
    });

/// 页级书签变更控制器（Widget 与 Provider 均经由 [ReaderTocRepository] 操作，不直连 DB）。
final Provider<PageBookmarkController> bookmarkControllerProvider =
    Provider<PageBookmarkController>(PageBookmarkController.new);

final class PageBookmarkController {
  const PageBookmarkController(this._ref);

  final Ref _ref;

  /// 切换某页的书签状态；返回切换后是否已添加（`true` 新增，`false` 移除）。
  Future<bool> toggle({
    required String bookId,
    required int page,
    required String sourceKey,
    String note = '',
  }) => _ref
      .read(readerTocRepositoryProvider)
      .toggleBookmark(scope: sourceKey, bookId: bookId, page: page, note: note);

  /// 切换某页的书签状态（返回密封 [ActionResult]，供阅读器顶栏零 `try/catch` 调用）。
  Future<ActionResult<bool>> toggleResult({
    required String bookId,
    required int page,
    required String sourceKey,
    String note = '',
  }) => guardAction<bool>(
    () => toggle(bookId: bookId, page: page, sourceKey: sourceKey, note: note),
    tag: 'PageBookmarkController.toggle',
  );

  Future<void> remove({
    required String bookId,
    required int page,
    required String sourceKey,
  }) => _ref
      .read(readerTocRepositoryProvider)
      .removeBookmark(scope: sourceKey, bookId: bookId, page: page);
}
