import 'dart:typed_data';

import 'package:yomu_local_archive/src/image_dimensions.dart';

const Set<String> _supportedIsobmffImageBrands = <String>{
  'avif',
  'avis',
  'heic',
  'heix',
  'hevc',
  'hevx',
  'heif',
  'mif1',
  'msf1',
};

/// 从 ISOBMFF 容器（AVIF / HEIC / HEIF）头部快速解析主图显示宽高。
///
/// 解析路径：`ftyp` 品牌校验 → `meta`（FullBox）→ `pitm` 主项 ID + `iprp`（`ipco` 里的 `ispe`
/// 空间尺寸与 `irot` 旋转角度、`ipma` 项-属性关联表）。
/// 若主项存在 90° / 270° 旋转（`irot` 值为 1 或 3），自动交换宽高以匹配实际显示朝向。
ImageSize? sniffIsobmffDimensions(Uint8List b) {
  if (b.length < 24) return null;
  final view = ByteData.sublistView(b);

  var hasSupportedBrand = false;
  var offset = 0;
  while (offset < b.length) {
    final box = _readBoxHeader(b, view, offset, b.length);
    if (box == null) break;

    if (box.type == 'ftyp') {
      hasSupportedBrand = _ftypHasSupportedBrand(b, box.payloadStart, box.end);
      if (!hasSupportedBrand) return null;
    } else if (box.type == 'meta' && hasSupportedBrand) {
      return _parseMetaBox(b, view, box.payloadStart, box.end);
    }

    offset = box.end;
  }
  return null;
}

typedef _IsoBox = ({String type, int payloadStart, int end});

_IsoBox? _readBoxHeader(Uint8List b, ByteData view, int start, int limit) {
  if (start + 8 > limit) return null;
  final rawSize = view.getUint32(start);
  final type = String.fromCharCodes(b.sublist(start + 4, start + 8));

  int headerSize = 8;
  int boxEnd;
  if (rawSize == 0) {
    boxEnd = limit;
  } else if (rawSize == 1) {
    if (start + 16 > limit) return null;
    final high = view.getUint32(start + 8);
    final low = view.getUint32(start + 12);
    if (high > 0) return null;
    headerSize = 16;
    boxEnd = start + low;
  } else {
    if (rawSize < 8) return null;
    boxEnd = start + rawSize;
  }

  if (boxEnd < start + headerSize) return null;
  if (boxEnd > limit) boxEnd = limit;
  return (type: type, payloadStart: start + headerSize, end: boxEnd);
}

bool _ftypHasSupportedBrand(Uint8List b, int start, int end) {
  if (start + 4 > end) return false;
  final major = String.fromCharCodes(b.sublist(start, start + 4));
  if (_supportedIsobmffImageBrands.contains(major)) return true;
  // 跳过 4 字节 major_brand + 4 字节 minor_version，遍历 compatible_brands。
  for (var pos = start + 8; pos + 4 <= end; pos += 4) {
    final brand = String.fromCharCodes(b.sublist(pos, pos + 4));
    if (_supportedIsobmffImageBrands.contains(brand)) return true;
  }
  return false;
}

ImageSize? _parseMetaBox(
  Uint8List b,
  ByteData view,
  int payloadStart,
  int end,
) {
  // meta 是 FullBox：跳过 4 字节 version + flags。
  var offset = payloadStart + 4;
  if (offset > end) return null;

  int? primaryItemId;
  List<_IpcoProp>? properties;
  Map<int, List<int>>? itemAssociations;

  while (offset < end) {
    final box = _readBoxHeader(b, view, offset, end);
    if (box == null) break;

    if (box.type == 'pitm') {
      primaryItemId = _parsePitm(b, view, box.payloadStart, box.end);
    } else if (box.type == 'iprp') {
      final parsed = _parseIprp(b, view, box.payloadStart, box.end);
      properties = parsed.properties;
      itemAssociations = parsed.associations;
    }

    offset = box.end;
  }

  if (properties == null || properties.isEmpty) return null;

  // 优先按 pitm + ipma 定位主图对应的 ispe 与 irot（避免把缩略图或网格 tile 尺寸当整图）。
  if (primaryItemId != null && itemAssociations != null) {
    final propIndices = itemAssociations[primaryItemId];
    if (propIndices != null && propIndices.isNotEmpty) {
      ImageSize? ispe;
      var swapsAxes = false;
      for (final index1Based in propIndices) {
        if (index1Based < 1 || index1Based > properties.length) continue;
        final prop = properties[index1Based - 1];
        if (prop.size != null) {
          ispe = prop.size;
        } else if (prop.rotationAngle != null) {
          swapsAxes = prop.rotationAngle == 1 || prop.rotationAngle == 3;
        }
      }
      if (ispe != null) {
        return swapsAxes ? (width: ispe.height, height: ispe.width) : ispe;
      }
    }
  }

  // 回退策略：缺少 pitm/ipma 或截断时取面积最大的 ispe，并应用唯一的 irot（若存在）。
  ImageSize? largest;
  int? singleRotation;
  var rotationCount = 0;
  for (final prop in properties) {
    final size = prop.size;
    if (size != null) {
      if (largest == null ||
          size.width * size.height > largest.width * largest.height) {
        largest = size;
      }
    }
    if (prop.rotationAngle != null) {
      singleRotation = prop.rotationAngle;
      rotationCount++;
    }
  }
  if (largest == null) return null;
  final swapsAxes =
      rotationCount == 1 && (singleRotation == 1 || singleRotation == 3);
  return swapsAxes ? (width: largest.height, height: largest.width) : largest;
}

