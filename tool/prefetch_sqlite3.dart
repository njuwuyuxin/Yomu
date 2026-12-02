#!/usr/bin/env dart

// 预拉取 package:sqlite3 的预编译原生库到 hooks_runner 共享缓存目录，
// 带 SHA-256 校验、指数退避重试与 GitHub Releases API 回退，
// 避免 CI 上因 GitHub Releases CDN 偶发 618 jwt:expired 导致构建/测试失败。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const String _sqlite3Repo = 'simolus3/sqlite3.dart';
const String _directUrlTemplate =
    'https://github.com/$_sqlite3Repo/releases/download/\$RELEASE_TAG/\$FILENAME';

/// 单个待预拉取的 sqlite3 预编译库目标。
final class SqliteTargetAsset {
  const SqliteTargetAsset({
    required this.sourceFilename,
    required this.localFileName,
  });

  final String sourceFilename;
  final String localFileName;
}

/// 从 package:sqlite3 的 `asset_hashes.dart` 解析出的版本与哈希表。
final class SqliteAssetManifest {
  const SqliteAssetManifest({required this.releaseTag, required this.hashes});

  final String releaseTag;
  final Map<String, String> hashes;
}

const Map<String, List<SqliteTargetAsset>> _targetCatalog =
    <String, List<SqliteTargetAsset>>{
      'linux-x64': <SqliteTargetAsset>[
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.x64.linux.so',
          localFileName: 'libsqlite3.so',
        ),
      ],
      'windows-x64': <SqliteTargetAsset>[
        SqliteTargetAsset(
          sourceFilename: 'sqlite3.x64.windows.dll',
          localFileName: 'sqlite3.dll',
        ),
      ],
      'macos-arm64': <SqliteTargetAsset>[
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.arm64.macos.dylib',
          localFileName: 'libsqlite3.dylib',
        ),
      ],
      'macos-x64': <SqliteTargetAsset>[
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.x64.macos.dylib',
          localFileName: 'libsqlite3.dylib',
        ),
      ],
      'ios': <SqliteTargetAsset>[
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.arm64.ios.dylib',
          localFileName: 'libsqlite3.dylib',
        ),
      ],
      'ios-arm64': <SqliteTargetAsset>[
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.arm64.ios.dylib',
          localFileName: 'libsqlite3.dylib',
        ),
      ],
      'android-arm': <SqliteTargetAsset>[
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.arm.android.so',
          localFileName: 'libsqlite3.so',
        ),
      ],
      'android-arm64': <SqliteTargetAsset>[
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.arm64.android.so',
          localFileName: 'libsqlite3.so',
        ),
      ],
      'android-x64': <SqliteTargetAsset>[
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.x64.android.so',
          localFileName: 'libsqlite3.so',
        ),
      ],
      'android': <SqliteTargetAsset>[
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.arm.android.so',
          localFileName: 'libsqlite3.so',
        ),
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.arm64.android.so',
          localFileName: 'libsqlite3.so',
        ),
        SqliteTargetAsset(
          sourceFilename: 'libsqlite3.x64.android.so',
          localFileName: 'libsqlite3.so',
        ),
      ],
    };

/// 将命令行目标名展开并去重为待拉取的资产列表。
List<SqliteTargetAsset> resolveSqliteTargets(List<String> targetNames) {
  if (targetNames.isEmpty) {
    throw ArgumentError('请指定至少一个目标（支持：${_targetCatalog.keys.join(', ')}）');
  }
  final seen = <String>{};
  final assets = <SqliteTargetAsset>[];
  for (final raw in targetNames) {
    final key = raw.trim().toLowerCase();
    final matched = _targetCatalog[key];
    if (matched == null) {
      throw ArgumentError('未知目标：$raw（支持：${_targetCatalog.keys.join(', ')}）');
    }
    for (final asset in matched) {
      if (seen.add(asset.sourceFilename)) {
        assets.add(asset);
      }
    }
  }
  return assets;
}

