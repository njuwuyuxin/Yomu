import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../../../tool/prepare_android_ndk.dart';

void main() {
  group('parseFlutterNdkVersion', () {
    test('从 FlutterExtension.kt 取出 ndkVersion 默认值', () {
      const source = '''
internal interface FlutterExtension {
  /**
   * Sets the ndkVersion used by default in Flutter app projects.
   */
  val ndkVersion: String = "28.2.13676358"

  val compileSdkVersion: Int = 36
}
''';
      expect(parseFlutterNdkVersion(source), '28.2.13676358');
    });

    test('缺少 ndkVersion 或值为空时返回 null', () {
      expect(parseFlutterNdkVersion('val compileSdkVersion: Int = 36'), isNull);
      expect(parseFlutterNdkVersion('val ndkVersion: String = ""'), isNull);
    });
  });

  group('parseSdkDirFromLocalProperties', () {
    test('解析 Windows 转义路径', () {
      const content = r'''
# 本文件由 Flutter 生成，不要提交
flutter.sdk=D\:\\DevTools\\flutter\\3.50.0
sdk.dir=D\:\\DevTools\\android-sdk
flutter.buildMode=release
''';
      expect(
        parseSdkDirFromLocalProperties(content),
        r'D:\DevTools\android-sdk',
      );
    });

    test('解析 POSIX 路径', () {
      const content = 'sdk.dir=/usr/local/lib/android/sdk\n';
      expect(
        parseSdkDirFromLocalProperties(content),
        '/usr/local/lib/android/sdk',
      );
    });

    test('没有 sdk.dir 或值为空时返回 null', () {
      expect(
        parseSdkDirFromLocalProperties('flutter.sdk=/opt/flutter\n'),
        isNull,
      );
      expect(parseSdkDirFromLocalProperties('sdk.dir=\n'), isNull);
    });
  });

  group('resolveAndroidSdkRoot', () {
    test('ANDROID_HOME 优先于 ANDROID_SDK_ROOT 与 local.properties', () {
      expect(
        resolveAndroidSdkRoot(
          environment: const <String, String>{
            'ANDROID_HOME': '/sdk/from-home',
            'ANDROID_SDK_ROOT': '/sdk/from-root',
          },
          localPropertiesContent: 'sdk.dir=/sdk/from-properties',
        ),
        '/sdk/from-home',
      );
    });

    test('ANDROID_HOME 为空时回退到 ANDROID_SDK_ROOT', () {
      expect(
        resolveAndroidSdkRoot(
          environment: const <String, String>{
            'ANDROID_HOME': '   ',
            'ANDROID_SDK_ROOT': '/sdk/from-root',
          },
        ),
        '/sdk/from-root',
      );
    });

    test('环境变量都缺失时回退到 local.properties', () {
      expect(
        resolveAndroidSdkRoot(
          environment: const <String, String>{},
          localPropertiesContent: 'sdk.dir=/sdk/from-properties',
        ),
        '/sdk/from-properties',
      );
    });

    test('完全没有线索时返回 null', () {
      expect(
        resolveAndroidSdkRoot(environment: const <String, String>{}),
        isNull,
      );
    });
  });

  group('locateSdkManager', () {
    late Directory tempRoot;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('yomu_ndk_locate_');
    });

    tearDown(() {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });

    File createSdkManager(String relativePath) {
      final file = File('${tempRoot.path}/$relativePath');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('#!/bin/sh\n');
      return file;
    }

    test('优先选择 cmdline-tools/latest，其次是 tools/bin', () {
      createSdkManager('tools/bin/sdkmanager');
      final latest = createSdkManager('cmdline-tools/latest/bin/sdkmanager');
      final located = locateSdkManager(tempRoot.path, isWindows: false);
      expect(
        located?.path.replaceAll(r'\', '/'),
        latest.path.replaceAll(r'\', '/'),
      );
    });

    test('只有 tools/bin 时回退到旧布局', () {
      createSdkManager('tools/bin/sdkmanager');
      final located = locateSdkManager(tempRoot.path, isWindows: false);
      expect(located, isNotNull);
      expect(
        located!.path.replaceAll(r'\', '/'),
        contains('tools/bin/sdkmanager'),
      );
    });

    test('Windows 下识别 .bat 后缀', () {
      createSdkManager('cmdline-tools/latest/bin/sdkmanager.bat');
      expect(locateSdkManager(tempRoot.path, isWindows: true), isNotNull);
      expect(locateSdkManager(tempRoot.path, isWindows: false), isNull);
    });

    test('完全没有 sdkmanager 时返回 null', () {
      expect(locateSdkManager(tempRoot.path, isWindows: false), isNull);
    });
  });

  test('isNdkInstalled 只认 source.properties 标记', () {
    final tempRoot = Directory.systemTemp.createTempSync('yomu_ndk_marker_');
    addTearDown(() => tempRoot.deleteSync(recursive: true));

    expect(isNdkInstalled(tempRoot.path, '28.2.13676358'), isFalse);

    final marker = File(
      '${tempRoot.path.replaceAll(r'\', '/')}/ndk/28.2.13676358/source.properties',
    );
    marker.parent.createSync(recursive: true);
    marker.writeAsStringSync('Pkg.Desc = Android NDK\n');
    expect(isNdkInstalled(tempRoot.path, '28.2.13676358'), isTrue);
    expect(isNdkInstalled(tempRoot.path, '27.0.12077973'), isFalse);
  });

  group('runWithRetry', () {
    test('第二次成功时停止重试并返回 true', () async {
      final attempts = <int>[];
      final sleeps = <Duration>[];
      final ok = await runWithRetry(
        attempt: (int current) async {
          attempts.add(current);
          return current == 2;
        },
        log: (String _) {},
        sleep: (Duration duration) async => sleeps.add(duration),
      );
      expect(ok, isTrue);
      expect(attempts, const <int>[1, 2]);
      expect(sleeps, const <Duration>[Duration(seconds: 5)]);
    });

    test('全部失败时跑满次数并返回 false', () async {
      final attempts = <int>[];
      var sleepCount = 0;
      final ok = await runWithRetry(
        attempt: (int current) async {
          attempts.add(current);
          return false;
        },
        log: (String _) {},
        sleep: (Duration duration) async => sleepCount++,
      );
      expect(ok, isFalse);
      expect(attempts, const <int>[1, 2, 3]);
      expect(sleepCount, 2);
    });

    test('maxAttempts 为 1 时不等待', () async {
      var sleepCount = 0;
      final ok = await runWithRetry(
        attempt: (int current) async => false,
        log: (String _) {},
        maxAttempts: 1,
        sleep: (Duration duration) async => sleepCount++,
      );
      expect(ok, isFalse);
      expect(sleepCount, 0);
    });
  });
}
