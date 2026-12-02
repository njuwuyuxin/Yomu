import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/providers/book_read_provider.dart';
import 'package:yomu/src/providers/download_policy_gate.dart';
import 'package:yomu/src/providers/external_roots_providers.dart';
import 'package:yomu/src/providers/local_catalog_actions_provider.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 单本书上下文菜单的领域命令控制器：
/// 收口已读切换（含「读完自动删除下载」策略联动）、远端书保存离线、拆分与删除，
/// 所有方法均返回密封 [ActionResult]，Widget 不再编排业务策略或捕获底层异常。
final Provider<BookActionsController> bookActionsControllerProvider =
    Provider<BookActionsController>(BookActionsController.new);

final class BookActionsController {
  const BookActionsController(this._ref);

  final Ref _ref;

  /// 标记单本书为已读/未读；标记已读后自动按下载策略清理已完成下载（DLD-01）。
  Future<ActionResult<void>> setRead(Book book, {required bool read}) =>
      guardAction<void>(() async {
        await _ref
            .read(bookReadProvider.notifier)
            .setRead(
              book.id,
              read: read,
              pagesCount: book.pagesCount,
              seriesId: book.seriesId,
              sourceKey: book.sourceKey,
            );
        if (read) {
          await maybeDeleteReadDownload(_ref, book);
        }
      }, tag: 'BookActionsController.setRead');

  /// 将远程原位挂载书籍保存到本机离线沙盒。
  Future<ActionResult<bool>> saveRemoteBookOffline(String bookId) =>
      guardAction<bool>(
        () => _ref.read(saveRemoteBookOfflineActionProvider)(bookId),
        tag: 'BookActionsController.saveRemoteBookOffline',
      );

  /// 将多卷本地系列中的单册拆分为独立系列。
  Future<ActionResult<String?>> splitLocalBook(Book book) => _ref
      .read(localCatalogActionsProvider)
      .splitBookToOwnSeries(book.id, currentSeriesId: book.seriesId);

  /// 删除单本本地书籍；返回值表示所属系列是否已变空而被一并移除。
  Future<ActionResult<bool>> deleteLocalBook(Book book) => _ref
      .read(localCatalogActionsProvider)
      .deleteBook(book.id, seriesId: book.seriesId);
}
