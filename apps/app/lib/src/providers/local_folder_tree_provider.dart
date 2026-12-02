import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/local/local_folder_tree.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';

export 'package:yomu/src/data/local/local_folder_tree.dart';

/// 本地书架双模浏览状态（LMB-10）：按系列聚合 vs 按真实文件夹树浏览。
enum LocalShelfBrowseMode { series, folders }

class LocalShelfBrowseModeController extends Notifier<LocalShelfBrowseMode> {
  @override
  LocalShelfBrowseMode build() => LocalShelfBrowseMode.series;

  void setMode(LocalShelfBrowseMode mode) => state = mode;

  void toggle() => state = state == LocalShelfBrowseMode.series
      ? LocalShelfBrowseMode.folders
      : LocalShelfBrowseMode.series;
}

final NotifierProvider<LocalShelfBrowseModeController, LocalShelfBrowseMode>
localShelfBrowseModeProvider =
    NotifierProvider<LocalShelfBrowseModeController, LocalShelfBrowseMode>(
      LocalShelfBrowseModeController.new,
    );

/// 文件夹树当前所处路径面包屑栈（空列表 = 逻辑根目录）。
class LocalFolderBreadcrumbController extends Notifier<List<String>> {
  @override
  List<String> build() => const <String>[];

  void enter(String segment) => state = <String>[...state, segment];

  void popOne() {
    if (state.isEmpty) return;
    state = state.sublist(0, state.length - 1);
  }

  void popTo(int depth) {
    if (depth <= 0) {
      state = const <String>[];
      return;
    }
    if (depth >= state.length) return;
    state = state.sublist(0, depth);
  }

  void reset() => state = const <String>[];
}

final NotifierProvider<LocalFolderBreadcrumbController, List<String>>
localFolderBreadcrumbProvider =
    NotifierProvider<LocalFolderBreadcrumbController, List<String>>(
      LocalFolderBreadcrumbController.new,
    );

/// 构建完整的本地书库文件夹树（经由 [LocalFolderTreeRepository]，编目/挂载/进度变更自动刷新）。
final localFolderTreeProvider = FutureProvider.autoDispose
    .family<LocalFolderNode, String>((
      Ref ref,
      String importedGroupLabel,
    ) async {
      final repo = ref.watch(localFolderTreeRepositoryProvider);
      final sub = repo.watchChanges().listen((_) => ref.invalidateSelf());
      ref.onDispose(sub.cancel);
      return repo.buildTree(importedGroupLabel);
    });
