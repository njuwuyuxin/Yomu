import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/logging/log_entry.dart';
import 'package:yomu/src/data/logging/rolling_file_log_sink.dart';

void main() {
  group('RollingFileLogSink', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('yomu_log_sink_test_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    AppLogEntry makeEntry(int index, {String? message}) => AppLogEntry(
      timestamp: DateTime.utc(2026, 12, 1, 10, 0, index % 60),
      level: index.isEven ? AppLogLevel.info : AppLogLevel.error,
      tag: 'Test',
      message: message ?? 'entry-$index-${'x' * 40}',
    );

    test('按上限滚动切分文件并按时间从旧到新合并读取', () async {
      final sink = RollingFileLogSink(
        directoryProvider: () async => tempDir,
        maxFileBytes: 180,
        maxFileCount: 3,
        maxMemoryEntries: 50,
      );

      for (var i = 0; i < 12; i++) {
        sink.append(makeEntry(i));
      }
      await sink.flush();

      final files =
          tempDir
              .listSync()
              .whereType<File>()
              .map((File f) => f.uri.pathSegments.last)
              .toList()
            ..sort();
      expect(files.length, lessThanOrEqualTo(3));
      expect(files, contains('yomu.log'));

      final summary = await sink.inspectStorage();
      expect(summary.fileCount, files.length);
      expect(summary.totalBytes, greaterThan(0));
      expect(summary.recentEntryCount, 12);

      final combined = await sink.readCombinedLogs();
      expect(combined, contains('entry-11-'));
      // 最早被滚动覆盖的条目不再留在磁盘上。
      expect(combined, isNot(contains('entry-0-')));
      // 确保旧日志在前面，最新日志在末尾。
      final idx9 = combined.indexOf('entry-9-');
      final idx11 = combined.indexOf('entry-11-');
      expect(idx9, greaterThanOrEqualTo(0));
      expect(idx11, greaterThan(idx9));
    });

    test('落盘自动脱敏并在超限时截断保留尾部日志', () async {
      final sink = RollingFileLogSink(
        directoryProvider: () async => tempDir,
        maxFileBytes: 4096,
        maxFileCount: 2,
      );

      for (var i = 0; i < 10; i++) {
        sink.append(
          makeEntry(
            i,
            message: 'req $i to https://secret.nas.local:8443/book/$i',
          ),
        );
      }
      await sink.flush();

      final truncated = await sink.readCombinedLogs(maxBytes: 260);
      expect(truncated, startsWith('... [earlier logs truncated] ...'));
      expect(truncated, contains('/book/9'));
      expect(truncated, isNot(contains('secret.nas.local')));
    });

    test('clear 删除全部滚动文件并清空内存缓冲', () async {
      final sink = RollingFileLogSink(
        directoryProvider: () async => tempDir,
        maxFileBytes: 120,
        maxFileCount: 3,
      );

      for (var i = 0; i < 6; i++) {
        sink.append(makeEntry(i));
      }
      await sink.flush();
      expect((await sink.inspectStorage()).isEmpty, isFalse);

      await sink.clear();
      final after = await sink.inspectStorage();
      expect(after.isEmpty, isTrue);
      expect(after.fileCount, 0);
      expect(after.totalBytes, 0);
      expect(sink.recentEntries, isEmpty);
      expect(tempDir.listSync(), isEmpty);
    });

    test('纯内存模式或目录初始化失败时仍可用内存环形缓冲读写', () async {
      final memoryOnly = RollingFileLogSink(maxMemoryEntries: 3);
      for (var i = 0; i < 5; i++) {
        memoryOnly.append(makeEntry(i));
      }

      expect(memoryOnly.recentEntries.length, 3);
      expect(memoryOnly.recentEntries.first.message, contains('entry-2-'));
      final text = await memoryOnly.readCombinedLogs();
      expect(text, contains('entry-4-'));
      expect(text, isNot(contains('entry-1-')));

      final failingDir = RollingFileLogSink(
        directoryProvider: () async =>
            throw const FileSystemException('denied'),
      );
      failingDir.append(makeEntry(7));
      await failingDir.flush();
      expect(await failingDir.readCombinedLogs(), contains('entry-7-'));
    });

    test('落盘前实时应用 extraSecrets，主机名与挂载名绝不明文写入磁盘日志文件', () async {
      final sink = RollingFileLogSink(
        directoryProvider: () async => tempDir,
        maxFileBytes: 4096,
        maxFileCount: 2,
      )..setExtraSecrets(const <String>['nas.myhome.lan', '客厅群晖漫画']);

      sink.append(
        makeEntry(
          1,
          message: 'Failed host lookup nas.myhome.lan while scanning 客厅群晖漫画',
        ),
      );
      await sink.flush();

      final rawDisk = File('${tempDir.path}/yomu.log').readAsStringSync();
      expect(rawDisk, isNot(contains('nas.myhome.lan')));
      expect(rawDisk, isNot(contains('客厅群晖漫画')));
      expect(rawDisk, contains('<redacted-host>'));
      expect(
        sink.recentEntries.single.message,
        isNot(contains('nas.myhome.lan')),
      );
      expect(sink.recentEntries.single.message, isNot(contains('客厅群晖漫画')));
    });
  });
}