/// 解析 `package:sqlite3/src/hook/asset_hashes.dart` 内容。
SqliteAssetManifest parseSqliteAssetHashes(String source) {
  final tagMatch = RegExp(r"const\s+String\??\s+releaseTag\s*=\s*'([^']+)'")
      .firstMatch(source);
  if (tagMatch == null) {
    throw const FormatException('未能从 asset_hashes.dart 解析 releaseTag');
  }
  final hashes = <String, String>{};
  final entryPattern = RegExp(r"'([^']+)'\s*:\s*'([0-9a-fA-F]{64})'");
  for (final match in entryPattern.allMatches(source)) {
    hashes[match.group(1)!] = match.group(2)!.toLowerCase();
  }
  if (hashes.isEmpty) {
    throw const FormatException('未能从 asset_hashes.dart 解析任何资产哈希');
  }
  return SqliteAssetManifest(releaseTag: tagMatch.group(1)!, hashes: hashes);
}

/// 纯 Dart 实现的 FIPS 180-4 SHA-256（避免 tool/ 脚本引入额外依赖）。
String sha256Hex(List<int> data) {
  const k = <int>[
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];
  var h0 = 0x6a09e667;
  var h1 = 0xbb67ae85;
  var h2 = 0x3c6ef372;
  var h3 = 0xa54ff53a;
  var h4 = 0x510e527f;
  var h5 = 0x9b05688c;
  var h6 = 0x1f83d9ab;
  var h7 = 0x5be0cd19;

  final byteLen = data.length;
  final totalLen = ((byteLen + 9 + 63) ~/ 64) * 64;
  final padded = Uint8List(totalLen);
  padded.setRange(0, byteLen, data);
  padded[byteLen] = 0x80;
  final bitLen = byteLen * 8;
  final bd = ByteData.sublistView(padded);
  bd.setUint32(totalLen - 8, bitLen ~/ 0x100000000);
  bd.setUint32(totalLen - 4, bitLen & 0xffffffff);

  final w = Uint32List(64);
  int rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xffffffff;

  for (var offset = 0; offset < totalLen; offset += 64) {
    for (var i = 0; i < 16; i++) {
      w[i] = bd.getUint32(offset + i * 4);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }

    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    var f = h5;
    var g = h6;
    var h = h7;

    for (var i = 0; i < 64; i++) {
      final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final temp1 = (h + s1 + ch + k[i] + w[i]) & 0xffffffff;
      final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xffffffff;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }

    h0 = (h0 + a) & 0xffffffff;
    h1 = (h1 + b) & 0xffffffff;
    h2 = (h2 + c) & 0xffffffff;
    h3 = (h3 + d) & 0xffffffff;
    h4 = (h4 + e) & 0xffffffff;
    h5 = (h5 + f) & 0xffffffff;
    h6 = (h6 + g) & 0xffffffff;
    h7 = (h7 + h) & 0xffffffff;
  }

  final words = <int>[h0, h1, h2, h3, h4, h5, h6, h7];
  return words.map((word) => word.toRadixString(16).padLeft(8, '0')).join();
}

/// 带指数退避重试与 GitHub API 回退的下载校验器。
Future<Uint8List> downloadSqliteAssetWithRetry({
  required String sourceFilename,
  required String expectedHash,
  required Future<Uint8List> Function() fetchDirect,
  Future<Uint8List> Function()? fetchViaApi,
  int maxAttempts = 6,
  Future<void> Function(Duration)? sleep,
  void Function(String)? log,
}) async {
  final wait = sleep ?? Future<void>.delayed;
  final void Function(String) logger =
      log ?? (String message) => stdout.writeln(message);
  Object? lastError;

  for (var attempt = 1; attempt <= maxAttempts; attempt++) {
    final useApi = fetchViaApi != null && attempt.isEven;
    final channel = useApi ? 'GitHub API' : 'direct';
    try {
      final bytes = useApi ? await fetchViaApi() : await fetchDirect();
      final actualHash = sha256Hex(bytes);
      if (actualHash != expectedHash) {
        throw HttpException(
          'SHA-256 校验失败（$sourceFilename）：期望 $expectedHash，实际 $actualHash',
        );
      }
      return bytes;
    } on Object catch (error) {
      lastError = error;
      logger(
        '  [尝试 $attempt/$maxAttempts via $channel 失败] $sourceFilename: $error',
      );
      if (attempt < maxAttempts) {
        final seconds = 1 << (attempt - 1);
        final delay = Duration(seconds: seconds > 16 ? 16 : seconds);
        await wait(delay);
      }
    }
  }

  throw StateError('预拉取 $sourceFilename 连续失败 $maxAttempts 次，最后错误：$lastError');
}

