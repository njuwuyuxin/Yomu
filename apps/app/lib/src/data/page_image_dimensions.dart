import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:yomu_local_archive/yomu_local_archive.dart';

/// 解析单页图片的显示像素宽高（优先纯 Dart 头部嗅探，无法识别时回退平台原生编码器头解析）。
///
/// 使用 `ui.ImageDescriptor.encoded` 仅解码文件头而不展开整张 RGBA 位图，
/// 既兼容 JXL / 非常规 JPEG 等头部嗅探未覆盖的编码，又避免额外显存开销。
Future<({int width, int height})?> resolvePageImageDimensions(
  Uint8List bytes,
) async {
  final sniffed = sniffImageDimensions(bytes);
  if (sniffed != null && sniffed.width > 0 && sniffed.height > 0) {
    return sniffed;
  }
  return decodeImageDimensionsDescriptor(bytes);
}

/// 仅通过 Flutter 平台原生 `ImageDescriptor` 解析图片宽高；损坏或不支持的格式返回 `null`。
Future<({int width, int height})?> decodeImageDimensionsDescriptor(
  Uint8List bytes,
) async {
  if (bytes.isEmpty) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (width <= 0 || height <= 0) return null;
    return (width: width, height: height);
  } on Exception {
    return null;
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}
