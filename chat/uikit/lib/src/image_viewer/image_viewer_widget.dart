import 'package:app_ui/app_ui.dart';
import 'dart:async';
import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';

import 'package:tuikit_atomic_x/base_component/base_component.dart'
    hide IconButton;
import 'package:tencent_chat_uikit/src/video_player/video_player.dart';
import 'package:tencent_chat_uikit/src/video_player/video_player_widget.dart';
import 'package:flutter/material.dart';

import 'image_element.dart';

/// 普通消息使用本地文件，富文本使用已校验的HTTP(S)资源，二者共用缩放与浏览布局。
ImageProvider? _previewImageProvider(String path) {
  final uri = Uri.tryParse(path);
  if (uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty) {
    return CachedNetworkImageProvider(path);
  }
  return path.isNotEmpty && File(path).existsSync()
      ? FileImage(File(path))
      : null;
}

typedef EventHandler = void Function(
    Map<String, dynamic> eventData, Function(dynamic) callback);

/// 视频尚未落盘时提供下载入口，传输期间显示加载提示。
class _VideoDownloadButton extends StatelessWidget {
  final ImageElement element;

  /// 记录当前视频是否正在下载，以避免重复启动同一次下载。
  final bool isDownloading;

  final VoidCallback onDownloadTap;

  const _VideoDownloadButton({
    required this.element,
    required this.isDownloading,
    required this.onDownloadTap,
  });

  @override
  Widget build(BuildContext context) {
    final id = element.mediaId;
    return Semantics(
      identifier: 'tim.mediaViewer.download${id == null ? '' : '.$id'}',
      label: isDownloading ? '正在准备视频' : '下载',
      button: true,
      enabled: !isDownloading,
      child: GestureDetector(
        // 下载期间只显示进度，禁止重复发起传输。
        onTap: isDownloading ? null : onDownloadTap,
        child: isDownloading
            ? const AppVideoLoadingIndicator()
            : Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .6),
                  shape: BoxShape.circle,
                ),
                child: const Center(
                  child: Icon(
                    Icons.download,
                    color: Colors.white,
                    size: 40,
                  ),
                ),
              ),
      ),
    );
  }
}

/// 对本地或远端图片提供捏合缩放、双击缩放及关闭交互。
class _ImageItemView extends StatefulWidget {
  final ImageElement element;
  final VoidCallback onTap;
  final ValueChanged<bool>? onZoomChanged;

  const _ImageItemView({
    super.key,
    required this.element,
    required this.onTap,
    this.onZoomChanged,
  });

  @override
  State<_ImageItemView> createState() => _ImageItemViewState();
}

