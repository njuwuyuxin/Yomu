import 'dart:convert';
import 'dart:typed_data';

/// MOBI 图片记录识别结果（扩展名 + MIME）。
final class MobiImageKind {
  const MobiImageKind({required this.extension, required this.mediaType});

  final String extension;
  final String mediaType;
}

/// 从图片记录头识别 JPEG / PNG / GIF / BMP / WebP；无法识别时返回 `null`。
MobiImageKind? sniffMobiImageKind(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return const MobiImageKind(extension: '.jpg', mediaType: 'image/jpeg');
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return const MobiImageKind(extension: '.png', mediaType: 'image/png');
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return const MobiImageKind(extension: '.gif', mediaType: 'image/gif');
  }
  if (bytes.length >= 26 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
    final dibSize = mobiU32(bytes, 14, endian: Endian.little);
    if (dibSize >= 12) {
      return const MobiImageKind(extension: '.bmp', mediaType: 'image/bmp');
    }
  }
  if (bytes.length >= 30 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return const MobiImageKind(extension: '.webp', mediaType: 'image/webp');
  }
  return null;
}

/// 按 MOBI 文本编码（65001 = UTF-8，其它按 Latin-1/CP1252 单字节）解码。
String decodeMobiText(Uint8List bytes, int encoding) {
  if (bytes.isEmpty) return '';
  if (encoding == 65001) return utf8.decode(bytes, allowMalformed: true);
  return latin1.decode(bytes);
}

/// 去掉 PalmDB / EXTH 字符串尾部的 NUL 填充。
String trimMobiNulls(String value) => value.replaceAll('\u0000', '');

/// 大端读取 2 字节；越界返回 0。
int mobiU16(Uint8List bytes, int offset) {
  if (offset < 0 || offset + 2 > bytes.length) return 0;
  return (bytes[offset] << 8) | bytes[offset + 1];
}

/// 大端（默认）或小端读取 4 字节；越界返回 0。
int mobiU32(Uint8List bytes, int offset, {Endian endian = Endian.big}) {
  if (offset < 0 || offset + 4 > bytes.length) return 0;
  return ByteData.sublistView(bytes).getUint32(offset, endian);
}

/// 读取 4 字节；越界返回 [fallback]。
int mobiU32Or(Uint8List bytes, int offset, int fallback) {
  if (offset < 0 || offset + 4 > bytes.length) return fallback;
  return mobiU32(bytes, offset);
}

/// 比较 [offset] 处的 ASCII 签名。
bool mobiAsciiEquals(Uint8List bytes, int offset, String ascii) {
  if (offset < 0 || offset + ascii.length > bytes.length) return false;
  for (var i = 0; i < ascii.length; i++) {
    if (bytes[offset + i] != ascii.codeUnitAt(i)) return false;
  }
  return true;
}
