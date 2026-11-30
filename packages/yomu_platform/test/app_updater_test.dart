import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(ChannelAppUpdaterPlatform.channelName);
  late ChannelAppUpdaterPlatform platform;

  setUp(() {
    platform = ChannelAppUpdaterPlatform(channel: channel);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('returns safe defaults when native plugin is missing', () async {
    expect(await platform.canInstallApk(), isFalse);
    expect(await platform.getSupportedAbis(), isEmpty);
    expect(await platform.computeFileSha256('/tmp/app.apk'), isNull);
    expect(await platform.openExternalUrl('https://github.com'), isFalse);
    final result = await platform.installApk('/tmp/app.apk');
    expect(result, isA<ApkInstallFailure>());
    expect(
      (result as ApkInstallFailure).kind,
      ApkInstallFailureKind.unsupported,
    );
  });

  test('maps native channel responses accurately', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          return switch (call.method) {
            'canInstallApk' => true,
            'getSupportedAbis' => <String>['arm64-v8a', 'armeabi-v7a'],
            'computeFileSha256' => 'ABCDEF01',
            'installApk' => 'permission_required',
            'openExternalUrl' => true,
            _ => null,
          };
        });

    expect(await platform.canInstallApk(), isTrue);
    expect(await platform.getSupportedAbis(), <String>[
      'arm64-v8a',
      'armeabi-v7a',
    ]);
    expect(await platform.computeFileSha256('/cache/a.apk'), 'abcdef01');
    expect(
      await platform.installApk('/cache/a.apk'),
      isA<ApkInstallPermissionRequired>(),
    );
    expect(await platform.openExternalUrl('https://github.com'), isTrue);
  });

  test('maps PlatformException error codes to ApkInstallFailureKind', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          throw PlatformException(code: 'FILE_NOT_FOUND', message: 'missing');
        });

    final result = await platform.installApk('/cache/missing.apk');
    expect(result, isA<ApkInstallFailure>());
    expect(
      (result as ApkInstallFailure).kind,
      ApkInstallFailureKind.fileNotFound,
    );
  });
}
