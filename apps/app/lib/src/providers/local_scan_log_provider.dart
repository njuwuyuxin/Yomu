import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/local/external_scan_log.dart';
import 'package:yomu/src/data/local/external_scan_summary.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu/src/providers/local_scan_log_state.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/local/external_scan_log.dart';
export 'package:yomu/src/data/local/local_comic_importer_models.dart'
    show ImportFailureReason;
export 'package:yomu/src/providers/local_scan_log_state.dart';

/// 最近一次外部目录扫描的实时明细。
///
/// 扫描器在逐条处理文件时调用 [LocalScanLogController.append]，详情页直接
/// `watch` 本 provider，因此扫描进行中打开页面也能持续看到新记录。
class LocalScanLogController extends Notifier<LocalScanLogState> {
  @override
  LocalScanLogState build() => const LocalScanLogState();

  /// 开始一次新的扫描（清空上一次的明细）。
  void begin({String rootName = ''}) {
    state = LocalScanLogState(
      status: LocalScanLogStatus.running,
      currentRootName: rootName,
      roots: rootName.isEmpty ? const <String>[] : <String>[rootName],
    );
  }

  /// 进入下一个挂载根（扫描全部目录时逐个切换）。
  void enterRoot(String rootName) {
    if (rootName.isEmpty) return;
    final roots = state.roots.contains(rootName)
        ? state.roots
        : <String>[...state.roots, rootName];
    state = state.copyWith(currentRootName: rootName, roots: roots);
  }

  /// 扫描器进度回调（只在横幅与详情页展示，不产生日志行）。
  void progress({required int scanned, required int total}) {
    state = state.copyWith(scanned: scanned, total: total);
  }

  /// 追加一条条目明细。
  void append(ExternalScanEvent event) {
    final entries = <ExternalScanEvent>[...state.entries, event];
    var omitted = state.omittedEntries;
    if (entries.length > maxScanLogEntries) {
      final drop = entries.length - maxScanLogEntries;
      entries.removeRange(0, drop);
      omitted += drop;
    }

    var failures = state.failures;
    var failed = state.failed;
    if (event.kind == ExternalScanEventKind.failed) {
      failed++;
      if (failures.length < maxScanLogFailures) {
        failures = <ExternalScanEvent>[...failures, event];
      }
    }

    final roots = event.rootName.isEmpty || state.roots.contains(event.rootName)
        ? state.roots
        : <String>[...state.roots, event.rootName];

    state = state.copyWith(
      entries: entries,
      failures: failures,
      failed: failed,
      added: state.added + (event.kind == ExternalScanEventKind.added ? 1 : 0),
      updated:
          state.updated + (event.kind == ExternalScanEventKind.updated ? 1 : 0),
      skipped:
          state.skipped + (event.kind == ExternalScanEventKind.skipped ? 1 : 0),
      removed:
          state.removed + (event.kind == ExternalScanEventKind.removed ? 1 : 0),
      omittedEntries: omitted,
      currentRootName: event.rootName.isEmpty
          ? state.currentRootName
          : event.rootName,
      roots: roots,
    );
  }

  /// 记录一个挂载根整体无法访问（例如远程断网 / 授权被回收）。
  ///
  /// 根级失败也要在明细里留一行，否则扫描全部目录时用户只看到「失败 0」
  /// 却不知道为什么整个目录没进来。
  void recordRootFailure({
    required String rootId,
    required String rootName,
    required Object error,
  }) {
    append(
      ExternalScanEvent(
        rootId: rootId,
        rootName: rootName,
        name: rootName,
        relativePath: '',
        kind: ExternalScanEventKind.failed,
        reason: reasonForScanFailure(error),
      ),
    );
  }

  /// 扫描正常结束（含"完成但有失败"与用户取消）。
  void complete(ExternalScanSummary summary) {
    state = state.copyWith(
      status: summary.cancelled
          ? LocalScanLogStatus.cancelled
          : LocalScanLogStatus.completed,
      scanned: summary.cancelled
          ? state.scanned
          : (state.total > 0 ? state.total : state.scanned),
      incomplete: summary.incomplete,
      clearErrorKind: true,
    );
  }

  /// 扫描意外中断（无法归类到具体文件 / 根）。
  void fail({ExternalRootErrorKind? errorKind}) {
    state = state.copyWith(
      status: LocalScanLogStatus.failed,
      errorKind: errorKind,
    );
  }
}

final NotifierProvider<LocalScanLogController, LocalScanLogState>
localScanLogProvider =
    NotifierProvider<LocalScanLogController, LocalScanLogState>(
      LocalScanLogController.new,
    );
