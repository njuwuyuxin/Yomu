import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/update/app_update_failure.dart';
import 'package:yomu/src/data/update/app_update_repository.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  const validSha256 =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const wrongSha256 =
      'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

  late HttpServer server;
  late Directory tempDir;
  late _FakeUpdaterPlatform platform;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    tempDir = await Directory.systemTemp.createTemp('yomu_update_repo_test_');
    platform = _FakeUpdaterPlatform(computedSha256: validSha256);
  });

  tearDown(() async {
    await server.close(force: true);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Uri serverUri(String path) =>
      Uri.parse('http://${server.address.address}:${server.port}$path');

  test(
    'stable channel fetches update-manifest.json across redirects',
    () async {
      server.listen((HttpRequest request) async {
        if (request.uri.path == '/latest/update-manifest.json') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            '/download/v0.3.0/update-manifest.json',
          );
          await request.response.close();
          return;
        }
        if (request.uri.path == '/download/v0.3.0/update-manifest.json') {
          request.response
            ..statusCode = HttpStatus.ok
            ..write(
              jsonEncode(<String, Object?>{
                'version': '0.3.0',
                'tag': 'v0.3.0',
                'prerelease': false,
                'notes': '- Improved reader',
                'releaseUrl':
                    'https://github.com/njuwuyuxin/Yomu/releases/tag/v0.3.0',
                'android': <String, Object?>{
                  'arm64-v8a': <String, Object?>{
                    'url': serverUri('/apk/arm64.apk').toString(),
                    'sha256': validSha256,
                    'size': 1024,
                  },
                },
              }),
            );
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final repo = GitHubAppUpdateRepository(
        platform: platform,
        tempDirProvider: () async => tempDir,
        stableManifestUriOverride: serverUri('/latest/update-manifest.json'),
      );

      final result = await repo.fetchLatestRelease(
        channel: UpdateChannel.stable,
      );
      expect(result.release, isNotNull);
      expect(result.release!.version, '0.3.0');
      expect(result.release!.isPrerelease, isFalse);
      expect(result.release!.androidAssets['arm64-v8a']?.sha256, validSha256);
    },
  );

  test('prerelease channel supports ETag 304, rate-limit, and manifest lookup', () async {
    var mode = 'ok';
    server.listen((HttpRequest request) async {
      if (request.uri.path == '/api/releases') {
        if (mode == 'rate_limited') {
          request.response.statusCode = HttpStatus.forbidden;
          request.response.headers.set('x-ratelimit-remaining', '0');
          await request.response.close();
          return;
        }
        if (request.headers.value('if-none-match') == '"etag-1"') {
          request.response.statusCode = HttpStatus.notModified;
          await request.response.close();
          return;
        }
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.set(HttpHeaders.etagHeader, '"etag-1"')
          ..write(
            jsonEncode(<Object?>[
              <String, Object?>{
                'draft': false,
                'prerelease': true,
                'tag_name': 'v0.4.0-rc.1',
                'assets': <Object?>[
                  <String, Object?>{
                    'name': 'update-manifest.json',
                    'browser_download_url': serverUri(
                      '/rc/update-manifest.json',
                    ).toString(),
                  },
                ],
              },
              <String, Object?>{
                'draft': false,
                'prerelease': false,
                'tag_name': 'v0.3.0',
                'assets': <Object?>[],
              },
            ]),
          );
        await request.response.close();
        return;
      }
      if (request.uri.path == '/rc/update-manifest.json') {
        request.response
          ..statusCode = HttpStatus.ok
          ..write(
            jsonEncode(<String, Object?>{
              'version': '0.4.0-rc.1',
              'tag': 'v0.4.0-rc.1',
              'prerelease': true,
              'notes': '- RC build',
              'releaseUrl':
                  'https://github.com/njuwuyuxin/Yomu/releases/tag/v0.4.0-rc.1',
              'android': <String, Object?>{
                'universal': <String, Object?>{
                  'url': serverUri('/apk/rc.apk').toString(),
                  'sha256': validSha256,
                  'size': 2048,
                },
              },
            }),
          );
        await request.response.close();
        return;
      }
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    });

    final repo = GitHubAppUpdateRepository(
      platform: platform,
      tempDirProvider: () async => tempDir,
      releasesApiUriOverride: serverUri('/api/releases'),
    );

    final first = await repo.fetchLatestRelease(
      channel: UpdateChannel.prerelease,
    );
    expect(first.release?.version, '0.4.0-rc.1');
    expect(first.release?.isPrerelease, isTrue);
    expect(first.etag, '"etag-1"');

    final cached = await repo.fetchLatestRelease(
      channel: UpdateChannel.prerelease,
      etag: '"etag-1"',
    );
    expect(cached.notModified, isTrue);

    mode = 'rate_limited';
    await expectLater(
      repo.fetchLatestRelease(channel: UpdateChannel.prerelease),
      throwsA(
        isA<AppUpdateFailure>().having(
          (AppUpdateFailure f) => f.kind,
          'kind',
          AppUpdateFailureKind.rateLimited,
        ),
      ),
    );
  });

  test(
    'downloads APK, verifies SHA-256, rejects mismatch, and cleans up',
    () async {
      final payload = List<int>.filled(4096, 42);
      server.listen((HttpRequest request) async {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentLength = payload.length
          ..add(payload);
        await request.response.close();
      });

      final repo = GitHubAppUpdateRepository(
        platform: platform,
        tempDirProvider: () async => tempDir,
      );
      final asset = UpdateApkAsset(
        abi: 'arm64-v8a',
        url: serverUri('/app.apk').toString(),
        sha256: validSha256,
        sizeBytes: payload.length,
      );

      var lastReceived = 0;
      var verifiedCalled = false;
      final path = await repo.downloadAndVerifyApk(
        asset,
        onProgress: (int received, int total) => lastReceived = received,
        isCancelled: () => false,
        onVerifying: () => verifiedCalled = true,
      );
      expect(lastReceived, payload.length);
      expect(verifiedCalled, isTrue);
      expect(File(path).existsSync(), isTrue);

      // Checksum mismatch deletes temp file and throws checksumMismatch.
      platform.computedSha256 = wrongSha256;
      await expectLater(
        repo.downloadAndVerifyApk(
          asset,
          onProgress: (int _, int _) {},
          isCancelled: () => false,
        ),
        throwsA(
          isA<AppUpdateFailure>().having(
            (AppUpdateFailure f) => f.kind,
            'kind',
            AppUpdateFailureKind.checksumMismatch,
          ),
        ),
      );
      expect(File('$path.part').existsSync(), isFalse);

      // cleanupOldApks deletes cached APK files.
      await repo.cleanupOldApks();
      expect(File(path).existsSync(), isFalse);
    },
  );

  test('serializes concurrent downloads with unique part files and protects active/recent APKs during cleanup', () async {
    final payload = List<int>.filled(4096, 7);
    final firstRequestStarted = Completer<void>();
    final releaseFirstRequest = Completer<void>();
    var requestCount = 0;

    server.listen((HttpRequest request) async {
      final idx = ++requestCount;
      if (idx == 1) {
        firstRequestStarted.complete();
        await releaseFirstRequest.future;
      }
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentLength = payload.length
        ..add(payload);
      await request.response.close();
    });

    var now = DateTime.now();
    final repo = GitHubAppUpdateRepository(
      platform: platform,
      tempDirProvider: () async => tempDir,
      clock: () => now,
    );
    final asset = UpdateApkAsset(
      abi: 'arm64-v8a',
      url: serverUri('/app.apk').toString(),
      sha256: validSha256,
      sizeBytes: payload.length,
    );

    final dl1 = repo.downloadAndVerifyApk(
      asset,
      onProgress: (int _, int _) {},
      isCancelled: () => false,
    );
    final dl2 = repo.downloadAndVerifyApk(
      asset,
      onProgress: (int _, int _) {},
      isCancelled: () => false,
    );

    await firstRequestStarted.future;
    // 并发下载期间调用 cleanupOldApks 不得破坏正在写入的临时文件。
    await repo.cleanupOldApks();
    expect(requestCount, 1);

    releaseFirstRequest.complete();
    final results = await Future.wait<String>(<Future<String>>[dl1, dl2]);
    expect(results[0], results[1]);
    expect(requestCount, 2);
    expect(File(results.first).existsSync(), isTrue);

    // 刚下载完（可能正由系统 PackageInstaller 读取）在 minFileAge 保护期内不得被自动清理删除。
    await repo.cleanupOldApks(minFileAge: const Duration(minutes: 15));
    expect(File(results.first).existsSync(), isTrue);

    // 超过保护期后正常清理。
    now = now.add(const Duration(minutes: 20));
    await repo.cleanupOldApks(minFileAge: const Duration(minutes: 15));
    expect(File(results.first).existsSync(), isFalse);
  });
}

class _FakeUpdaterPlatform implements AppUpdaterPlatform {
  _FakeUpdaterPlatform({required this.computedSha256});

  String? computedSha256;

  @override
  Future<bool> canInstallApk() async => true;

  @override
  Future<String?> computeFileSha256(String filePath) async => computedSha256;

  @override
  Future<List<String>> getSupportedAbis() async => const <String>['arm64-v8a'];

  @override
  Future<ApkInstallResult> installApk(String filePath) async =>
      const ApkInstallLaunched();

  @override
  Future<bool> openExternalUrl(String url) async => true;
}
