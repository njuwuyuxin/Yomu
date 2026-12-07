import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:yomu/src/features/reader/reader_layout.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 把当前这一屏（虚拟页）解析为要写入相册的物理页顺序（1 基）。
///
/// 语义：
/// - 屏内只有 1 个物理页 → 单页输出（可能是宽图被拆开的其中一半，见 [cropHalf]）；
/// - 屏内有 2 个物理页（双页跨页）→ 按视觉顺序横向拼接；
/// - 屏内两个虚拟页来自**同一张宽图**（未开启切分 / 临时合页的双页模式）→ 单页输出。
///
/// 返回 `(pages, cropHalf)`：`cropHalf` 非空时表示只输出该物理页的一半，
/// 保存与分享都按这个半幅裁切，而不是把整张宽图当成一页。
({List<int> pages, PageHalf? cropHalf}) resolveScreenSaveTarget({
  required ReaderLayout layout,
  required bool rightToLeft,
}) {
  final physical = layout.physicalSpread;
  if (physical.isEmpty) return (pages: const <int>[], cropHalf: null);
  final half = layout.currentFrameHalf;
  if (physical.length == 1) {
    return (
      pages: <int>[physical.first + 1],
      cropHalf: half.isSplit ? half : null,
    );
  }
  final ordered = visualOrder(physical, rightToLeft: rightToLeft);
  return (pages: <int>[for (final index in ordered) index + 1], cropHalf: null);
}

/// 把单页字节按半幅裁成 PNG（宽幅合扫页拆开后的保存/分享）。
///
/// 只裁不缩放：输出宽度是原图的一半（奇数宽度由 [PageHalfX.effectiveWidth] 决定），
/// 高度保持不变，避免任何重采样带来的模糊。
Future<Uint8List> cropPageHalfPng(Uint8List bytes, PageHalf half) async {
  ui.Codec? codec;
  ui.Image? source;
  ui.Picture? picture;
  ui.Image? cropped;
  try {
    codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    source = frame.image;
    final fraction = half.horizontalFraction;
    final left = (source.width * fraction.left).round();
    final right = (source.width * fraction.right).round();
    final width = (right - left).clamp(1, source.width);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      source,
      ui.Rect.fromLTWH(
        left.toDouble(),
        0,
        width.toDouble(),
        source.height.toDouble(),
      ),
      ui.Rect.fromLTWH(0, 0, width.toDouble(), source.height.toDouble()),
      ui.Paint()
        ..isAntiAlias = false
        ..filterQuality = ui.FilterQuality.high,
    );
    picture = recorder.endRecording();
    cropped = await picture.toImage(width, source.height);
    final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) {
      throw const FormatException('Failed to encode cropped page');
    }
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    cropped?.dispose();
    picture?.dispose();
    source?.dispose();
    codec?.dispose();
  }
}
