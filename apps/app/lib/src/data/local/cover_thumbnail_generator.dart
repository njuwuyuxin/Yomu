import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:yomu_domain/yomu_domain.dart';

/// 封面缩略图编码函数签名（单测可注入轻量实现）。
typedef CoverThumbnailEncoder = Future<Uint8List?> Function(
  Uint8List rawPageBytes, {
  required ReadingDirection direction,
});

const int _targetCoverWidth = 360;
const int _customCoverTargetWidth = 600;
const double _wideCoverAspectThreshold = 1.35;

/// 将用户手动上传的自定义封面压缩为轻量 PNG（保留完整画面，不裁切宽图；解码失败返回 `null`）。
Future<Uint8List?> encodeCustomCoverImage(Uint8List rawImageBytes) =>
    encodeDefaultCoverThumbnail(
      rawImageBytes,
      direction: ReadingDirection.unknown,
      cropWideWraparound: false,
      targetWidth: _customCoverTargetWidth,
      fallbackToRawOnDecodeError: false,
    );

/// 将漫画封面页压缩为轻量缩略图；若检测到连体宽封皮（封底+书脊+正封），按阅读方向自动裁取正封半幅。
Future<Uint8List?> encodeDefaultCoverThumbnail(
  Uint8List rawPageBytes, {
  required ReadingDirection direction,
  bool cropWideWraparound = true,
  int targetWidth = _targetCoverWidth,
  bool fallbackToRawOnDecodeError = true,
}) async {
  if (rawPageBytes.isEmpty) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? decoded;
  ui.Image? cropped;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(rawPageBytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final rawW = descriptor.width;
    final rawH = descriptor.height;
    if (rawW <= 0 || rawH <= 0) {
      return fallbackToRawOnDecodeError ? rawPageBytes : null;
    }

    final isWideWraparound =
        cropWideWraparound && (rawW / rawH) > _wideCoverAspectThreshold;
    final decodeTargetW = isWideWraparound
        ? (targetWidth * 2).clamp(1, rawW)
        : targetWidth.clamp(1, rawW);

    codec = await descriptor.instantiateCodec(targetWidth: decodeTargetW);
    final frame = await codec.getNextFrame();
    decoded = frame.image;

    if (!isWideWraparound) {
      final byteData = await decoded.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List() ??
          (fallbackToRawOnDecodeError ? rawPageBytes : null);
    }

    // 连体封皮（w/h > 1.35）：日漫 RTL 正封在右半幅（裁右侧 48% 避开书脊），其余正封在左半幅。
    final imgW = decoded.width.toDouble();
    final imgH = decoded.height.toDouble();
    final cropW = (imgW * 0.48).roundToDouble().clamp(1.0, imgW);
    final srcLeft = direction.isRightToLeft ? (imgW - cropW) : 0.0;
    final srcRect = ui.Rect.fromLTWH(srcLeft, 0, cropW, imgH);
    final dstRect = ui.Rect.fromLTWH(0, 0, cropW, imgH);

    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(decoded, srcRect, dstRect, ui.Paint());
    final picture = recorder.endRecording();
    cropped = await picture.toImage(cropW.round(), imgH.round());
    picture.dispose();

    final outData = await cropped.toByteData(format: ui.ImageByteFormat.png);
    return outData?.buffer.asUint8List() ??
        (fallbackToRawOnDecodeError ? rawPageBytes : null);
  } on Exception {
    // 无头单测中构造的最小头部假图片不含完整像素载荷：默认回退保存原始字节；
    // 用户手动上传自定义图片时关闭回退，以便拒绝损坏或非图片文件。
    return fallbackToRawOnDecodeError ? rawPageBytes : null;
  } finally {
    cropped?.dispose();
    decoded?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
