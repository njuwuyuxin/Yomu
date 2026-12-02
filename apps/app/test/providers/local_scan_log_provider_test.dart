import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/external_scan_summary.dart';
import 'package:yomu/src/providers/local_scan_log_provider.dart';
import 'package:yomu_platform/yomu_platform.dart';

ExternalScanEvent _event(
  ExternalScanEventKind kind, {
  String name = 'Vol.1.cbz',
  String rootName = 'Comics',
  ImportFailureReason? reason,
}) => ExternalScanEvent(
  rootId: 'root_1',
  rootName: rootName,
  name: name,
  relativePath: 'Series/$name',
  kind: kind,
  reason: reason,
);

void main() {
  test('begin 重置上一次明细，append 累加计数与根名', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final log = container.read(localScanLogProvider.notifier);

    log.begin(rootName: 'Comics');
    log.append(_event(ExternalScanEventKind.added));
    log.append(_event(ExternalScanEventKind.updated, name: 'Vol.2.cbz'));
    log.append(
      _event(
        ExternalScanEventKind.failed,
        name: 'Bad.cbz',
        reason: ImportFailureReason.corrupted,
      ),
    );

    final state = container.read(localScanLogProvider);
    expect(state.status, LocalScanLogStatus.running);
    expect(state.added, 1);
    expect(state.updated, 1);
    expect(state.failed, 1);
    expect(state.entries, hasLength(3));
    expect(state.failures.single.name, 'Bad.cbz');
    expect(state.failures.single.reason, ImportFailureReason.corrupted);

    log.begin(rootName: 'Other');
    final reset = container.read(localScanLogProvider);
    expect(reset.status, LocalScanLogStatus.running);
    expect(reset.entries, isEmpty);
    expect(reset.failed, 0);
    expect(reset.roots, <String>['Other']);
  });

  test('日志最多保留 500 条，更早的计入 omittedEntries，但计数仍准确', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final log = container.read(localScanLogProvider.notifier);

    log.begin();
    for (var i = 0; i < maxScanLogEntries + 25; i++) {
      log.append(_event(ExternalScanEventKind.added, name: 'Book $i.cbz'));
    }

    final state = container.read(localScanLogProvider);
    expect(state.entries, hasLength(maxScanLogEntries));
    expect(state.omittedEntries, 25);
    expect(state.added, maxScanLogEntries + 25);
    expect(state.entries.first.name, 'Book 25.cbz');
    expect(state.entries.last.name, 'Book ${maxScanLogEntries + 24}.cbz');
  });

  test('失败明细单独保留，不受普通日志 500 条上限挤掉', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final log = container.read(localScanLogProvider.notifier);

    log.begin();
    for (var i = 0; i < 10; i++) {
      log.append(
        _event(
          ExternalScanEventKind.failed,
          name: 'Bad $i.cbz',
          reason: ImportFailureReason.corrupted,
        ),
      );
    }
    for (var i = 0; i < maxScanLogEntries; i++) {
      log.append(_event(ExternalScanEventKind.skipped, name: 'Book $i.cbz'));
    }

    final state = container.read(localScanLogProvider);
    expect(state.entries, hasLength(maxScanLogEntries));
    expect(state.failures, hasLength(10));
    expect(state.failures.first.name, 'Bad 0.cbz');
    expect(state.failed, 10);
  });

  test('进入多个根时根名去重，progress/complete 更新状态', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final log = container.read(localScanLogProvider.notifier);

    log.begin(rootName: 'A');
    log.enterRoot('B');
    log.enterRoot('A');
    log.progress(scanned: 2, total: 8);
    log.complete(
      const ExternalScanSummary(added: 1, failed: 1, incomplete: true),
    );

    final state = container.read(localScanLogProvider);
    expect(state.roots, <String>['A', 'B']);
    expect(state.currentRootName, 'A');
    expect(state.scanned, 8);
    expect(state.total, 8);
    expect(state.status, LocalScanLogStatus.completed);
    expect(state.incomplete, isTrue);
  });

  test('用户取消时状态为 cancelled，并保留已处理进度', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final log = container.read(localScanLogProvider.notifier);

    log.begin(rootName: 'Comics');
    log.progress(scanned: 3, total: 10);
    log.complete(const ExternalScanSummary(cancelled: true));

    final state = container.read(localScanLogProvider);
    expect(state.status, LocalScanLogStatus.cancelled);
    expect(state.scanned, 3);
    expect(state.total, 10);
  });

  test('根级失败写入失败明细并映射为可读原因', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final log = container.read(localScanLogProvider.notifier);

    log.begin(rootName: 'Remote');
    log.recordRootFailure(
      rootId: 'root_remote',
      rootName: 'Remote',
      error: const ExternalRootException(
        ExternalRootErrorKind.permissionRevoked,
        'permission revoked',
      ),
    );
    log.fail(errorKind: ExternalRootErrorKind.permissionRevoked);

    final state = container.read(localScanLogProvider);
    expect(state.status, LocalScanLogStatus.failed);
    expect(state.errorKind, ExternalRootErrorKind.permissionRevoked);
    expect(state.failed, 1);
    expect(state.failures.single.name, 'Remote');
    expect(state.failures.single.reason, ImportFailureReason.permissionDenied);
  });
}