File _locateAssetHashesFile(Directory workspaceRoot) {
  final configFile = File(
    '${workspaceRoot.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}package_config.json',
  );
  if (!configFile.existsSync()) {
    throw StateError('未找到 ${configFile.path}，请先执行 flutter pub get');
  }
  final decoded = jsonDecode(configFile.readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    throw const FormatException('package_config.json 格式非法');
  }
  final packages = decoded['packages'];
  if (packages is! List<Object?>) {
    throw const FormatException('package_config.json 缺少 packages 列表');
  }
  for (final item in packages) {
    if (item is Map<String, Object?> && item['name'] == 'sqlite3') {
      final rawRoot = item['rootUri'];
      if (rawRoot is! String) continue;
      final normalized = rawRoot.endsWith('/') ? rawRoot : '$rawRoot/';
      final resolved = configFile.uri.resolveUri(Uri.parse(normalized));
      final hashesFile = File.fromUri(
        resolved.resolve('lib/src/hook/asset_hashes.dart'),
      );
      if (!hashesFile.existsSync()) {
        throw StateError('未找到 ${hashesFile.path}');
      }
      return hashesFile;
    }
  }
  throw StateError('在 package_config.json 中未找到 sqlite3 包');
}

Future<Uint8List> _readResponseBytes(HttpClientResponse response) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in response) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}

Future<Uint8List> _fetchDirect(Uri uri, {required String releaseTag}) async {
  final client = HttpClient()
    ..findProxy = HttpClient.findProxyFromEnvironment
    ..connectionTimeout = const Duration(seconds: 30);
  try {
    final request = await client.getUrl(uri);
    request.headers.set('User-Agent', 'Yomu-CI-Prefetch ($releaseTag)');
    request.headers.set('Cache-Control', 'no-cache');
    request.headers.set('Pragma', 'no-cache');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw HttpException(
        'HTTP ${response.statusCode} ${response.reasonPhrase}',
        uri: uri,
      );
    }
    return await _readResponseBytes(response);
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, Uri>> _fetchReleaseAssetUrls({
  required String releaseTag,
  required String token,
}) async {
  final apiUri = Uri.parse(
    'https://api.github.com/repos/$_sqlite3Repo/releases/tags/$releaseTag',
  );
  final client = HttpClient()
    ..findProxy = HttpClient.findProxyFromEnvironment
    ..connectionTimeout = const Duration(seconds: 30);
  try {
    final request = await client.getUrl(apiUri);
    request.headers.set('Authorization', 'Bearer $token');
    request.headers.set('Accept', 'application/vnd.github+json');
    request.headers.set('User-Agent', 'Yomu-CI-Prefetch ($releaseTag)');
    final response = await request.close();
    final body = await utf8.decodeStream(response);
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException(
        'GitHub API HTTP ${response.statusCode} ${response.reasonPhrase}',
        uri: apiUri,
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('GitHub Release API 返回非对象 JSON');
    }
    final assets = decoded['assets'];
    if (assets is! List<Object?>) {
      throw const FormatException('GitHub Release API 缺少 assets');
    }
    final urls = <String, Uri>{};
    for (final entry in assets) {
      if (entry is Map<String, Object?>) {
        final name = entry['name'];
        final url = entry['url'];
        if (name is String && url is String) {
          urls[name] = Uri.parse(url);
        }
      }
    }
    return urls;
  } finally {
    client.close(force: true);
  }
}

Future<Uint8List> _fetchViaGitHubApi({
  required String releaseTag,
  required String sourceFilename,
  required String token,
  required Map<String, Uri> assetUrlCache,
}) async {
  if (!assetUrlCache.containsKey(sourceFilename)) {
    assetUrlCache.addAll(
      await _fetchReleaseAssetUrls(releaseTag: releaseTag, token: token),
    );
  }
  final assetUri = assetUrlCache[sourceFilename];
  if (assetUri == null) {
    throw HttpException('Release $releaseTag 中未找到资产 $sourceFilename');
  }

  final client = HttpClient()
    ..findProxy = HttpClient.findProxyFromEnvironment
    ..connectionTimeout = const Duration(seconds: 30);
  try {
    final request = await client.getUrl(assetUri);
    // 手动处理 302 重定向，避免把 GitHub Authorization 头透传给对象存储 CDN。
    request.followRedirects = false;
    request.headers.set('Authorization', 'Bearer $token');
    request.headers.set('Accept', 'application/octet-stream');
    request.headers.set('User-Agent', 'Yomu-CI-Prefetch ($releaseTag)');
    final response = await request.close();
    if (response.isRedirect) {
      final location = response.headers.value(HttpHeaders.locationHeader);
      await response.drain<void>();
      if (location == null || location.isEmpty) {
        throw HttpException('GitHub API 重定向缺少 Location 头', uri: assetUri);
      }
      return await _fetchDirect(Uri.parse(location), releaseTag: releaseTag);
    }
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw HttpException(
        'GitHub Asset API HTTP ${response.statusCode} ${response.reasonPhrase}',
        uri: assetUri,
      );
    }
    return await _readResponseBytes(response);
  } finally {
    client.close(force: true);
  }
}

