#!/usr/bin/env dart

// 预装 Flutter Android 构建所需的 NDK。
//
// 背景：Flutter 3.50 在 Gradle 配置阶段发现 `android.ndkVersion`（默认取
// `FlutterExtension.ndkVersion`）未安装时，会**一次性、无重试**地执行
// `sdkmanager --install "ndk;<version>"`，也不校验下载完整性；网络抖动或解压
// 损坏会让整条 Android 构建以 exit 1 结束：
//
//   Warning: An error occurred while preparing SDK package NDK (Side by side)
//   28.2.13676358: Error reading Zip content from a SeekableByteChannel.
//   > Process '.../sdkmanager' finished with non-zero exit value 1
//
// 见 GitHub Actions run 46889150730。这里在构建前用同一份 Flutter 真值带重试地
// 预装 NDK，装好后 Flutter 的供给逻辑会直接跳过下载。
//
// CI 的 build-android.yml / release.yml 与本地 `dart run tool/ci.dart install`
// 都走这一入口。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 单个目标平台默认的重试次数（含首次）。
const int kDefaultMaxAttempts = 3;

/// 单次 sdkmanager 安装的超时；超过后杀掉进程并按失败重试。
const Duration kAttemptTimeout = Duration(minutes: 8);

/// 两次尝试之间的等待时间。
const Duration kRetryBackoff = Duration(seconds: 5);

/// Flutter 侧 NDK 版本真值所在文件（相对 Flutter SDK 根目录）。
const String kFlutterExtensionRelativePath =
    'packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt';

/// 从 Flutter 的 `FlutterExtension.kt` 源码中取出 `ndkVersion` 默认值。
///
/// 找不到时返回 `null`，由调用方决定如何报错——Flutter 若调整了这里的代码
/// 布局，门禁会明确失败而不是静默下载了错误版本。
String? parseFlutterNdkVersion(String kotlinSource) {
  final match = RegExp(r'ndkVersion:\s*String\s*=\s*"([^"]+)"')
      .firstMatch(kotlinSource);
  final version = match?.group(1)?.trim();
  return version == null || version.isEmpty ? null : version;
}

/// 解析 `android/local.properties` 中的 `sdk.dir`。
///
/// `local.properties` 是 Java properties 格式，冒号、反斜杠会被转义；
/// 例如 Windows 上会写成 `sdk.dir=D\:\\DevTools\\android-sdk`。
String? parseSdkDirFromLocalProperties(String content) {
  for (final rawLine in const LineSplitter().convert(content)) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (!line.startsWith('sdk.dir=')) continue;
    final value = line.substring('sdk.dir='.length).trim();
    if (value.isEmpty) return null;
    return _unescapeProperty(value);
  }
  return null;
}

String _unescapeProperty(String value) {
  final buffer = StringBuffer();
  for (var i = 0; i < value.length; i++) {
    final char = value[i];
    if (char == r'\' && i + 1 < value.length) {
      final next = value[i + 1];
      if (next == r'\' || next == ':' || next == '=' || next == ' ') {
        buffer.write(next);
        i++;
        continue;
      }
    }
    buffer.write(char);
  }
  return buffer.toString();
}

/// Android SDK 根目录：环境变量优先，其次 `android/local.properties`。
///
/// 返回候选项（不校验存在性），由调用方校验并给出精确报错。
String? resolveAndroidSdkRoot({
  required Map<String, String> environment,
  String? localPropertiesContent,
}) {
  for (final key in const <String>['ANDROID_HOME', 'ANDROID_SDK_ROOT']) {
    final value = environment[key]?.trim();
    if (value != null && value.isNotEmpty) return value;
  }
  final fromProperties = localPropertiesContent == null
      ? null
      : parseSdkDirFromLocalProperties(localPropertiesContent);
  if (fromProperties != null && fromProperties.isNotEmpty) {
    return fromProperties;
  }
  return null;
}

