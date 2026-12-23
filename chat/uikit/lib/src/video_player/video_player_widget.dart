import 'package:app_ui/app_ui.dart'
    show AppColorBuildContext, AppIcons, AppVideoLoadingIndicator;
import 'package:cached_network_image/cached_network_image.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../message_list/widgets/message_types/rich_video_frame_image.dart';
import 'inline_video_player.dart';
import 'video_player.dart';

/// 将本地视频画面、封面和控制条组合为全屏播放器，可为搜索预览预留操作区。
class VideoPlayerWidget extends StatefulWidget {
  /// 当前预览的视频数据和封面来源。
  final VideoData video;

  /// 媒体预览只缩放画面与封面，播放控件和状态提示保留在视口内。
  final Widget Function(Widget picture)? pictureBuilder;

  /// 会话媒体浏览器提供的关闭入口；独立预览默认弹出当前路由。
  final VoidCallback? onClose;

  /// 默认显示关闭按钮，搜索预览由外层提供退出入口。
  final bool showCloseButton;

  /// 在搜索预览中将播放进度放在快捷操作栏上方，点击画面关闭预览。
  final bool compactControls;

  /// 媒体浏览器保留相邻页时，只允许当前页继续播放。
  final bool isActive;

  /// 当前视频第一次成为可见页时自动播放，保持独立播放器供调用方手动开始的行为。
  final bool autoPlay;

  /// 播放控制条的底部位置，内嵌预览用它紧贴宿主工具栏，独立播放使用底部安全区。
  final double? controlsBottom;

  /// 独立播放器自绘底色；嵌入媒体预览时使用外层可渐隐的底色。
  final Color? backgroundColor;

  const VideoPlayerWidget({
    super.key,
    required this.video,
    this.pictureBuilder,
    this.onClose,
    this.showCloseButton = true,
    this.compactControls = false,
    this.isActive = true,
    this.autoPlay = false,
    this.controlsBottom,
    this.backgroundColor,
  });

  @override
  State<VideoPlayerWidget> createState() => _VideoPlayerWidgetState();
}

/// 持有视频控制器，并在页面销毁时释放播放器。
class _VideoPlayerWidgetState extends State<VideoPlayerWidget> {
  late InlineVideoPlayerController _controller;

  /// 普通预览的进度条和中央按钮在播放中可以暂时隐藏。
  bool _showControls = true;

  /// 首次播放且画面可见后撤下消息封面，暂停和重播不再使用该封面。
  bool _showThumbnail = true;

  /// 只在播放中自动隐藏控件，暂停或播完保留操作入口。
  Timer? _hideControlsTimer;

  /// 只触发一次自动播放，暂停后重新滑到本页仍保留用户选择。
  bool _didAutoPlay = false;

  @override
  void initState() {
    super.initState();
    _controller = InlineVideoPlayerController(
      videoPath: widget.video.localPath!,
      width: widget.video.width,
      height: widget.video.height,
    );
    _controller.addListener(_onPlayerUpdate);
  }

