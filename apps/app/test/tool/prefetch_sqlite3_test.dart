import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';

import '../../../../tool/prefetch_sqlite3.dart';

void main() {
  group('prefetch_sqlite3', () {
    test('sha256Hex matches standard NIST vectors and package:crypto', () {
      expect(
        sha256Hex(const <int>[]),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        sha256Hex(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );

      final multiBlock = List<int>.generate(4099, (i) => (i * 31 + 7) & 0xff);
      expect(
        sha256Hex(multiBlock),
        crypto.sha256.convert(multiBlock).toString(),
      );
    });

    test('parseSqliteAssetHashes extracts releaseTag and sha256 entries', () {
      const sample = '''
const String? releaseTag = 'sqlite3-3.9.1';
const Map<String, String> assetNameToSha256Hash = {
  'libsqlite3.x64.linux.so': '0a65852703763619a7a34633b4959b3b86c4103804a4dfe4e8b27b5de1c0647b',
  'sqlite3.x64.windows.dll': '643956b011d5c705c6eae79d93085f5b206e4bfecf5d57a05aea3e2242612028',
};
''';
      final manifest = parseSqliteAssetHashes(sample);
      expect(manifest.releaseTag, 'sqlite3-3.9.1');
      expect(
        manifest.hashes['libsqlite3.x64.linux.so'],
        '0a65852703763619a7a34633b4959b3b86c4103804a4dfe4e8b27b5de1c0647b',
      );
      expect(
        manifest.hashes['sqlite3.x64.windows.dll'],
        '643956b011d5c705c6eae79d93085f5b206e4bfecf5d57a05aea3e2242612028',
      );
    });

    test('resolveSqliteTargets expands android group and deduplicates', () {
      final targets = resolveSqliteTargets(const <String>[
        'android',
        'android-arm64',
        'linux-x64',
      ]);
      expect(targets.map((t) => t.sourceFilename), const <String>[
        'libsqlite3.arm.android.so',
        'libsqlite3.arm64.android.so',
        'libsqlite3.x64.android.so',
        'libsqlite3.x64.linux.so',
      ]);
      expect(() => resolveSqliteTargets(const <String>[]), throwsArgumentError);
      expect(
        () => resolveSqliteTargets(const <String>['unknown-os']),
        throwsArgumentError,
      );
    });

    test(
      'downloadSqliteAssetWithRetry falls back to GitHub API after 618 error',
      () async {
        final payload = Uint8List.fromList(utf8.encode('sqlite3-binary-ok'));
        final expectedHash = sha256Hex(payload);
        var directCalls = 0;
        var apiCalls = 0;
        final delays = <Duration>[];

        final bytes = await downloadSqliteAssetWithRetry(
          sourceFilename: 'libsqlite3.x64.linux.so',
          expectedHash: expectedHash,
          fetchDirect: () async {
            directCalls++;
            throw const HttpException('HTTP 618 jwt:expired');
          },
          fetchViaApi: () async {
            apiCalls++;
            return payload;
          },
          sleep: (d) async => delays.add(d),
          log: (_) {},
        );

        expect(bytes, payload);
        expect(directCalls, 1);
        expect(apiCalls, 1);
        expect(delays, const <Duration>[Duration(seconds: 1)]);
      },
    );

    test('downloadSqliteAssetWithRetry retries on SHA-256 mismatch', () async {
      final goodPayload = Uint8List.fromList(utf8.encode('valid-sqlite3'));
      final badPayload = Uint8List.fromList(utf8.encode('corrupted'));
      final expectedHash = sha256Hex(goodPayload);
      var calls = 0;

      final bytes = await downloadSqliteAssetWithRetry(
        sourceFilename: 'libsqlite3.arm64.android.so',
        expectedHash: expectedHash,
        fetchDirect: () async {
          calls++;
          return calls == 1 ? badPayload : goodPayload;
        },
        sleep: (_) async {},
        log: (_) {},
      );

      expect(bytes, goodPayload);
      expect(calls, 2);
    });
  });
}