/// sdkmanager 相对 `<sdk>/` 的候选路径，按新版优先排列。
const List<String> _sdkManagerCandidates = <String>[
  'cmdline-tools/latest/bin/sdkmanager',
  'cmdline-tools/bin/sdkmanager',
  'tools/bin/sdkmanager',
];

/// 在 SDK 根目录下定位 sdkmanager，找不到返回 `null`。
File? locateSdkManager(String sdkRoot, {bool? isWindows}) {
  final windows = isWindows ?? Platform.isWindows;
  final suffix = windows ? '.bat' : '';
  for (final candidate in _sdkManagerCandidates) {
    final file = File('${_normalize(sdkRoot)}/$candidate$suffix');
    if (file.existsSync()) return file;
  }
  return null;
}

String _normalize(String path) => path.replaceAll(r'\', '/');

/// NDK 是否已完整安装（以 `source.properties` 标记文件为准）。
bool isNdkInstalled(String sdkRoot, String version) {
  final marker = File('${_normalize(sdkRoot)}/ndk/$version/source.properties');
  return marker.existsSync();
}

/// 按顺序执行尝试，失败后按固定退避重试；全部失败返回 `false`。
///
/// `attempt` 收到 1-based 的尝试序号，返回 `true` 表示成功。该函数不触碰
/// 文件系统与进程，便于单测覆盖重试语义。
Future<bool> runWithRetry({
  required Future<bool> Function(int attempt) attempt,
  required void Function(String) log,
  int maxAttempts = kDefaultMaxAttempts,
  Duration backoff = kRetryBackoff,
  Future<void> Function(Duration)? sleep,
}) async {
  final wait = sleep ?? Future<void>.delayed;
  for (var current = 1; current <= maxAttempts; current++) {
    if (await attempt(current)) return true;
    if (current < maxAttempts) {
      log('  第 $current/$maxAttempts 次尝试失败，${backoff.inSeconds}s 后重试');
      await wait(backoff);
    }
  }
  return false;
}

Future<String> _resolveFlutterRoot() async {
  final fromEnv = Platform.environment['FLUTTER_ROOT']?.trim();
  if (fromEnv != null && fromEnv.isNotEmpty) {
    return fromEnv;
  }
  final result = await Process.run('flutter', <String>[
    '--version',
    '--machine',
  ]);
  if (result.exitCode != 0) {
    throw StateError(
      '无法定位 Flutter SDK：flutter --version --machine 退出码 ${result.exitCode}',
    );
  }
  final decoded = jsonDecode(result.stdout as String);
  final root = decoded is Map<String, Object?> ? decoded['flutterRoot'] : null;
  if (root is! String || root.trim().isEmpty) {
    throw StateError('flutter --version --machine 输出中缺少 flutterRoot');
  }
  return root;
}

String _readFlutterNdkVersion(String flutterRoot) {
  final extensionFile = File(
    '${_normalize(flutterRoot)}/$kFlutterExtensionRelativePath',
  );
  if (!extensionFile.existsSync()) {
    throw StateError(
      '未找到 ${extensionFile.path}，无法确定 Flutter 期望的 NDK 版本；'
      'Flutter 可能调整了 Gradle 插件目录结构。',
    );
  }
  final version = parseFlutterNdkVersion(extensionFile.readAsStringSync());
  if (version == null) {
    throw StateError(
      '未能从 ${extensionFile.path} 解析 ndkVersion（Flutter 可能改了 FlutterExtension.kt 的写法）。',
    );
  }
  return version;
}

Future<void> _pipeToStdio(Process process) async {
  final stdoutDone = process.stdout.forEach(stdout.add);
  final stderrDone = process.stderr.forEach(stderr.add);
  try {
    // sdkmanager 在未接受许可协议时可能等待输入；无 TTY 环境直接喂 y。
    process.stdin.write('y\n' * 8);
    await process.stdin.flush();
    await process.stdin.close();
  } on Object catch (error) {
    stderr.writeln('  （忽略 sdkmanager stdin 写入失败：$error）');
  }
  await stdoutDone;
  await stderrDone;
}

Future<bool> _installNdkOnce({
  required File sdkManager,
  required String sdkRoot,
  required String version,
  required Duration attemptTimeout,
}) async {
  final ndkDir = Directory('${_normalize(sdkRoot)}/ndk/$version');
  if (ndkDir.existsSync()) {
    // 上次失败的残留会让 sdkmanager 误判"已安装"，先清干净。
    ndkDir.deleteSync(recursive: true);
  }

  final process = await Process.start(sdkManager.path, <String>[
    '--sdk_root=$sdkRoot',
    '--install',
    'ndk;$version',
  ], runInShell: Platform.isWindows);
  final piping = _pipeToStdio(process);

  var timedOut = false;
  int exitCode;
  try {
    exitCode = await process.exitCode.timeout(attemptTimeout);
  } on TimeoutException {
    timedOut = true;
    process.kill(ProcessSignal.sigkill);
    exitCode = await process.exitCode;
  }
  await piping;

  if (timedOut) {
    stderr.writeln('  sdkmanager 超过 ${attemptTimeout.inMinutes} 分钟未完成');
    return false;
  }
  if (exitCode != 0) {
    stderr.writeln('  sdkmanager 退出码 $exitCode');
    return false;
  }
  if (!isNdkInstalled(sdkRoot, version)) {
    stderr.writeln('  sdkmanager 报告成功，但没有生成 ndk/$version/source.properties');
    return false;
  }
  return true;
}

/// 确保 NDK 就绪；返回进程退出码（0 表示成功）。
Future<int> prepareAndroidNdk() async {
  final flutterRoot = await _resolveFlutterRoot();
  final version = _readFlutterNdkVersion(flutterRoot);

  final localProperties = File('apps/app/android/local.properties');
  final sdkRoot = resolveAndroidSdkRoot(
    environment: Platform.environment,
    localPropertiesContent: localProperties.existsSync()
        ? localProperties.readAsStringSync()
        : null,
  );
  if (sdkRoot == null || sdkRoot.isEmpty) {
    stderr.writeln(
      '未找到 Android SDK：请设置 ANDROID_HOME / ANDROID_SDK_ROOT，'
      '或先执行一次 flutter doctor 生成 apps/app/android/local.properties。',
    );
    return 1;
  }
  if (!Directory(sdkRoot).existsSync()) {
    stderr.writeln('Android SDK 目录不存在：$sdkRoot');
    return 1;
  }

  stdout.writeln('Android NDK 预装检查：Flutter 期望 $version（SDK: $sdkRoot）');
  if (isNdkInstalled(sdkRoot, version)) {
    stdout.writeln('  ndk/$version 已安装，跳过下载');
    return 0;
  }

  final sdkManager = locateSdkManager(sdkRoot);
  if (sdkManager == null) {
    stderr.writeln(
      '在 $sdkRoot 下找不到 sdkmanager（期望 cmdline-tools/latest/bin/sdkmanager）。'
      '请先安装 Android SDK Command-line Tools。',
    );
    return 1;
  }
  stdout.writeln('  使用 ${sdkManager.path} 安装 ndk;$version');

  final ok = await runWithRetry(
    attempt: (int current) async {
      stdout.writeln('  [尝试 $current/$kDefaultMaxAttempts] 安装 ndk;$version');
      return _installNdkOnce(
        sdkManager: sdkManager,
        sdkRoot: sdkRoot,
        version: version,
        attemptTimeout: kAttemptTimeout,
      );
    },
    log: stdout.writeln,
  );

  if (!ok) {
    stderr.writeln(
      'NDK $version 连续 $kDefaultMaxAttempts 次安装失败；'
      '可在 Android Studio 的 SDK Manager 中手动安装后重试。',
    );
    return 1;
  }
  stdout.writeln('  ndk/$version 安装完成');
  return 0;
}

Future<void> main(List<String> args) async {
  try {
    exit(await prepareAndroidNdk());
  } on Object catch (error) {
    stderr.writeln('预装 Android NDK 失败：$error');
    exit(1);
  }
}