Future<void> main(List<String> args) async {
  final targets = resolveSqliteTargets(args);
  final workspaceRoot = Directory.current;
  final hashesFile = _locateAssetHashesFile(workspaceRoot);
  final manifest = parseSqliteAssetHashes(hashesFile.readAsStringSync());
  final token =
      Platform.environment['GITHUB_TOKEN'] ?? Platform.environment['GH_TOKEN'];
  final hasToken = token != null && token.trim().isNotEmpty;
  final sharedBuildRoot = Directory(
    '${workspaceRoot.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}hooks_runner${Platform.pathSeparator}shared${Platform.pathSeparator}sqlite3${Platform.pathSeparator}build',
  );
  final apiAssetCache = <String, Uri>{};

  stdout.writeln(
    'sqlite3 预拉取：tag=${manifest.releaseTag}，目标=${targets.map((t) => t.sourceFilename).join(', ')}',
  );

  for (final target in targets) {
    final expectedHash = manifest.hashes[target.sourceFilename];
    if (expectedHash == null) {
      throw StateError(
        'asset_hashes.dart 中缺少 ${target.sourceFilename} 的 SHA-256 哈希',
      );
    }
    final dirName = 'download-${expectedHash.substring(0, 8)}';
    final targetDir = Directory(
      '${sharedBuildRoot.path}${Platform.pathSeparator}$dirName',
    );
    final targetFile = File(
      '${targetDir.path}${Platform.pathSeparator}${target.localFileName}',
    );

    if (targetFile.existsSync()) {
      final existingHash = sha256Hex(targetFile.readAsBytesSync());
      if (existingHash == expectedHash) {
        stdout.writeln(
          '  [缓存命中] ${target.sourceFilename} -> ${targetFile.path}',
        );
        continue;
      }
      stdout.writeln('  [缓存失效] ${target.sourceFilename} 哈希不匹配，准备重新下载');
    }

    final directUri = Uri.parse(
      _directUrlTemplate
          .replaceAll(r'$RELEASE_TAG', manifest.releaseTag)
          .replaceAll(r'$FILENAME', target.sourceFilename),
    );
    final bytes = await downloadSqliteAssetWithRetry(
      sourceFilename: target.sourceFilename,
      expectedHash: expectedHash,
      fetchDirect: () =>
          _fetchDirect(directUri, releaseTag: manifest.releaseTag),
      fetchViaApi: hasToken
          ? () => _fetchViaGitHubApi(
              releaseTag: manifest.releaseTag,
              sourceFilename: target.sourceFilename,
              token: token.trim(),
              assetUrlCache: apiAssetCache,
            )
          : null,
    );

    targetDir.createSync(recursive: true);
    final tmpFile = File('${targetFile.path}.tmp');
    tmpFile.writeAsBytesSync(bytes, flush: true);
    tmpFile.renameSync(targetFile.path);
    stdout.writeln(
      '  [已就绪] ${target.sourceFilename} (${bytes.length} bytes) -> ${targetFile.path}',
    );
  }
}
