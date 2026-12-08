import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/providers/source_scoped_providers.dart';
import 'package:yomu/src/widgets/reader_chrome.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 服务端没返回尺寸时的兜底页面尺寸（比例接近实体漫画单页）。
const int kFallbackPageWidth = 1000;
const int kFallbackPageHeight = 1500;

/// 单页图片（含加载中/失败/重试）。
///
/// 翻页时**第一帧**必须已经有像素，否则用户看到的就是"闪一下黑"。
/// 字节取 provider 的值或仓库同步缓存；但字节就绪不保证 Image.memory 已解码。
/// 卷页交接时借用同一页的 decodedImage，在普通图片首帧返回前继续画现有像素。
///
/// 缓存里没有的页就**老老实实转圈**：这是"还没加载好"，不是内容本身。
/// 曾经试过"先继续画上一页"，反馈是"页码变了图没变，像 bug"——所以不要
/// 拿旧画面顶替，黑底 + 转圈反而是更准确的表达。
class ReaderPage extends ConsumerWidget {
  const ReaderPage({
    required this.sourceKey,
    required this.bookId,
    required this.pageIndex,
    required this.palette,
    this.virtualIndex,
    this.decodedImage,
    this.trimBorders = false,
    this.half = PageHalf.full,
    this.fit = BoxFit.contain,
    super.key,
  });

  /// 这本书所属的内容源；由阅读器显式下传，不再回退到当前激活源。
  final String sourceKey;

  final String bookId;

  /// 0 基**物理**页索引：决定取哪张图（宽图的两半取的是同一张）。
  final int pageIndex;

  /// 0 基虚拟页索引：只用于组件 key 与测试定位，让同一张宽图的左右两半
  /// 能各自拥有独立 key（贴纸动画与断言都需要区分它们）。
  final int? virtualIndex;

  final ReaderPalette palette;

  /// 是否按检测到的边框裁剪页图（UI-P3-10）。
  final bool trimBorders;

  /// 宽页自动切分时的水平半幅裁切（LMB-01）。
  final PageHalf half;

  /// 图片在容器内的缩放方式；条漫虚拟切片在纵向视图中用 `BoxFit.fill` 避免亚像素接缝。
  final BoxFit fit;

  /// 同一页已经解好的卷页位图，由 CurlSheets 持有；这里只借用，不释放。
  /// 字节缓存命中不等于 MemoryImage 的首帧已解码，交接时用它填补解码空窗。
  final ui.Image? decodedImage;

