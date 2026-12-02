import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('komganative/device');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('ChannelNativeImageTranscoder', () {
    test('传递参数并解析原生返回的 WebP 结果', () async {
      Map<Object?, Object?>? receivedArgs;
      final fakeWebp = Uint8List.fromList(<int>[
        0x52,
        0x49,
        0x46,
        0x46,
        0x10,
        0x00,
        0x00,
        0x00,
        0x57,
        0x45,
        0x42,
        0x50,
      ]);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            if (call.method == 'transcodeCover') {
              receivedArgs = call.arguments as Map<Object?, Object?>?;
              return <String, Object?>{'bytes': fakeWebp, 'format': 'webp'};
            }
            return null;
          });

      const transcoder = ChannelNativeImageTranscoder();
      final result = await transcoder.transcodeCover(
        Uint8List.fromList(<int>[1, 2, 3, 4]),
        targetWidth: 360,
        quality: 78,
        cropWideWraparound: true,
        cropRightHalf: true,
      );

      expect(result, isNotNull);
      expect(result!.format, CoverEncodeFormat.webp);
      expect(result.bytes, fakeWebp);
      expect(receivedArgs?['targetWidth'], 360);
      expect(receivedArgs?['quality'], 78);
      expect(receivedArgs?['cropWideWraparound'], isTrue);
      expect(receivedArgs?['cropRightHalf'], isTrue);
    });

    test('MissingPluginException / PlatformException 与空输入安全返回 null', () async {
      const transcoder = ChannelNativeImageTranscoder();

      expect(
        await transcoder.transcodeCover(Uint8List(0), targetWidth: 360),
        isNull,
      );
      expect(
        await transcoder.transcodeCover(
          Uint8List.fromList(<int>[1, 2, 3]),
          targetWidth: 0,
        ),
        isNull,
      );
      // 未注册 handler 触发 MissingPluginException
      expect(
        await transcoder.transcodeCover(
          Uint8List.fromList(<int>[1, 2, 3]),
          targetWidth: 360,
        ),
        isNull,
      );

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            throw PlatformException(code: 'DECODE_FAILED');
          });
      expect(
        await transcoder.transcodeCover(
          Uint8List.fromList(<int>[1, 2, 3]),
          targetWidth: 360,
        ),
        isNull,
      );
    });
  });
}
