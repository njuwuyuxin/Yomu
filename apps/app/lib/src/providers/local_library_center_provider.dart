import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/mounted_root_summary.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/providers/progress_providers.dart';

export 'package:yomu/src/data/local/external_directory_scanner.dart';
export 'package:yomu/src/data/local/external_roots_dao.dart';
export 'package:yomu/src/data/local/mounted_root_summary.dart';
export 'package:yomu/src/providers/external_roots_providers.dart';
export 'package:yomu/src/providers/local_library_scan_controller.dart';
export 'package:yomu/src/providers/local_library_scan_state.dart';

MountedRootSummary _summaryFromRow(LocalMountedRootsRow row) {
  final external = mountedRootFromRow(row);
  return MountedRootSummary(
    id: row.id,
    displayName: row.displayName,
    uriOrBookmark: row.uriOrBookmark,
    kind: external.kind,
    enabled: row.enabled,
    hasNomedia: row.hasNomedia,
    booksCount: row.booksCount,
    createdAt: row.createdAt,
    configJson: row.configJson,
  );
}

/// 已挂载外部漫画目录的实时流（对外仅暴露纯视图模型 [MountedRootSummary]，屏蔽 Drift 行类型）。
///
/// 同一外部目录（协议 + URI/路径）只展示一次：历史遗留的重复挂载行在这里收敛，
/// 否则管理页会把同一个目录显示成两行（其中一行卸载后仍以幽灵行残留）。
final StreamProvider<List<MountedRootSummary>> mountedRootsProvider =
    StreamProvider<List<MountedRootSummary>>((Ref ref) async* {
      final db = ref.watch(progressDatabaseProvider);
      Future<List<MountedRootSummary>> readRoots() async =>
          dedupeMountedRoots((await db.allMountedRoots()).map(_summaryFromRow));

      yield await readRoots();
      await for (final _ in db.mountedRootsUpdates()) {
        yield await readRoots();
      }
    });