  Widget _decoded(ui.Image image) {
    if (half.isSplit) {
      return SizedBox.expand(
        child: CustomPaint(
          painter: _CropPainter(
            image: image,
            crop: BorderCrop.none,
            half: half,
          ),
        ),
      );
    }
    return RawImage(
      image: image,
      fit: fit,
      filterQuality: FilterQuality.medium,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = pageIndex + 1;
    // 组件 key 由「物理页下标 + 半幅」决定：同一张宽图的左右两半是两条独立的帧，
    // 半幅后缀让它们各有各的 key；`full` 时沿用裸 key，既有断言与黄金图保持不变。
    final keyIndex = pageIndex;
    final request = (sourceKey: sourceKey, bookId: bookId, page: page);
    final repo = ref.watch(readerRepositoryForSourceProvider(sourceKey));
    final async = ref.watch(readerPageImageProvider(request));

    // 同步问一句"这页的字节现在在不在内存里"：在就直接画第一帧。
    // 只等 provider 的话，autoDispose 的 provider 每换一页都会先给一次
    // AsyncLoading，那一帧就是用户看到的闪烁。
    final bytes = async.value ?? repo.cachedPageImage(bookId, page);
    final error = async.error;

    // 低精度缩略图优先占位：原图未就绪时先用 300px 缩略图快速显像，
    // 原图到达后在 `frameBuilder` 中无缝衔接直到首帧解码完成，不闪黑。
    final Uint8List? thumbBytes = bytes == null && decodedImage == null
        ? (repo.cachedPageThumbnail(bookId, page) ??
              ref.watch(readerPageThumbnailProvider(request)).value)
        : repo.cachedPageThumbnail(bookId, page);

    if (bytes != null) {
      final crop = trimBorders
          ? ref.watch(pageBorderCropProvider(request)).value
          : null;
      if (half.isSplit || (crop != null && !crop.isEmpty)) {
        return _CroppedPage(
          key: half.isSplit
              ? Key('reader-image-$keyIndex-${half.name}')
              : Key('reader-image-$keyIndex'),
          bytes: bytes,
          thumbBytes: thumbBytes != null && !identical(thumbBytes, bytes)
              ? thumbBytes
              : null,
          crop: crop ?? BorderCrop.none,
          half: half,
          decodedImage: decodedImage,
          palette: palette,
          onRetry: () => ref.invalidate(readerPageImageProvider(request)),
        );
      }
      return Image.memory(
        bytes,
        key: Key('reader-image-$keyIndex'),
        fit: fit,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        frameBuilder: (context, child, frame, synchronous) {
          if (frame != null) return child;
          final image = decodedImage;
          if (image != null) return _decoded(image);
          if (thumbBytes != null) {
            return Image.memory(
              thumbBytes,
              fit: fit,
              gaplessPlayback: true,
              filterQuality: FilterQuality.low,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            );
          }
          return child;
        },
        errorBuilder: (context, error, stack) =>
            _decodeFailed(ref: ref, request: request),
      );
    }
    final image = decodedImage;
    if (image != null) {
      return KeyedSubtree(
        key: half.isSplit
            ? Key('reader-image-$keyIndex-${half.name}')
            : Key('reader-image-$keyIndex'),
        child: _decoded(image),
      );
    }
    if (thumbBytes != null && error == null) {
      if (half.isSplit) {
        return _CroppedPage(
          key: Key('reader-thumb-preview-$keyIndex-${half.name}'),
          bytes: thumbBytes,
          crop: BorderCrop.none,
          half: half,
          palette: palette,
          onRetry: () => ref.invalidate(readerPageImageProvider(request)),
        );
      }
      return Image.memory(
        thumbBytes,
        key: Key('reader-thumb-preview-$keyIndex'),
        fit: fit,
        gaplessPlayback: true,
        filterQuality: FilterQuality.low,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    }
    if (error != null) {
      return Center(
        child: PageError(
          error: error,
          palette: palette,
          onRetry: () => ref.invalidate(readerPageImageProvider(request)),
        ),
      );
    }
    return Center(
      child: CircularProgressIndicator(
        key: Key('reader-page-loading-$keyIndex'),
        color: palette.onBackgroundMuted,
      ),
    );
  }

  /// 字节读到了但解码失败（损坏 / 非图片 / 超出设备上限）：给准确提示与重试，
  /// 而不是让 `Image.memory` 抛个红屏或留一个空白页。
  Widget _decodeFailed({required WidgetRef ref, required PageRequest request}) {
    return Center(
      child: PageError(
        error: const PageImageDecodeFailure(),
        palette: palette,
        onRetry: () => ref.invalidate(readerPageImageProvider(request)),
      ),
    );
  }
}

/// 按检测到的边框只画页图的中间区域（UI-P3-10）。
///
/// 用 `MemoryImage` 的 ImageStream 拿到已解码位图，再 `drawImageRect`：
/// 这样既能精确裁源矩形，又复用 Flutter 的图片缓存，不需要自己解一遍。
class _CroppedPage extends StatefulWidget {
  const _CroppedPage({
    required this.bytes,
    required this.crop,
    required this.palette,
    required this.onRetry,
    this.thumbBytes,
    this.half = PageHalf.full,
    this.decodedImage,
    super.key,
  });

  final Uint8List bytes;
  final Uint8List? thumbBytes;
  final BorderCrop crop;
  final PageHalf half;
  final ui.Image? decodedImage;
  final ReaderPalette palette;
  final VoidCallback onRetry;

  @override
  State<_CroppedPage> createState() => _CroppedPageState();
}

class _CroppedPageState extends State<_CroppedPage> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  ImageInfo? _imageInfo;
  bool _decodeFailed = false;
  bool _resolving = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stream == null) _resolveImage();
  }

  @override
  void didUpdateWidget(_CroppedPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes)) {
      _decodeFailed = false;
      _resolveImage();
    }
  }

  void _resolveImage() {
    _detachStream();
    final stream = MemoryImage(widget.bytes)
        .resolve(createLocalImageConfiguration(context));
    _stream = stream;
    final listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        if (!mounted || !identical(_stream, stream)) {
          info.dispose();
          return;
        }
        _replaceImageInfo(info);
        if (!synchronousCall && !_resolving) {
          setState(() {});
        }
      },
      onError: (Object error, StackTrace? stack) {
        if (!mounted || !identical(_stream, stream)) return;
        _replaceImageInfo(null);
        _decodeFailed = true;
        if (!_resolving) {
          setState(() {});
        }
      },
    );
    _listener = listener;
    _resolving = true;
    try {
      stream.addListener(listener);
    } finally {
      _resolving = false;
    }
  }

  void _replaceImageInfo(ImageInfo? next) {
    final old = _imageInfo;
    _imageInfo = next;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  void _detachStream() {
    final stream = _stream;
    final listener = _listener;
    _stream = null;
    _listener = null;
    if (stream != null && listener != null) {
      stream.removeListener(listener);
    }
  }

  @override
  void dispose() {
    _detachStream();
    final info = _imageInfo;
    _imageInfo = null;
    info?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _imageInfo?.image ?? widget.decodedImage;
    if (image == null) {
      if (_decodeFailed) {
        return Center(
          child: PageError(
            error: const PageImageDecodeFailure(),
            palette: widget.palette,
            onRetry: widget.onRetry,
          ),
        );
      }
      final fallbackThumb = widget.thumbBytes;
      if (fallbackThumb != null) {
        return _CroppedPage(
          bytes: fallbackThumb,
          crop: widget.crop,
          half: widget.half,
          palette: widget.palette,
          onRetry: widget.onRetry,
        );
      }
      return const SizedBox.shrink();
    }
    return SizedBox.expand(
      child: CustomPaint(
        painter: _CropPainter(
          image: image,
          crop: widget.crop,
          half: widget.half,
        ),
      ),
    );
  }
}

class _CropPainter extends CustomPainter {
  const _CropPainter({
    required this.image,
    required this.crop,
    this.half = PageHalf.full,
  });

  final ui.Image image;
  final BorderCrop crop;
  final PageHalf half;

  @override
  void paint(Canvas canvas, Size size) {
    final frac = half.horizontalFraction;
    final halfLeft = image.width * frac.left;
    final halfWidth = image.width * (frac.right - frac.left);
    final src = Rect.fromLTRB(
      halfLeft + halfWidth * crop.left,
      image.height * crop.top,
      halfLeft + halfWidth * (1 - crop.right),
      image.height * (1 - crop.bottom),
    );
    if (src.isEmpty || size.isEmpty) return;
    final fitted = applyBoxFit(BoxFit.contain, src.size, size);
    final dst = Alignment.center.inscribe(
      fitted.destination,
      Offset.zero & size,
    );
    canvas.drawImageRect(
      image,
      src,
      dst,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_CropPainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.crop != crop ||
      oldDelegate.half != half;
}