/// 管理单张图片的缩放动画与解码尺寸监听，销毁时释放图片流和动画资源。
class _ImageItemViewState extends State<_ImageItemView>
    with SingleTickerProviderStateMixin {
  late AnimationController _animationController;

  /// 用于获取图片原始比例的监听，必须随页面释放以免保留远端图片流。
  ImageStream? _sizeStream;
  ImageStreamListener? _sizeListener;

  /// 当前尝试的图片源，解码失败时与尺寸监听一起切换。
  ImageProvider? _imageProvider;

  // Current committed scale & offset (updated on gesture end / animation)
  //
  // 当前已提交的缩放比例和偏移量（在手势结束/动画更新时）
  double _scale = 1.0;
  Offset _offset = Offset.zero;

  // Whether currently zoomed in (for notifying parent)
  //
  // 是否当前已放大（用于通知父组件）
  bool _isZoomed = false;

  // Tracking values during an active gesture
  //
  // 在活动手势中跟踪的数值
  double _gestureStartScale = 1.0;
  Offset _gestureStartOffset = Offset.zero;
  Offset? _scaleStartFocalPoint;

  // Double tap
  //
  // 双击
  TapDownDetails? _doubleTapDetails;
  Size _viewportSize = Size.zero;

  // Actual image intrinsic size (loaded asynchronously)
  //
  // 实际图像的固有尺寸（异步加载）
  Size? _imageSize;

  // Animation
  double _animStartScale = 1.0;
  Offset _animStartOffset = Offset.zero;
  double _animEndScale = 1.0;
  Offset _animEndOffset = Offset.zero;

  static const double _doubleTapZoomScale = 2.5;
  static const double _maxScale = 5.0;
  static const double _minScale = 0.6;

  /// Elastic resistance factor for overscroll drag (0.0 ~ 1.0).
  /// Smaller = more resistance. 0.35 gives a natural rubber-band feel.
  ///
  /// 超出滚动拖动的弹性阻力系数（0.0 ~ 1.0）
  static const double _elasticFactor = 0.35;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
    )..addListener(_onAnimate);
    _loadImageSize();
  }

  /// 从实际图片来源读取固有尺寸，缩放边界不能假设远端资源存在于本地文件系统。
  void _loadImageSize([int candidate = 0]) {
    if (_sizeListener != null) _sizeStream?.removeListener(_sizeListener!);
    final paths = [
      widget.element.imagePath,
      ...widget.element.fallbackImagePaths
    ];
    ImageProvider? provider;
    while (candidate < paths.length && provider == null) {
      provider = _previewImageProvider(paths[candidate++]);
    }
    _imageProvider = provider;
    if (provider == null) return;
    _sizeStream = provider.resolve(const ImageConfiguration());
    _sizeListener = ImageStreamListener((ImageInfo info, bool _) {
      if (mounted) {
        setState(() {
          _imageSize = Size(
            info.image.width.toDouble(),
            info.image.height.toDouble(),
          );
        });
      }
      info.dispose();
    }, onError: (Object error, StackTrace? stackTrace) {
      // 下一个资源可能已在解码缓存中，延到当前图片流通知完毕再切换监听。
      scheduleMicrotask(() {
        if (!mounted) return;
        setState(() => _loadImageSize(candidate));
      });
    });
    _sizeStream!.addListener(_sizeListener!);
  }

  @override
  void dispose() {
    if (_sizeListener != null) _sizeStream?.removeListener(_sizeListener!);
    _animationController.dispose();
    super.dispose();
  }

  /// Notify parent when zoomed state changes
  ///
  /// 当缩放状态变化时通知父组件
  void _updateZoomState(bool zoomed) {
    if (_isZoomed != zoomed) {
      _isZoomed = zoomed;
      widget.onZoomChanged?.call(zoomed);
    }
  }

  // ─── Animation ───
  //
  // ─── 动画 ───

  void _onAnimate() {
    final t = Curves.easeInOut.transform(_animationController.value);
    final newScale = _animStartScale + (_animEndScale - _animStartScale) * t;
    setState(() {
      _scale = newScale;
      _offset = Offset.lerp(Offset(_animStartOffset.dx, _animStartOffset.dy),
          Offset(_animEndOffset.dx, _animEndOffset.dy), t)!;
    });
    _updateZoomState(newScale > 1.01);
  }

  void _animateTo(double targetScale, Offset targetOffset) {
    _animStartScale = _scale;
    _animStartOffset = _offset;
    _animEndScale = targetScale;
    _animEndOffset = targetOffset;
    _animationController.forward(from: 0);
  }

  // ─── Offset clamping ───
  //
  // ─── 偏移量限制 ───

  /// Compute the fitted image size under BoxFit.contain.
  /// Returns the actual display size of the image at scale=1.0 within the viewport.
  ///
  /// 计算 BoxFit.contain 下的适配图像尺寸。返回图像在 scale=1.0 时在视口中的实际显示大小。
  Size _fittedImageSize() {
    if (_imageSize == null || _viewportSize == Size.zero) {
      // Fallback: assume image fills viewport
      //
      // 后备方案：假设图像填满视口
      return _viewportSize;
    }
    final double imgW = _imageSize!.width;
    final double imgH = _imageSize!.height;
    final double viewW = _viewportSize.width;
    final double viewH = _viewportSize.height;
    final double scaleX = viewW / imgW;
    final double scaleY = viewH / imgH;
    final double fitScale = scaleX < scaleY ? scaleX : scaleY;
    return Size(imgW * fitScale, imgH * fitScale);
  }

  /// Hard clamp: offset so the scaled image never leaves the viewport.
  /// Uses the actual fitted image size (BoxFit.contain) for correct boundary calculation.
  ///
  /// The Transform scales a viewport-sized container. The image (BoxFit.contain)
  /// is centered inside that container. So after scaling, the image occupies
  /// `fitted * scale` pixels, centered inside a `viewport * scale` box.
  /// The offset we apply is a translate on that box. We need to ensure the
  /// **image edges** (not the box edges) never recede into the viewport.
  ///
  /// - scale <= 1.0: image is centered, offset forced to center position.
  /// - scale > 1.0: for each axis, if scaled content > viewport → clamp so
  ///                image edges stay outside viewport edges;
  ///                if scaled content <= viewport → center on that axis.
  ///
  /// 硬性限制：偏移量确保缩放后的图像永远不会离开视口。使用实际适配的图像尺寸（BoxFit.contain）来正确计算边界。
  ///
  /// Transform 对一个视口大小的容器进行缩放。图像（BoxFit.contain）居中在该容器内。因此缩放后，图像占据 `fitted * scale` 像素，居中在 `viewport *
  /// scale` 的盒子内。我们应用的偏移量是作用在该盒子上的平移。我们需要确保**图像边缘**（而不是盒子边缘）永远不会退回到视口内。
  ///
  /// - scale <= 1.0：图像居中，偏移量强制为居中位置。- scale > 1.0：对于每个轴，如果缩放后的内容大于视口 → 限制以保证
  Offset _clampOffset(Offset offset, double scale) {
    if (_viewportSize == Size.zero) return offset;
    final double viewW = _viewportSize.width;
    final double viewH = _viewportSize.height;

    if (scale <= 1.0) {
      // Center the scaled-down image
      //
      // 将缩小的图像居中
      return Offset(
        (viewW - viewW * scale) / 2,
        (viewH - viewH * scale) / 2,
      );
    }

    // Use actual fitted image dimensions
    //
    // 使用实际适配的图像尺寸
    final fitted = _fittedImageSize();
    final double contentW = fitted.width * scale;
    final double contentH = fitted.height * scale;

    // The scaled container is viewport * scale.
    // The image is centered inside it, so the image starts at
    // (scaledBox - content) / 2 within the scaled box.
    // In viewport coordinates the image's top-left is at:
    //   imageLeft = offset.dx + (scaledBoxW - contentW) / 2
    //   imageTop  = offset.dy + (scaledBoxH - contentH) / 2
    // We want:
    //   imageLeft <= 0          (image left edge at or left of viewport left)
    //   imageLeft + contentW >= viewW  (image right edge at or right of viewport right)
    // Which gives:
    //   offset.dx <= -(scaledBoxW - contentW) / 2
    //   offset.dx >= viewW - contentW - (scaledBoxW - contentW) / 2
    // Simplify:
    //   let padX = (scaledBoxW - contentW) / 2
    //   maxDx = -padX
    //   minDx = viewW - contentW - padX = -(contentW - viewW) - padX
    //
    // 缩放后的容器是视口 * 缩放比例。图片在里面居中，所以图片在缩放后的容器中的起始位置是 (scaledBox - content) / 2。在视口坐标下，图片的左上角位置是：
    //
    // 我们希望：imageLeft <= 0（图片左边缘在视口左边缘或更左） imageLeft + contentW >= viewW（图片右边缘在视口右边缘或更右） 这给出：offset.dx <=
    // -(scaledBoxW - contentW) / 2 offset.dx >= viewW - contentW - (scaledBoxW - contentW) / 2

    double dx;
    double dy;

    // Horizontal axis
    //
    // 水平方向
    if (contentW > viewW) {
      final double scaledBoxW = viewW * scale;
      final double padX = (scaledBoxW - contentW) / 2;
      final double maxDx = -padX;
      final double minDx = -(contentW - viewW) - padX;
      dx = offset.dx.clamp(minDx, maxDx);
    } else {
      // Image narrower than or equal to viewport after scaling: center horizontally
      //
      // 图片缩放后比视口窄或一样宽：水平居中
      final double scaledBoxW = viewW * scale;
      dx = (viewW - scaledBoxW) / 2;
    }

    // Vertical axis
    //
    // 垂直方向
    if (contentH > viewH) {
      final double scaledBoxH = viewH * scale;
      final double padY = (scaledBoxH - contentH) / 2;
      final double maxDy = -padY;
      final double minDy = -(contentH - viewH) - padY;
      dy = offset.dy.clamp(minDy, maxDy);
    } else {
      // Image shorter than viewport after scaling: center vertically
      //
      // 图片缩放后比视口矮：垂直居中
      final double scaledBoxH = viewH * scale;
      dy = (viewH - scaledBoxH) / 2;
    }

    return Offset(dx, dy);
  }

  /// Elastic offset: allows overscroll with rubber-band resistance.
  /// Returns the raw offset with elastic damping applied to the out-of-bounds portion.
  /// The boundary calculation must mirror [_clampOffset] exactly.
  ///
  /// 弹性偏移：允许带弹性阻力的超滚动。返回对越界部分应用弹性阻尼后的原始偏移。边界计算必须与 [_clampOffset] 完全一致。
  Offset _elasticOffset(Offset rawOffset, double scale) {
    if (_viewportSize == Size.zero || scale <= 1.0) {
      return _clampOffset(rawOffset, scale);
    }

    final double viewW = _viewportSize.width;
    final double viewH = _viewportSize.height;
    final fitted = _fittedImageSize();
    final double contentW = fitted.width * scale;
    final double contentH = fitted.height * scale;

    double dx = rawOffset.dx;
    double dy = rawOffset.dy;

    // Horizontal axis
    //
    // 水平轴
    if (contentW > viewW) {
      final double scaledBoxW = viewW * scale;
      final double padX = (scaledBoxW - contentW) / 2;
      final double maxDx = -padX;
      final double minDx = -(contentW - viewW) - padX;
      if (dx < minDx) {
        dx = minDx + (dx - minDx) * _elasticFactor;
      } else if (dx > maxDx) {
        dx = maxDx + (dx - maxDx) * _elasticFactor;
      }
    } else {
      // Content narrower than viewport: center with elastic
      //
      // 内容比视口窄：居中并带弹性
      final double scaledBoxW = viewW * scale;
      final double center = (viewW - scaledBoxW) / 2;
      if (dx != center) {
        dx = center + (dx - center) * _elasticFactor;
      }
    }

    // Vertical axis
    //
    // 垂直轴
    if (contentH > viewH) {
      final double scaledBoxH = viewH * scale;
      final double padY = (scaledBoxH - contentH) / 2;
      final double maxDy = -padY;
      final double minDy = -(contentH - viewH) - padY;
      if (dy < minDy) {
        dy = minDy + (dy - minDy) * _elasticFactor;
      } else if (dy > maxDy) {
        dy = maxDy + (dy - maxDy) * _elasticFactor;
      }
    } else {
      // Content shorter than viewport: center with elastic
      //
      // 内容比视口短：居中并带弹性
      final double scaledBoxH = viewH * scale;
      final double center = (viewH - scaledBoxH) / 2;
      if (dy != center) {
        dy = center + (dy - center) * _elasticFactor;
      }
    }

    return Offset(dx, dy);
  }

  // ─── Gesture handlers ───
  //
  // ─── 手势处理器 ───

  void _onScaleStart(ScaleStartDetails details) {
    _animationController.stop();
    _gestureStartScale = _scale;
    _gestureStartOffset = _offset;
    _scaleStartFocalPoint = details.focalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    setState(() {
      // New scale
      //
      // 新缩放
      double newScale =
          (_gestureStartScale * details.scale).clamp(_minScale, _maxScale);

      if (_scaleStartFocalPoint == null) return;

      if (details.scale == 1.0 && _gestureStartScale <= 1.0) {
        // Single-finger pan at original size → do nothing (no pan allowed)
        //
        // 单指平移在原始大小下 → 不做任何操作（不允许平移）
        return;
      }

      // Focal point delta for panning
      //
      // 平移的焦点点增量
      final Offset focalDelta = details.focalPoint - _scaleStartFocalPoint!;

      Offset newOffset;
      if (details.pointerCount >= 2) {
        // Pinch: scale around the focal point on screen
        //
        // 捏合手势：围绕屏幕上的焦点进行缩放
        final double scaleChange = newScale / _gestureStartScale;
        newOffset = Offset(
          _scaleStartFocalPoint!.dx -
              (_scaleStartFocalPoint!.dx - _gestureStartOffset.dx) *
                  scaleChange +
              focalDelta.dx,
          _scaleStartFocalPoint!.dy -
              (_scaleStartFocalPoint!.dy - _gestureStartOffset.dy) *
                  scaleChange +
              focalDelta.dy,
        );
        // Pinch zoom: hard clamp (no elastic needed)
        //
        // 捏合缩放：硬限制（不需要弹性）
        _scale = newScale;
        _offset = _clampOffset(newOffset, newScale);
      } else {
        // Single-finger pan (only when zoomed in)
        //
        // 单指平移（仅在放大时）
        newOffset = _gestureStartOffset + focalDelta;
        _scale = newScale;
        // Allow elastic overscroll on single-finger drag when zoomed in
        //
        // 放大时单指拖动允许弹性超滚动
        _offset = _elasticOffset(newOffset, newScale);
      }

      _updateZoomState(newScale > 1.01);
    });
  }

  void _onScaleEnd(ScaleEndDetails details) {
    if (_scale < 1.0) {
      // Snap back to original size, centered
      //
      // 弹回到原始大小并居中
      _animateTo(1.0, Offset.zero);
      _updateZoomState(false);
    } else if (_scale <= 1.01) {
      // Ensure offset is zero at original scale
      //
      // 确保在原始缩放下偏移为零
      if (_offset != Offset.zero) {
        _animateTo(1.0, Offset.zero);
      }
      _updateZoomState(false);
    } else {
      // Zoomed in: always snap back to clamped position.
      // Use distance threshold instead of exact equality to handle floating-point
      // precision issues from elastic offset calculations.
      //
      // 放大时：总是回弹到限制位置。使用距离阈值而不是精确相等来处理弹性偏移计算中的浮点精度问题。
      final clamped = _clampOffset(_offset, _scale);
      final double dist = (_offset - clamped).distance;
      if (dist > 0.5) {
        _animateTo(_scale, clamped);
      }
    }
  }

  // ─── Double tap ───
  //
  // ─── 双击 ───

  void _handleDoubleTap() {
    if (_scale > 1.0 + 0.1) {
      // Currently zoomed in → reset to original
      //
      // 当前已放大 → 重置为原始状态
      _animateTo(1.0, Offset.zero);
      _updateZoomState(false);
    } else {
      // Zoom to 2.5x at tap position
      //
      // 在点击位置放大到2.5倍
      final position = _doubleTapDetails?.localPosition ?? Offset.zero;
      const double targetScale = _doubleTapZoomScale;

      // Calculate offset so the tapped point stays in the same position
      //
      // 计算偏移，使点击点保持在同一位置
      Offset targetOffset = Offset(
        position.dx - position.dx * targetScale,
        position.dy - position.dy * targetScale,
      );
      targetOffset = _clampOffset(targetOffset, targetScale);

      _animateTo(targetScale, targetOffset);
      _updateZoomState(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
        return ClipRect(
          child: GestureDetector(
            onScaleStart: _onScaleStart,
            onScaleUpdate: _onScaleUpdate,
            onScaleEnd: _onScaleEnd,
            onDoubleTapDown: (details) {
              _doubleTapDetails = details;
            },
            onDoubleTap: _handleDoubleTap,
            // 单点由手势识别器与缩放、拖动区分，任意缩放比例都可关闭。
            onTap: widget.onTap,
            child: Container(
              width: constraints.maxWidth,
              height: constraints.maxHeight,
              color: Colors.transparent, // Ensure hit testing works
              child: Transform(
                transform: Matrix4.identity()
                  // ignore: deprecated_member_use
                  ..translate(_offset.dx, _offset.dy)
                  // ignore: deprecated_member_use
                  ..scale(_scale),
                child: _buildImage(),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildImage() {
    final provider = _imageProvider;
    if (provider != null) {
      return Image(
        image: provider,
        fit: BoxFit.contain,
        frameBuilder: (context, child, frame, synchronous) =>
            frame != null || synchronous
                ? child
                : const Center(child: CircularProgressIndicator()),
        errorBuilder: (context, error, stackTrace) => _buildErrorImage(),
      );
    } else {
      return _buildErrorImage();
    }
  }

  Widget _buildErrorImage() {
    return Container(
      color: Colors.grey.withOpacity(0.3),
      child: const Center(
        child: Icon(
          Icons.image,
          color: Colors.grey,
          size: 80,
        ),
      ),
    );
  }
}

/// 视频路径就绪后进入本地播放器，缺少文件时使用缩略图及下载入口。
class _VideoItemView extends StatelessWidget {
  /// 搜索入口为右下快捷操作保留独立空间。
  final bool compactControls;
  final ImageElement element;

  /// 来自消息缓存或当前预览的下载结果，非空即可加载播放器。
  final String? videoPath;

  /// 本地缓存查询期间仅保留封面，统一由播放器显示打开视频时的加载提示。
  final bool isCheckingCache;

  /// 已发起手动下载，视频传输完成前锁定下载入口。
  final bool isDownloading;

  /// 横滑保留相邻媒体时，用当前页控制视频是否继续播放。
  final bool isCurrentPage;
  final VoidCallback onDownloadTap;
  final VoidCallback onClose;

  const _VideoItemView({
    required this.element,
    required this.videoPath,
    required this.isCheckingCache,
    required this.isDownloading,
    required this.isCurrentPage,
    required this.onDownloadTap,
    required this.onClose,
    required this.compactControls,
  });

  @override
  Widget build(BuildContext context) {
    if (videoPath == null) {
      return _buildThumbnailWithButton();
    }

    // 视频下载后沿用单独消息的本地播放器，封面仍可使用远端资源。
    final remoteThumbnail =
        _previewImageProvider(element.imagePath) is CachedNetworkImageProvider;
    return VideoPlayerWidget(
      key: ValueKey((element.resourceKey, videoPath)),
      video: VideoData(
        localPath: videoPath,
        snapshotLocalPath: remoteThumbnail ? null : element.imagePath,
        snapshotUrl: remoteThumbnail ? element.imagePath : null,
      ),
      onClose: onClose,
      showCloseButton: !compactControls,
      compactControls: compactControls,
      isActive: isCurrentPage,
      autoPlay: true,
    );
  }

  Widget _buildThumbnailWithButton() {
    // 缓存查询很快且不传输视频，避免先显示一个加载环，再切换到播放器的加载环。
    if (isCheckingCache) {
      return ColoredBox(
        color: Colors.black,
        child: Center(child: _buildThumbnail()),
      );
    }
    return GestureDetector(
      onTap: () {
        if (!isDownloading) {
          onDownloadTap();
        }
      },
      child: Container(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(child: _buildThumbnail()),
            Center(
              child: _VideoDownloadButton(
                element: element,
                isDownloading: isDownloading,
                onDownloadTap: onDownloadTap,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildThumbnail() {
    final provider = _previewImageProvider(element.imagePath);
    if (provider != null) {
      return Image(
        image: provider,
        fit: BoxFit.contain,
        errorBuilder: (context, error, stackTrace) => _buildErrorImage(),
      );
    } else {
      return _buildErrorImage();
    }
  }

  Widget _buildErrorImage() {
    return Container(
      color: Colors.black,
      child: const Center(
        child: Icon(
          Icons.videocam,
          color: Colors.grey,
          size: 80,
        ),
      ),
    );
  }
}

class _LoadingIndicatorView extends StatelessWidget {
  final bool isShowing;

  const _LoadingIndicatorView({required this.isShowing});

  @override
  Widget build(BuildContext context) {
    if (!isShowing) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.7),
        borderRadius: BorderRadius.circular(12),
      ),
      child: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 30,
            height: 30,
            child: CircularProgressIndicator(
              valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
              strokeWidth: 2,
            ),
          ),
          SizedBox(height: 12),
          Text(
            'loading...',
            style: TextStyle(
              color: Colors.white,
              fontSize: 16,
            ),
          ),
        ],
      ),
    );
  }
}

/// 普通媒体和富文本媒体共用的全屏预览，提供缩放、分页、视频下载与播放。
class ImageViewerWidget extends StatefulWidget {
  /// 按浏览顺序排列的媒体，支持本地文件和已校验的远端封面。
  final List<ImageElement> imageElements;

  /// 首次打开的位置，由调用方保证位于媒体列表范围内。
  final int initialIndex;

  /// 通知宿主分页结果，保存和定位始终使用当前展示项。
  final ValueChanged<int>? onIndexChanged;

  /// 由调用方处理历史分页和视频下载，完成后交还预览器更新当前媒体。
  final EventHandler onEventTriggered;

  /// 当前页缺少视频路径时查询本机缓存；没有缓存才提供下载入口。
  final Future<String?> Function(ImageElement)? findCachedVideo;

  /// 预览打开后逐次补全当前资源和相邻媒体，已有图片可先展示。
  final Stream<List<ImageElement>>? imageUpdates;

  /// 浮层预览由调用方关闭当前浮层；不传时保留原页面路由返回行为。
  final VoidCallback? onClose;

  /// 搜索预览为图片操作栏留出空间，视频使用紧凑控制条。
  final bool reserveActionBar;

  /// 由当前页的媒体生成操作栏，分页更新后取稳定身份对应的展示项。
  final Widget? Function(BuildContext, ImageElement)? actionBarBuilder;

  /// 会话在边缘继续分页，即使当前窗口只有一张图。
  final bool loadMoreOnOverscroll;

  const ImageViewerWidget({
    Key? key,
    required this.imageElements,
    this.initialIndex = 0,
    this.onIndexChanged,
    required this.onEventTriggered,
    this.findCachedVideo,
    this.imageUpdates,
    this.onClose,
    this.reserveActionBar = false,
    this.actionBarBuilder,
    this.loadMoreOnOverscroll = false,
  }) : super(key: key);

  @override
  State<ImageViewerWidget> createState() => _ImageViewerWidgetState();
}

/// 管理预览页切换与媒体加载，关闭后忽略迟到的异步结果。
class _ImageViewerWidgetState extends State<ImageViewerWidget> {
  late List<ImageElement> _imageElements;
  late int _currentIndex;
  late int _previousIndex;
  late PageController _pageController;

  bool _isLoadingOlder = false;
  bool _isLoadingNewer = false;

  /// 更早的历史已耗尽时，向前越界只提示到达边缘。
  bool _hasMoreOlder = true;

  /// 更新的历史已耗尽时，向后越界只提示到达边缘。
  bool _hasMoreNewer = true;

  bool _isUpdatingData = false;

  /// 当前图片缺少预览资源或边缘分页耗时较长时，显示预览层的加载提示。
  bool _showLoadingIndicator = false;
  Timer? _loadingTimer;

  /// 所属预览关闭时停止接收媒体结果，避免回填到已销毁的页面。
  StreamSubscription<List<ImageElement>>? _imageUpdatesSubscription;

  /// 当前正在下载的媒体标识，不同视频不能因封面相同而共享下载状态。
  final Set<String> _downloadingVideoElements = {};

  /// 以媒体标识保存查询及下载结果，避免历史分页替换列表后丢失本地视频路径。
  final _videoCache = <String, ({bool checking, String? path})>{};

  Timer? _overscrollToastTimer;
  DateTime? _lastOverscrollTime;

  /// Whether the current image is zoomed in (scale > 1.0).
  /// When true, PageView scrolling is disabled so the user can pan the image.
  ///
  /// 当前图片是否已放大（缩放 > 1.0）。为真时禁用 PageView 滚动，以便用户平移图片。
  bool _isImageZoomed = false;

  @override
  void initState() {
    super.initState();
    _imageElements = List.from(widget.imageElements);
    _currentIndex = widget.initialIndex.clamp(0, _imageElements.length - 1);
    _previousIndex = _currentIndex;
    _pageController = PageController(initialPage: _currentIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_checkCurrentVideoCache());
    });
    if (widget.imageUpdates case final updates?) {
      // 相邻媒体在后台补齐；当前图片已有资源时由图片组件自行处理解码状态。
      final initial = _imageElements[_currentIndex];
      _showLoadingIndicator = initial.isImage &&
          initial.imagePath.isEmpty &&
          initial.fallbackImagePaths.isEmpty;
      // 先让分页控制器连到首帧，缓存立即返回时也能正确定位到选中照片。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _subscribeToImageUpdates(updates);
      });
    }
  }

  @override
  void dispose() {
    unawaited(_imageUpdatesSubscription?.cancel());
    _pageController.dispose();
    _loadingTimer?.cancel();
    _overscrollToastTimer?.cancel();
    super.dispose();
  }

  /// 资源窗口扩充时按原媒体标识保留浏览位置，失败仍可关闭预览。
  void _subscribeToImageUpdates(Stream<List<ImageElement>> updates) {
    _imageUpdatesSubscription = updates.listen((elements) {
      if (!mounted) return;
      setState(() => _showLoadingIndicator = false);
      if (elements.isNotEmpty) _updateImageElements(elements, false);
    }, onError: (Object _, StackTrace __) {
      if (mounted) setState(() => _showLoadingIndicator = false);
    });
  }

  /// 关闭当前媒体承载容器，浮层模式不弹出下方仍持有转发草稿的页面。
  void _onImageTap() {
    final close = widget.onClose;
    if (close != null) {
      close();
    } else {
      Navigator.of(context).pop();
    }
  }

  void _onLoadMore(
      bool isOlder, Function(List<ImageElement>, bool) completion) {
    widget.onEventTriggered({
      'event': 'onLoadMore',
      'param': {'isOlder': isOlder}
    }, (result) {
      if (result is Map<String, dynamic>) {
        final elements = (result['elements'] as List).cast<ImageElement>();
        final hasMoreData = result['hasMoreData'] as bool;
        completion(elements, hasMoreData);
      } else {
        completion([], false);
      }
    });
  }

  /// 普通消息传递本地封面路径，富文本额外传递资源标识，由各自调用方解析下载。
  void _onDownloadVideo(ImageElement element, Function(String?) completion) {
    widget.onEventTriggered({
      'event': 'onDownloadVideo',
      'param': {'path': element.imagePath, 'mediaId': element.mediaId}
    }, (result) {
      if (result is List && result.isNotEmpty) {
        completion(result.first as String?);
      } else {
        completion(null);
      }
    });
  }

  void _handleIndexChange(int newIndex) {
    _checkIfLoadMore(newIndex, _previousIndex);
    _previousIndex = newIndex;
  }

  /// 媒体窗口插入旧图会重定位页码，按实际滚动位置同步当前工具栏和播放器。
  void _syncVisiblePage(PageMetrics metrics) {
    final index = metrics.page?.round();
    if (_isUpdatingData ||
        index == null ||
        index == _currentIndex ||
        index < 0 ||
        index >= _imageElements.length) {
      return;
    }
    setState(() {
      _currentIndex = index;
      _isImageZoomed = false;
    });
    _handleIndexChange(index);
    unawaited(_checkCurrentVideoCache());
    widget.onIndexChanged?.call(index);
  }

  void _checkIfLoadMore(int newIndex, int previousIndex) {
    const preloadThreshold = 1;
    final isSwipingLeft = newIndex < previousIndex;
    final isSwipingRight = newIndex > previousIndex;

    if (newIndex < preloadThreshold && isSwipingLeft) {
      _requestMore(true);
    } else if (newIndex >= (_imageElements.length - preloadThreshold) &&
        isSwipingRight) {
      _requestMore(false);
    }
  }

  /// 到达边缘和越界滑动共享同一方向的请求，翻页前保留当前图片。
  void _requestMore(bool isOlder) {
    if (isOlder ? _isLoadingOlder : _isLoadingNewer) return;
    if (widget.loadMoreOnOverscroll &&
        !(isOlder ? _hasMoreOlder : _hasMoreNewer)) {
      return;
    }
    if (isOlder) {
      _isLoadingOlder = true;
    } else {
      _isLoadingNewer = true;
    }
    _startLoadingTimer();
    _onLoadMore(isOlder, (elements, hasMore) {
      _handleLoadMoreResponse(elements, isOlder, hasMore);
    });
  }

  void _handleLoadMoreResponse(
      List<ImageElement> newElementsData, bool isOlder, bool hasMore) {
    if (!mounted) return;
    _cancelLoadingTimer();

    final newElements = newElementsData;

    if (newElements.isNotEmpty) {
      _updateImageElements(newElements, isOlder);
    }

    setState(() {
      if (isOlder) {
        _isLoadingOlder = false;
        _hasMoreOlder = hasMore;
      } else {
        _isLoadingNewer = false;
        _hasMoreNewer = hasMore;
      }
    });
  }

  /// 替换媒体窗口时继续展示原来选中的资源。
  void _updateImageElements(List<ImageElement> newElements, bool isOlder) {
    setState(() {
      _isUpdatingData = true;
    });

    setState(() {
      // 原图可能替换缩略图，使用稳定标识匹配而非比较文件路径。
      final currentElement = _imageElements[_currentIndex];
      final currentElementSignature = _getElementSignature(currentElement);

      _imageElements = newElements;

      final newIndex = _findElementIndex(newElements, currentElementSignature);
      if (newIndex != -1) {
        _currentIndex = newIndex;
        debugPrint('new position: $newIndex');
      } else {
        _currentIndex = _currentIndex.clamp(0, _imageElements.length - 1);
        debugPrint('not found，use _currentIndex: $_currentIndex');
      }

      // 窗口补全会改变当前媒体序号，程序定位不应当作用户滑动触发分页。
      _previousIndex = _currentIndex;
      _pageController.jumpToPage(_currentIndex);

      _isUpdatingData = false;
    });
    unawaited(_checkCurrentVideoCache());
  }

  /// 进入或滑到视频时仅读取磁盘缓存，关闭后忽略查询结果。
  Future<void> _checkCurrentVideoCache() async {
    final element = _imageElements[_currentIndex];
    final lookup = widget.findCachedVideo;
    final key = element.resourceKey;
    if (lookup == null ||
        !_needsVideoCacheCheck(element) ||
        _videoCache.containsKey(key)) {
      return;
    }
    _videoCache[key] = (checking: true, path: null);
    String? path;
    try {
      path = await lookup(element);
    } on Object {
      // 查询失败仍允许手动下载，无需在预览刚打开时弹出下载失败提示。
    }
    if (!mounted) return;
    setState(() => _videoCache[key] = (
          checking: false,
          path: path?.isNotEmpty == true ? path : null,
        ));
  }

  /// SDK 视频已在消息窗口解析本地路径，只有富文本视频需要宿主查询。
  bool _needsVideoCacheCheck(ImageElement element) =>
      element.isVideo &&
      !element.hasVideoFile &&
      (element.mediaId?.startsWith('rich:') ?? false);

  String _getElementSignature(ImageElement element) {
    return element.mediaId ??
        '${element.type}_${element.imagePath}_${element.videoPath ?? ""}';
  }

  int _findElementIndex(List<ImageElement> elements, String signature) {
    for (int i = 0; i < elements.length; i++) {
      final elementSignature = _getElementSignature(elements[i]);
      if (elementSignature == signature) {
        return i;
      }
    }
    return -1;
  }

  void _startLoadingTimer() {
    _cancelLoadingTimer();
    _loadingTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        setState(() {
          _showLoadingIndicator = true;
        });
      }
    });
  }

  void _cancelLoadingTimer() {
    _loadingTimer?.cancel();
    _loadingTimer = null;
    setState(() {
      _showLoadingIndicator = false;
    });
  }

  void _showNoMoreDataToastWithDebounce() {
    final now = DateTime.now();

    if (_lastOverscrollTime != null &&
        now.difference(_lastOverscrollTime!).inMilliseconds < 1000) {
      return;
    }

    _lastOverscrollTime = now;

    _overscrollToastTimer?.cancel();

    _overscrollToastTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted) {
        AppLocalizedText atomicLocalizations = AppLocalization.of(context);
        Toast.info(context, atomicLocalizations.noMore);
      }
    });
  }

  /// 合并同一媒体的下载交互，失败恢复入口，关闭后的迟到结果不再更新页面。
  /// 正文和富文本视频共用下载态；只有文件可用后才交给播放器。
  void _downloadVideo(ImageElement element) {
    if (!element.isVideo ||
        element.hasVideoFile ||
        _videoCache[element.resourceKey]?.path != null ||
        _downloadingVideoElements.contains(element.resourceKey)) {
      return;
    }

    setState(() {
      _downloadingVideoElements.add(element.resourceKey);
    });

    _onDownloadVideo(element, (videoPath) async {
      final playable = await canPlayLocalVideo(videoPath);
      if (!mounted) return;
      setState(() {
        _downloadingVideoElements.remove(element.resourceKey);
        if (playable) {
          _videoCache[element.resourceKey] = (checking: false, path: videoPath);
        }
      });

      if (!playable) {
        Toast.error(context, '视频下载失败，请重试');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final actionBar = widget.actionBarBuilder?.call(
        context, _imageElements[_currentIndex]);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_isUpdatingData && _currentIndex < _imageElements.length)
            _buildMediaItem(_imageElements[_currentIndex], _currentIndex)
          else
            NotificationListener<ScrollNotification>(
              onNotification: (ScrollNotification notification) {
                // 插入历史后 PageView 的上次回调页码可能过期，读取视口已到达的页。
                if (notification is ScrollUpdateNotification &&
                    notification.depth == 0 &&
                    notification.metrics is PageMetrics) {
                  _syncVisiblePage(notification.metrics as PageMetrics);
                }
                if (notification is OverscrollNotification &&
                    notification.depth == 0) {
                  // 列表更新可能重定位页码，边界以当前滚动位置判断。
                  final isAtStart = notification.metrics.extentBefore == 0 &&
                      notification.overscroll < 0;
                  final isAtEnd = notification.metrics.extentAfter == 0 &&
                      notification.overscroll > 0;

                  if (isAtStart || isAtEnd) {
                    final hasMore = isAtStart ? _hasMoreOlder : _hasMoreNewer;
                    if (widget.loadMoreOnOverscroll && hasMore) {
                      _requestMore(isAtStart);
                    } else {
                      _showNoMoreDataToastWithDebounce();
                    }
                  }
                }
                return false;
              },
              child: PageView.builder(
                controller: _pageController,
                itemCount: _imageElements.length,
                // 历史补齐可能把当前视频移到新下标，沿用原页面状态和原生播放器。
                findChildIndexCallback: (key) {
                  if (key is! ValueKey<String>) return null;
                  final index = _imageElements.indexWhere(
                    (element) => element.mediaId == key.value,
                  );
                  return index < 0 ? null : index;
                },
                physics: _isImageZoomed
                    ? const NeverScrollableScrollPhysics()
                    : widget.loadMoreOnOverscroll
                        ? const PageScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(
                              parent: ClampingScrollPhysics(),
                            ),
                          )
                        : const PageScrollPhysics(),
                itemBuilder: (context, index) {
                  final element = _imageElements[index];
                  final item = _buildMediaItem(element, index);
                  final id = element.mediaId;
                  return id == null
                      ? item
                      : KeyedSubtree(key: ValueKey(id), child: item);
                },
              ),
            ),

          // Loading indicator
          //
          // 加载指示器
          Center(
            child: _LoadingIndicatorView(isShowing: _showLoadingIndicator),
          ),
          // 工具栏叠在页面底部，切换图片时重建动作，避免使用上一张图。
          if (actionBar != null)
            Positioned(right: 16, bottom: 64, child: actionBar),
        ],
      ),
    );
  }

  Widget _buildMediaItem(ImageElement element, int index) {
    final isCurrentPage = index == _currentIndex;

    if (element.isImage) {
      final image = Semantics(
        // 只标记当前图片的关闭手势，避免预加载的相邻页出现重复标识。
        identifier: isCurrentPage ? 'tim.image_viewer.dismiss' : null,
        child: _ImageItemView(
          key: ValueKey(element),
          element: element,
          onTap: _onImageTap,
          onZoomChanged: (isZoomed) {
            if (index != _currentIndex) return;
            if (_isImageZoomed != isZoomed) {
              setState(() {
                _isImageZoomed = isZoomed;
              });
            }
          },
        ),
      );
      if (!widget.reserveActionBar && widget.actionBarBuilder == null) {
        return image;
      }
      return Column(
        children: [
          Expanded(child: image),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _onImageTap,
            child: SizedBox(
              width: double.infinity,
              // 会话和搜索共用预览保留区，系统栏变化时继续避开底部安全区。
              height: MediaQuery.paddingOf(context)
                      .bottom
                      .clamp(34.0, double.infinity) +
                  4,
            ),
          ),
        ],
      );
    } else if (element.isVideo) {
      final cached = _videoCache[element.resourceKey];
      return _VideoItemView(
        element: element,
        videoPath: element.videoPath?.isNotEmpty == true
            ? element.videoPath
            : cached?.path,
        isCheckingCache: isCurrentPage &&
            widget.findCachedVideo != null &&
            _needsVideoCacheCheck(element) &&
            cached?.checking != false,
        isDownloading: _downloadingVideoElements.contains(element.resourceKey),
        isCurrentPage: isCurrentPage,
        onDownloadTap: () => _downloadVideo(element),
        onClose: _onImageTap,
        compactControls: widget.reserveActionBar,
      );
    }

    return const SizedBox.shrink();
  }
}
