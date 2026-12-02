import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';

/// 封面缩略图的输出编码格式。
enum CoverEncodeFormat {
  webp('webp'),
  jpeg('jpg'),
  png('png');

  const CoverEncodeFormat(this.fileExtension);

  /// 磁盘存储扩展名（不含前导点）。
  final String fileExtension;

  static CoverEncodeFormat? tryParse(String? raw) => switch (raw) {
    'webp' => CoverEncodeFormat.webp,
    'jpeg' || 'jpg' => CoverEncodeFormat.jpeg,
    'png' => CoverEncodeFormat.png,
    _ => null,
  };
}

/// 原生图片转码结果（携带压缩后的字节载荷与格式标识）。
final class EncodedCoverImage {
  const EncodedCoverImage({required this.bytes, required this.format});

  final Uint8List bytes;
  final CoverEncodeFormat format;
}

/// 平台原生封面缩略图转码抽象（Android `Bitmap` WebP/JPEG，iOS `UIImage` JPEG）。
///
/// 零第三方依赖，仅通过既有设备通道调用系统原生图形编码器，
/// 相比无损 PNG 可将封面缩略图体积压低约 8~15 倍。
abstract interface class NativeImageTranscoder {
  /// 将原始漫画封面页按 [targetWidth] 等比缩略并有损压缩；
  /// 平台不支持、解码失败或数据无效时返回 `null`（由调用方决定是否回退）。
  Future<EncodedCoverImage?> transcodeCover(
    Uint8List rawBytes, {
    required int targetWidth,
    int quality = 78,
    bool cropWideWraparound = true,
    bool cropRightHalf = false,
  });
}

/// 基于 `komganative/device` MethodChannel 的生产实现。
final class ChannelNativeImageTranscoder implements NativeImageTranscoder {
  const ChannelNativeImageTranscoder({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('komganative/device');

  final MethodChannel _channel;

  @override
  Future<EncodedCoverImage?> transcodeCover(
    Uint8List rawBytes, {
    required int targetWidth,
    int quality = 78,
    bool cropWideWraparound = true,
    bool cropRightHalf = false,
  }) async {
    if (rawBytes.isEmpty || targetWidth <= 0) return null;
    try {
      final response = await _channel.invokeMapMethod<String, Object?>(
        'transcodeCover',
        <String, Object?>{
          'bytes': rawBytes,
          'targetWidth': targetWidth,
          'quality': quality.clamp(1, 100),
          'cropWideWraparound': cropWideWraparound,
          'cropRightHalf': cropRightHalf,
        },
      );
      if (response == null) return null;
      final bytes = response['bytes'];
      final format = CoverEncodeFormat.tryParse(response['format'] as String?);
      if (bytes is! Uint8List || bytes.isEmpty || format == null) return null;
      return EncodedCoverImage(bytes: bytes, format: format);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on FlutterError {
      // 无头单测未初始化 ServicesBinding 时静默回退到 Dart/Skia 管线。
      return null;
    }
  }
}
