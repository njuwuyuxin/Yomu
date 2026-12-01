import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/mounted_root_summary.dart';
import 'package:yomu_platform/yomu_platform.dart';

MountedRootSummary _root({
  required String id,
  required String uri,
  ExternalRootKind kind = ExternalRootKind.androidSaf,
  int booksCount = 0,
  DateTime? createdAt,
}) => MountedRootSummary(
  id: id,
  displayName: 'SD Manga',
  uriOrBookmark: uri,
  kind: kind,
  enabled: true,
  hasNomedia: true,
  booksCount: booksCount,
  createdAt: createdAt ?? DateTime.utc(2026, 12, 1),
);

void main() {
  group('已挂载外部目录按「协议 + 外部引用」去重', () {
    test('同一 URI 的重复挂载行只保留最早一条，其余丢弃', () {
      final unique = dedupeMountedRoots(<MountedRootSummary>[
        _root(
          id: 'root_first',
          uri: 'content://tree/comics',
          booksCount: 3,
          createdAt: DateTime.utc(2026, 11, 20),
        ),
        _root(
          id: 'root_duplicate',
          uri: 'content://tree/comics',
          booksCount: 9,
          createdAt: DateTime.utc(2026, 12, 1),
        ),
      ]);

      expect(unique, hasLength(1));
      expect(unique.single.id, 'root_first');
    });

    test('不同目录、或同一 URI 但协议不同，都不算重复', () {
      final unique = dedupeMountedRoots(<MountedRootSummary>[
        _root(id: 'root_a', uri: 'content://tree/comics'),
        _root(id: 'root_b', uri: 'content://tree/other'),
        _root(
          id: 'root_c',
          uri: 'content://tree/comics',
          kind: ExternalRootKind.iosBookmark,
        ),
        _root(
          id: 'root_d',
          uri: '/sdcard/comics',
          kind: ExternalRootKind.localDirectory,
        ),
      ]);

      expect(unique.map((MountedRootSummary r) => r.id), <String>[
        'root_a',
        'root_b',
        'root_c',
        'root_d',
      ]);
    });

    test('空输入返回空列表且保持既有顺序', () {
      expect(dedupeMountedRoots(const <MountedRootSummary>[]), isEmpty);
      final unique = dedupeMountedRoots(<MountedRootSummary>[
        _root(id: 'root_z', uri: '/sdcard/z'),
        _root(id: 'root_a', uri: '/sdcard/a'),
      ]);
      expect(unique.map((MountedRootSummary r) => r.id), <String>[
        'root_z',
        'root_a',
      ]);
    });
  });
}
