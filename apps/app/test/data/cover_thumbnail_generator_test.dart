import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

final class _FakeTranscoder implements NativeImageTranscoder {
  _FakeTranscoder({this.output});

  final EncodedCoverImage? output;
  int? lastTargetWidth;
  int? lastQuality;
  bool? lastCropWide;
  bool? lastCropRight;

  @override
  Future<EncodedCoverImage?> transcodeCover(
    Uint8List rawBytes, {
    required int targetWidth,
    int quality = 78,
    bool cropWideWraparound = true,
    bool cropRightHalf = false,
  }) async {
    lastTargetWidth = targetWidth;
    lastQuality = quality;
    lastCropWide = cropWideWraparound;
    lastCropRight = cropRightHalf;
    return output;
  }
}

void main() {
  group('coverFileExtensionForBytes', () {
    test('按魔数准确区分 WebP / JPEG / PNG', () {
      final webp = Uint8List.fromList(<int>[
        0x52,
        0x49,
        0x46,
        0x46,
        0x20,
        0x00,
        0x00,
        0x00,
        0x57,
        0x45,
        0x42,
        0x50,
        0x56,
        0x50,
        0x38,
        0x20,
      ]);
      final jpeg = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0]);
      final png = Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47]);

      expect(coverFileExtensionForBytes(webp), 'webp');
      expect(coverFileExtensionForBytes(jpeg), 'jpg');
      expect(coverFileExtensionForBytes(png), 'png');
      expect(coverFileExtensionForBytes(Uint8List(0)), 'png');
    });
  });

  group('encodeDefaultCoverThumbnail / encodeCustomCoverImage', () {
    test('优先使用原生 WebP/JPEG 转码器并按阅读方向传递裁切参数', () async {
      final webpBytes = Uint8List.fromList(<int>[
        0x52,
        0x49,
        0x46,
        0x46,
        0x04,
        0x00,
        0x00,
        0x00,
        0x57,
        0x45,
        0x42,
        0x50,
      ]);
      final fake = _FakeTranscoder(
        output: EncodedCoverImage(
          bytes: webpBytes,
          format: CoverEncodeFormat.webp,
        ),
      );

      final out = await encodeDefaultCoverThumbnail(
        Uint8List.fromList(<int>[1, 2, 3, 4]),
        direction: ReadingDirection.rightToLeft,
        transcoder: fake,
      );

      expect(out, webpBytes);
      expect(fake.lastTargetWidth, 360);
      expect(fake.lastQuality, 78);
      expect(fake.lastCropWide, isTrue);
      expect(fake.lastCropRight, isTrue);
    });

    test('自定义封面关闭宽图裁切并使用 600px 目标宽度', () async {
      final jpegBytes = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0]);
      final fake = _FakeTranscoder(
        output: EncodedCoverImage(
          bytes: jpegBytes,
          format: CoverEncodeFormat.jpeg,
        ),
      );

      final out = await encodeCustomCoverImage(
        Uint8List.fromList(<int>[9, 8, 7]),
        transcoder: fake,
      );

      expect(out, jpegBytes);
      expect(fake.lastTargetWidth, 600);
      expect(fake.lastQuality, 82);
      expect(fake.lastCropWide, isFalse);
      expect(fake.lastCropRight, isFalse);
    });

    test('原生转码返回 null 时按 fallbackToRawOnDecodeError 安全回退', () async {
      final noop = _FakeTranscoder(output: null);
      final fakeInvalid = Uint8List.fromList(<int>[1, 2, 3, 4]);

      final withFallback = await encodeDefaultCoverThumbnail(
        fakeInvalid,
        direction: ReadingDirection.leftToRight,
        fallbackToRawOnDecodeError: true,
        transcoder: noop,
      );
      expect(withFallback, fakeInvalid);

      final strictCustom = await encodeCustomCoverImage(
        fakeInvalid,
        transcoder: noop,
      );
      expect(strictCustom, isNull);
    });
  });
}
