import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/local/external_scan_planner.dart';
import 'package:yomu/src/data/local/external_scan_run.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  group('ExternalScanPlanner 纯差量规划', () {
    test('压缩包按自然排序归类，未变更跳过，0 页加密本地书复扫重试，ETag 变化触发重索引', () {
      const entries = <ExternalTreeEntry>[
        ExternalTreeEntry(
          relativePath: 'Manga/Vol 10.cbz',
          name: 'Vol 10.cbz',
          uri: '/root/Manga/Vol 10.cbz',
          isDirectory: false,
          sizeBytes: 2000,
          lastModifiedMs: 100,
          etag: 'e10',
        ),
        ExternalTreeEntry(
          relativePath: 'Manga/Vol 2.cbz',
          name: 'Vol 2.cbz',
          uri: '/root/Manga/Vol 2.cbz',
          isDirectory: false,
          sizeBytes: 1000,
          lastModifiedMs: 100,
          etag: 'e2',
        ),
        ExternalTreeEntry(
          relativePath: 'Manga/Locked.cbz',
          name: 'Locked.cbz',
          uri: '/root/Manga/Locked.cbz',
          isDirectory: false,
          sizeBytes: 500,
          lastModifiedMs: 100,
        ),
        ExternalTreeEntry(
          relativePath: 'RawFolder/01.jpg',
          name: '01.jpg',
          uri: '/root/RawFolder/01.jpg',
          isDirectory: false,
          sizeBytes: 300,
          lastModifiedMs: 50,
        ),
        ExternalTreeEntry(
          relativePath: 'RawFolder/02.jpg',
          name: '02.jpg',
          uri: '/root/RawFolder/02.jpg',
          isDirectory: false,
          sizeBytes: 300,
          lastModifiedMs: 50,
        ),
      ];

      const existing = <ExternalBookFingerprint>[
        ExternalBookFingerprint(
          id: 'local:b2',
          seriesId: 'local:s1',
          relativePath: '/root/Manga/Vol 2.cbz',
          sourceRelativePath: 'Manga/Vol 2.cbz',
          sizeBytes: 1000,
          pagesCount: 20,
          sourceModifiedMs: 100,
          sourceEtag: 'e2',
        ),
        ExternalBookFingerprint(
          id: 'local:b10',
          seriesId: 'local:s1',
          relativePath: '/root/Manga/Vol 10.cbz',
          sourceRelativePath: 'Manga/Vol 10.cbz',
          sizeBytes: 2000,
          pagesCount: 20,
          sourceModifiedMs: 100,
          sourceEtag: 'old_etag',
        ),
        ExternalBookFingerprint(
          id: 'local:blocked',
          seriesId: 'local:s1',
          relativePath: '/root/Manga/Locked.cbz',
          sourceRelativePath: 'Manga/Locked.cbz',
          sizeBytes: 500,
          pagesCount: 0,
          sourceModifiedMs: 100,
        ),
      ];

      final plan = planExternalRootScan(
        entries: entries,
        existingBooks: existing,
        isRemoteRoot: false,
      );

      expect(
        plan.archives.map((PlannedArchiveCandidate c) => c.entry.name),
        <String>['Locked.cbz', 'Vol 2.cbz', 'Vol 10.cbz'],
      );
      // 0 页加密本地书即使 size/mtime 一致也要重试解锁
      expect(plan.archives[0].unchanged, isFalse);
      // Vol 2 完全未变更，跳过
      expect(plan.archives[1].unchanged, isTrue);
      // Vol 10 ETag 变化，需要重索引
      expect(plan.archives[2].unchanged, isFalse);
      // 散图目录被单独收集到 folders
      expect(plan.folders, hasLength(1));
      expect(plan.folders.single.folder.dirRelPath, 'RawFolder');
      expect(plan.totalCandidates, 4);
      expect(
        plan.seenRelPaths,
        containsAll(<String>[
          'Manga/Locked.cbz',
          'Manga/Vol 2.cbz',
          'Manga/Vol 10.cbz',
          'RawFolder',
        ]),
      );
    });
  });

  group('ExternalScanRun 统一会话进度累加', () {
    test('归档阶段与散图目录阶段共享同一累加器，进度单调递增不回退归零', () {
      const root = MountedExternalRoot(
        id: 'root_1',
        displayName: 'Local',
        uriOrBookmark: '/comics',
        kind: ExternalRootKind.localDirectory,
      );
      final progressTicks = <int>[];
      final run = ExternalScanRun(
        root: root,
        totalCandidates: 3,
        onProgress: (ExternalScanProgress p) => progressTicks.add(p.scanned),
      );

      run.reportStart('Vol 1.cbz');
      // 模拟压缩包阶段处理 2 本
      run.recordAdded(
        dirKey: 'A',
        seriesId: 'local:s1',
        name: 'Vol 1.cbz',
        relativePath: 'A/Vol 1.cbz',
      );
      run.advanceProgress('Vol 1.cbz');
      run.recordSkipped(
        dirKey: 'A',
        seriesId: 'local:s1',
        name: 'Vol 2.cbz',
        relativePath: 'A/Vol 2.cbz',
      );
      run.advanceProgress('Vol 2.cbz');
      // 模拟散图目录阶段继续处理第 3 本（旧实现此处会重置为 1）
      run.recordUpdated(
        dirKey: 'B',
        seriesId: 'local:s2',
        name: 'RawFolder',
        relativePath: 'B/RawFolder',
      );
      run.advanceProgress('RawFolder');
      run.reportComplete(cancelled: false);

      expect(progressTicks, <int>[0, 1, 2, 3, 3]);
      final summary = run.buildSummary(
        cancelled: false,
        incomplete: false,
        unreadableDirs: 0,
      );
      expect(summary.added, 1);
      expect(summary.skipped, 1);
      expect(summary.updated, 1);
      expect(run.dirToSeriesIds['A'], const <String>{'local:s1'});
      expect(run.dirToSeriesIds['B'], const <String>{'local:s2'});
    });
  });
}
