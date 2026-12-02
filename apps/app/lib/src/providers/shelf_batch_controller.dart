import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/active_source_provider.dart';
import 'package:yomu/src/providers/local_catalog_actions_provider.dart';
import 'package:yomu/src/providers/series_read_provider.dart';
import 'package:yomu/src/providers/shelf_selection_provider.dart';

/// 书架多选批量标已读/未读的汇总结果。
final class ShelfBatchMarkOutcome {
  const ShelfBatchMarkOutcome({required this.total, required this.failed});

  final int total;
  final int failed;

  int get succeeded => total - failed;
}

/// 书架多选批量操作控制器（LIB-03）：
/// 状态值为 `batchBusy`（防连点），把批量循环执行与选择态退出从 `LibraryScreen` 中抽离出来。
class ShelfBatchController extends Notifier<bool> {
  @override
  bool build() => false;

  /// 对选中的系列批量标记已读/未读；无选中项或忙时返回 `null`。
  ///
  /// 逐个发请求：Komga 的整系列已读本身按系列调用，失败项不中断其余项，最后汇总结果。
  Future<ShelfBatchMarkOutcome?> markSelected({required bool read}) async {
    final ids = ref.read(shelfSelectionProvider).ids.toList(growable: false);
    if (ids.isEmpty || state) return null;
    final sourceKey = ref.read(activeSourceProvider).sourceKey;
    state = true;
    var failed = 0;
    try {
      final reader = ref.read(seriesReadProvider.notifier);
      for (final id in ids) {
        try {
          await reader.setRead(id, read: read, sourceKey: sourceKey);
        } on ShelfFailure {
          failed++;
        }
      }
      if (ref.mounted) {
        ref.read(shelfSelectionProvider.notifier).exit();
      }
      return ShelfBatchMarkOutcome(total: ids.length, failed: failed);
    } finally {
      if (ref.mounted) state = false;
    }
  }

  /// 批量删除当前选中的本地系列；无选中项或忙时返回 `null`。
  Future<ActionResult<int>?> deleteSelectedLocal() async {
    final ids = ref.read(shelfSelectionProvider).ids.toList(growable: false);
    if (ids.isEmpty || state) return null;
    state = true;
    try {
      final result = await ref
          .read(localCatalogActionsProvider)
          .deleteSeries(ids);
      if (ref.mounted && result.isSuccess) {
        ref.read(shelfSelectionProvider.notifier).exit();
      }
      return result;
    } finally {
      if (ref.mounted) state = false;
    }
  }
}

final NotifierProvider<ShelfBatchController, bool>
shelfBatchControllerProvider = NotifierProvider<ShelfBatchController, bool>(
  ShelfBatchController.new,
);