  @override
  void didUpdateWidget(VideoPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive && !widget.isActive) {
      unawaited(_controller.pause());
    }
    _maybeAutoPlay();
  }

  @override
  void dispose() {
    _hideControlsTimer?.cancel();
    _controller.removeListener(_onPlayerUpdate);
    _controller.dispose();
    super.dispose();
  }

  /// 播放器状态变化时尝试自动播放，并在首帧开始后移除封面。
  void _onPlayerUpdate() {
    if (!mounted) return;
    _maybeAutoPlay();

    setState(() {
      if (_controller.canRevealPicture) {
        _showThumbnail = false;
      } else if (!_showThumbnail && _controller.position == Duration.zero) {
        // 播完回到起点时重新显示重播按钮。
        _showControls = true;
      }
    });
  }

  /// 播放器接通且该视频仍是当前页时才开始播放，防止滑走后迟到的初始化启动声音。
  void _maybeAutoPlay() {
    if (!widget.autoPlay ||
        !widget.isActive ||
        _didAutoPlay ||
        !_controller.canStart ||
        _controller.hasError) {
      return;
    }
    _didAutoPlay = true;
    unawaited(_controller.play());
  }

  /// 当前媒体页处理播放切换，普通预览同时重启控件隐藏计时。
  void _togglePlayPause() {
    if (!widget.isActive || _controller.hasError) return;
    unawaited(_controller.togglePlayPause());
    if (!widget.compactControls) _showControlsTemporarily();
  }

  /// 交互后给用户留出继续操作的时间，只在持续播放时收起控件。
  void _showControlsTemporarily() {
    setState(() {
      _showControls = true;
    });

    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _controller.isPlaying) {
        setState(() {
          _showControls = false;
        });
      }
    });
  }

  /// 点击画面切换控件可见性，显示后沿用播放中的隐藏计时。
  void _onTap() {
    setState(() {
      _showControls = !_showControls;
    });
    if (_showControls && _controller.isPlaying) {
      _hideControlsTimer?.cancel();
      _hideControlsTimer = Timer(const Duration(seconds: 3), () {
        if (mounted && _controller.isPlaying) {
          setState(() {
            _showControls = false;
          });
        }
      });
    }
  }

  /// 停止当前视频后，通过外层查看器或本地路由退出。
  void _onClose() {
    // 关闭动画期间页面还在树上，先停止原生声音。
    unawaited(_controller.pause());
    if (widget.onClose != null) {
      widget.onClose!();
    } else {
      Navigator.of(context).pop();
    }
  }

  String _formatDuration(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final seconds = duration.inSeconds.remainder(60);

    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final safeArea = MediaQuery.paddingOf(context);
    final controlsBottom = widget.controlsBottom ?? safeArea.bottom;
    if (widget.compactControls) {
      return _buildCompactPlayer(safeArea, controlsBottom);
    }
    return Scaffold(
      backgroundColor: widget.backgroundColor ??
          context.appColors.scrim.withValues(alpha: 1),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 画面延伸到边缘，关闭键和进度条作为浮层显示。
          _buildPicture(),
          // 手势层覆盖原生画面，播放键保持在全屏画面中央。
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _onTap,
            child: _showControls ? Center(child: _buildCenterControl()) : null,
          ),
          // 进度条单独固定在底部，保留拖动和播放快捷入口。
          if (_showControls)
            Positioned(
              left: safeArea.left,
              right: safeArea.right,
              bottom: controlsBottom,
              child: _buildBottomControls(),
            ),
          // 会话和独立预览的关闭入口位于安全区内。
          if (widget.showCloseButton)
            Positioned(
              top: safeArea.top + 8,
              left: safeArea.left + 8,
              child: Semantics(
                identifier: widget.isActive ? 'tim.mediaViewer.close' : null,
                label: '关闭',
                button: true,
                child: GestureDetector(
                  // 退出时即刻停止当前播放器，不等待路由动画结束。
                  onTap: _onClose,
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.5),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.close,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 常规和搜索预览都让封面、首帧和实播填满同一视口。
  Widget _buildPicture() {
    // 封面和实播共用一个变换，首帧到达时保持当前缩放比例。
    final picture = Stack(
      fit: StackFit.expand,
      children: [
        InlineVideoPlayer(controller: _controller, fit: BoxFit.cover),
        if (_buildFrameOverlay() case final frame?) frame,
      ],
    );
    return widget.pictureBuilder?.call(picture) ?? picture;
  }

  /// 搜索版复用全屏画面，控制条和右下快捷操作分别命中手势。
  Widget _buildCompactPlayer(EdgeInsets safeArea, double controlsBottom) =>
      Scaffold(
        backgroundColor: widget.backgroundColor ??
            context.appColors.scrim.withValues(alpha: 1),
        body: Stack(
          fit: StackFit.expand,
          children: [
            _buildPicture(),
            // 搜索版没有中央播放按钮，提示独立于可缩放画面。
            if (_startupStatus() case final status?) Center(child: status),
            // 关闭手势置于原生画面上层，实播暂停后也不会被 PlatformView 拦截。
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _onClose,
              ),
            ),
            // 紧凑控制条与右下角操作栏分别接收触控。
            Positioned(
              left: safeArea.left + 16,
              right: safeArea.right + 16,
              bottom: controlsBottom,
              child: Row(
                children: [
                  Semantics(
                    container: true,
                    identifier: widget.isActive
                        ? 'tim.history.preview.playPause'
                        : null,
                    child: IconButton(
                      onPressed: _togglePlayPause,
                      tooltip: _controller.isPlaying ? '暂停' : '播放',
                      icon: Icon(
                        _controller.isPlaying ? Icons.pause : AppIcons.play,
                        color: Colors.white,
                        size: 32,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_formatDuration(_controller.position)} / ${_formatDuration(_controller.duration)}',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 14),
                        ),
                        SizedBox(
                            height: 20,
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 6,
                                padding: EdgeInsets.zero,
                                thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 8),
                              ),
                              child: Semantics(
                                container: true,
                                identifier: widget.isActive
                                    ? 'tim.history.preview.progress'
                                    : null,
                                child: Slider(
                                  value: _controller.progress.clamp(0.0, 1.0),
                                  onChanged: (value) =>
                                      _controller.seekToProgress(value),
                                  thumbColor: Colors.white,
                                  inactiveColor:
                                      context.appColors.mediaPreviewControl,
                                ),
                              ),
                            )),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  /// 首次播放前可用消息封面，归零后按平台选择起点画面的来源。
  Widget? _buildFrameOverlay() {
    if (_showThumbnail) return _buildThumbnail();
    // Android 暂停后的纹理可能仍停在尾帧，从同一文件读取实际起点画面。
    if (defaultTargetPlatform == TargetPlatform.android &&
        !_controller.isPlaying &&
        _controller.position == Duration.zero) {
      return Image(
        image: RichVideoFrameImage.local(
            File(widget.video.localPath!).absolute.path),
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        errorBuilder: (context, error, stackTrace) => const SizedBox.shrink(),
      );
    }
    return null;
  }

  /// 等待首帧期间优先展示本地封面，富文本视频也可使用远端封面。
  Widget _buildThumbnail() {
    if (widget.video.hasSnapshotFile) {
      return Image.file(
        File(widget.video.snapshotLocalPath!),
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => _buildLocalCover(),
      );
    }
    if (widget.video.snapshotUrl case final url?) {
      return Image(
        image: CachedNetworkImageProvider(url),
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => _buildLocalCover(),
      );
    }
    return _buildLocalCover();
  }

  /// 鸿蒙旧版在现有下载完成后从同一文件提取封面，避免重复请求。
  Widget _buildLocalCover() {
    if (defaultTargetPlatform != TargetPlatform.ohos) {
      return _buildPlaceholder();
    }
    return Image(
      image: RichVideoFrameImage.local(
          File(widget.video.localPath!).absolute.path),
      fit: BoxFit.cover,
      frameBuilder: (_, child, frame, synchronous) =>
          synchronous || frame != null ? child : _buildPlaceholder(),
      errorBuilder: (_, error, stackTrace) => _buildPlaceholder(),
    );
  }

  /// 自动播放启动期间显示等待或错误提示；常规播放时由控件提供状态。
  Widget? _startupStatus() {
    if (_controller.hasError) {
      return Text(
        '视频无法播放',
        style: TextStyle(color: context.appColors.onScrim),
      );
    }
    return widget.autoPlay &&
            widget.isActive &&
            !_controller.isReady &&
            !_controller.isPlaying &&
            [TargetPlatform.iOS, TargetPlatform.android, TargetPlatform.ohos]
                .contains(defaultTargetPlatform)
        ? const AppVideoLoadingIndicator()
        : null;
  }

  /// 缺少封面时绘制占位图标，周围留白沿用预览底色。
  Widget _buildPlaceholder() {
    return const Center(
      child: Icon(
        Icons.videocam,
        color: Colors.grey,
        size: 80,
      ),
    );
  }

  /// 初始化提示和播放按钮共用画面中心，等待首帧时只显示提示。
  Widget _buildCenterControl() {
    if (_startupStatus() case final status?) return status;
    return Semantics(
      identifier: widget.isActive ? 'tim.mediaViewer.playPause' : null,
      button: true,
      label: _controller.isPlaying ? '暂停' : '播放',
      child: GestureDetector(
        onTap: _togglePlayPause,
        child: Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            color: Colors.black.withOpacity(0.5),
            shape: BoxShape.circle,
          ),
          child: Icon(
            _controller.isPlaying ? Icons.pause : Icons.play_arrow,
            color: Colors.white,
            size: 36,
          ),
        ),
      ),
    );
  }

  /// 预览底部控制条保持独立拖动区域，不覆盖下面的保存和转发入口。
  Widget _buildBottomControls() {
    return Container(
      color: Colors.black.withOpacity(0.5),
      // 底部位置已经避开安全区，控制条内部不再叠加系统留白。
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            // 播放键独立于进度拖动，暂停后仍可从原位置继续。
            Semantics(
              identifier:
                  widget.isActive ? 'tim.mediaViewer.bottomPlayPause' : null,
              button: true,
              label: _controller.isPlaying ? '暂停' : '播放',
              child: GestureDetector(
                onTap: _togglePlayPause,
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: Colors.grey.withOpacity(0.3),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    _controller.isPlaying ? Icons.pause : Icons.play_arrow,
                    color: Colors.white,
                    size: 24,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),

            // 时长使用自身宽度，把横向剩余空间留给进度条。
            Text(
              _formatDuration(_controller.position),
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
            const SizedBox(width: 8),

            Expanded(
              child: Semantics(
                identifier: widget.isActive ? 'tim.mediaViewer.progress' : null,
                child: _buildProgressBar(),
              ),
            ),
            const SizedBox(width: 8),

            Text(
              _formatDuration(_controller.duration),
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProgressBar() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final thumbPosition = (_controller.progress * width).clamp(0.0, width);

        return GestureDetector(
          onTapDown: (details) {
            final progress = (details.localPosition.dx / width).clamp(0.0, 1.0);
            _controller.seekToProgress(progress);
            _showControlsTemporarily();
          },
          onHorizontalDragUpdate: (details) {
            final progress = (details.localPosition.dx / width).clamp(0.0, 1.0);
            _controller.seekToProgress(progress);
          },
          child: Container(
            height: 40,
            alignment: Alignment.center,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                // Background track
                //
                // 背景轨道
                Container(
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.withOpacity(0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                // Progress track
                //
                // 进度轨道
                Container(
                  height: 4,
                  width: thumbPosition,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                // Thumb
                Positioned(
                  left: (thumbPosition - 6).clamp(0.0, width - 12),
                  child: Container(
                    width: 12,
                    height: 12,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