int? _parsePitm(Uint8List b, ByteData view, int start, int end) {
  if (start + 4 > end) return null;
  final version = b[start];
  if (version == 0) {
    if (start + 6 > end) return null;
    return view.getUint16(start + 4);
  }
  if (start + 8 > end) return null;
  return view.getUint32(start + 4);
}

typedef _IpcoProp = ({ImageSize? size, int? rotationAngle});

({List<_IpcoProp> properties, Map<int, List<int>> associations}) _parseIprp(
  Uint8List b,
  ByteData view,
  int start,
  int end,
) {
  final properties = <_IpcoProp>[];
  final associations = <int, List<int>>{};

  var offset = start;
  while (offset < end) {
    final box = _readBoxHeader(b, view, offset, end);
    if (box == null) break;

    if (box.type == 'ipco') {
      _parseIpco(b, view, box.payloadStart, box.end, properties);
    } else if (box.type == 'ipma') {
      _parseIpma(b, view, box.payloadStart, box.end, associations);
    }

    offset = box.end;
  }
  return (properties: properties, associations: associations);
}

void _parseIpco(
  Uint8List b,
  ByteData view,
  int start,
  int end,
  List<_IpcoProp> out,
) {
  var offset = start;
  while (offset < end) {
    final box = _readBoxHeader(b, view, offset, end);
    if (box == null) break;

    if (box.type == 'ispe' && box.payloadStart + 12 <= box.end) {
      final width = view.getUint32(box.payloadStart + 4);
      final height = view.getUint32(box.payloadStart + 8);
      final size = (width > 0 && height > 0)
          ? (width: width, height: height)
          : null;
      out.add((size: size, rotationAngle: null));
    } else if (box.type == 'irot' && box.payloadStart < box.end) {
      out.add((size: null, rotationAngle: b[box.payloadStart] & 0x03));
    } else {
      // 保留槽位确保 1 基属性下标与 ipma 严格对齐。
      out.add((size: null, rotationAngle: null));
    }

    offset = box.end;
  }
}

void _parseIpma(
  Uint8List b,
  ByteData view,
  int start,
  int end,
  Map<int, List<int>> out,
) {
  if (start + 8 > end) return;
  final version = b[start];
  final flags = (b[start + 1] << 16) | (b[start + 2] << 8) | b[start + 3];
  final wideIndex = (flags & 0x01) != 0;
  final entryCount = view.getUint32(start + 4);

  var pos = start + 8;
  for (var i = 0; i < entryCount && pos < end; i++) {
    int itemId;
    if (version < 1) {
      if (pos + 2 > end) return;
      itemId = view.getUint16(pos);
      pos += 2;
    } else {
      if (pos + 4 > end) return;
      itemId = view.getUint32(pos);
      pos += 4;
    }
    if (pos >= end) return;
    final assocCount = b[pos++];
    final indices = out.putIfAbsent(itemId, () => <int>[]);
    for (var j = 0; j < assocCount; j++) {
      if (wideIndex) {
        if (pos + 2 > end) return;
        indices.add(view.getUint16(pos) & 0x7FFF);
        pos += 2;
      } else {
        if (pos >= end) return;
        indices.add(b[pos++] & 0x7F);
      }
    }
  }
}
