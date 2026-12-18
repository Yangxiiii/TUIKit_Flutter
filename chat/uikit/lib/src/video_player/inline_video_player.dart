import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart' as texture;

/// 将平台视图或鸿蒙纹理播放器的状态统一交给 Flutter 控制条，随预览释放。
class InlineVideoPlayerController extends ChangeNotifier {
  /// 已落盘的视频路径，原生视图和鸿蒙纹理都从该文件解码。
  final String videoPath;

  /// 消息提供的视频像素宽度，缺省为零时由原生播放器识别。
  final int width;

  /// 消息提供的视频像素高度，缺省为零时由原生播放器识别。
  final int height;

  /// 原生解码后的显示宽高比，覆盖消息中的尺寸估计。
  double? _nativeAspectRatio;

  MethodChannel? _channel;

  /// 鸿蒙使用 Flutter 纹理避免系统播放器跳转，控制器与本次预览共用生命周期。
  texture.VideoPlayerController? _texturePlayer;

  /// 鸿蒙原生初始化超时后停止等待，用户仍可退出预览。
  static const _openTimeout = Duration(seconds: 20);

  /// 平台拒绝打开文件时显示错误，不继续等待首帧。
  bool _initializationFailed = false;

  /// 回到首帧期间，重播和手动拖动需等复位指令完成。
  Future<void>? _completionRewind;

  /// 复位期间点了重播时暂存该请求，滑离或关闭视频会取消。
  bool _playAfterRewind = false;

  /// 播放完成即切换到暂停态，可接收重播操作。
  bool _isPlaying = false;

  /// 安卓封面交接需要单独等待视频输出，播放状态也可能先于首帧到达。
  bool _firstFrameRendered = false;

  bool _isReady = false;

  /// 控制条使用的位置，播完复位期间忽略迟到的尾段进度。
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isDisposed = false;

  bool get isPlaying => _isPlaying;
  bool get isReady => _isReady;

  /// 安卓需确认首帧已渲染，其他平台沿用原有的播放状态判断。
  bool get canRevealPicture =>
      _isPlaying &&
      (defaultTargetPlatform != TargetPlatform.android ||
          (_firstFrameRendered && _nativeAspectRatio != null));

  /// 平台视图接通后可排队播放；纹理播放器必须先初始化完成。
  bool get canStart => _channel != null || _isReady;

  /// 鸿蒙纹理解码失败后由预览显示可关闭的错误状态。
  bool get hasError =>
      _initializationFailed || (_texturePlayer?.value.hasError ?? false);

  /// 当前控制条位置，播放完成后回到零。
  Duration get position => _position;
  Duration get duration => _duration;
  double get progress => _duration.inMilliseconds > 0
      ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0)
      : 0.0;

  InlineVideoPlayerController({
    required this.videoPath,
    this.width = 0,
    this.height = 0,
  }) {
    if (defaultTargetPlatform == TargetPlatform.ohos) {
      // 鸿蒙原生实现通过 file URI 打开文件描述符，退出时由播放器关闭。
      final player = _texturePlayer = texture.VideoPlayerController.networkUrl(
        File(videoPath).absolute.uri,
      );
      player.addListener(_updateTextureState);
      unawaited(_initializeTexture(player));
    }
  }

  /// 初始化与路由同生命周期，超时或退出后不允许启动播放。
  Future<void> _initializeTexture(texture.VideoPlayerController player) async {
    try {
      await player.initialize().timeout(_openTimeout);
    } on Object {
      if (_isDisposed) return;
      _initializationFailed = true;
      notifyListeners();
    }
  }

  /// 播放位置和进度以纹理播放器状态为准，与平台视图的控制条共用显示逻辑。
  void _updateTextureState() {
    if (_isDisposed || _initializationFailed) return;
    final value = _texturePlayer!.value;
    _isReady = value.isInitialized;
    _isPlaying = value.isPlaying;
    _duration = value.duration;
    if (_completionRewind == null) {
      _position = value.position;
      // 纹理播放器完成时会先暂停并跳到尾帧，收到尾帧位置后再复位。
      if (value.isCompleted &&
          !value.isPlaying &&
          value.duration > Duration.zero &&
          value.position == value.duration) {
        _completePlayback();
      }
    }
    notifyListeners();
  }

  /// 接通当前平台视图的播放指令和进度回调。
  void _onViewCreated(int viewId) {
    // 路由已离开时忽略迟到的平台视图回调，避免重新注册播放器监听。
    if (_isDisposed) return;
    _channel = MethodChannel('tencent_chat_uikit/inline_video_player_$viewId');
    _channel!.setMethodCallHandler(_handleMethodCall);
    // 原生视图可以在解码前接收播放指令，避免错过初始化阶段的就绪回调。
    notifyListeners();
  }

  /// 将原生毫秒进度和播放事件映射到 Flutter 控制条。
  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (_isDisposed) return;

    switch (call.method) {
      case 'onReady':
        _isReady = true;
        final args = call.arguments as Map?;
        if (args != null) {
          _duration =
              Duration(milliseconds: (args['duration'] as num?)?.toInt() ?? 0);
          _nativeAspectRatio ??=
              _positiveAspectRatio(args['videoWidth'], args['videoHeight']);
        }
        notifyListeners();
        break;
      case 'onRenderedFirstFrame':
        // 预解码的尺寸通知可能早于通道接入，首帧补带尺寸，不能用零值覆盖有效比例。
        if (call.arguments case final Map args) {
          _nativeAspectRatio ??=
              _positiveAspectRatio(args['width'], args['height']);
        }
        _firstFrameRendered = true;
        notifyListeners();
        break;
      case 'onPlayingChanged':
        _isPlaying = call.arguments as bool? ?? false;
        notifyListeners();
        break;
      case 'onPositionChanged':
        // 回到首帧期间忽略原生定时器迟到的尾段进度。
        if (_completionRewind != null) break;
        final positionMs = call.arguments as int? ?? 0;
        _position = Duration(milliseconds: positionMs);
        notifyListeners();
        break;
      case 'onDurationChanged':
        final durationMs = call.arguments as int? ?? 0;
        _duration = Duration(milliseconds: durationMs);
        notifyListeners();
        break;
      case 'onCompleted':
        _completePlayback();
        notifyListeners();
        break;
      case 'onVideoSizeChanged':
        if (call.arguments case final Map args) {
          _nativeAspectRatio =
              _positiveAspectRatio(args['width'], args['height']) ??
                  _nativeAspectRatio;
        }
        notifyListeners();
        break;
    }
  }

  /// 忽略尚未解码时的空尺寸，避免按零宽高计算平台视图。
  double? _positiveAspectRatio(Object? width, Object? height) {
    if (width is! num || height is! num || width <= 0 || height <= 0) {
      return null;
    }
    final ratio = width / height;
    return ratio.isFinite && ratio > 0 ? ratio : null;
  }

  /// 播完后保持暂停，并让原生画面和控制条一起回到起点。
  void _completePlayback() {
    _isPlaying = false;
    _position = Duration.zero;
    // 先暂停再定位，避免 ExoPlayer 保留播放意图并从头自动续播。
    _completionRewind ??= Future<void>.microtask(() async {
      try {
        await _pause();
        await _seekTo(Duration.zero);
      } finally {
        _completionRewind = null;
      }
    });
  }

  /// 开始或恢复当前视频，复位过程中的重播从首帧开始。
  Future<void> play() async {
    if (_completionRewind case final rewind?) {
      _playAfterRewind = true;
      await rewind;
      if (!_playAfterRewind) return;
      _playAfterRewind = false;
    }
    if (!canStart || _isDisposed || hasError) return;
    try {
      if (_texturePlayer case final player?) {
        await player.play();
      } else {
        await _channel!.invokeMethod('play');
      }
    } catch (e) {
      debugPrint('InlineVideoPlayerController.play error: $e');
    }
  }

  /// 立即请求暂停，滑出页面时也可停止原生声音。
  Future<void> pause() {
    _playAfterRewind = false;
    return _pause();
  }

  /// 复位本身也要暂停原生播放器，保留用户在此期间发出的重播请求。
  Future<void> _pause() async {
    if (!canStart || _isDisposed) return;
    try {
      if (_texturePlayer case final player?) {
        await player.pause();
      } else {
        await _channel!.invokeMethod('pause');
      }
    } catch (e) {
      debugPrint('InlineVideoPlayerController.pause error: $e');
    }
  }

  /// 按当前播放状态切换播放和暂停。
  Future<void> togglePlayPause() async {
    if (_isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  /// 定位到用户选中的进度，等播完复位后再提交以免被覆盖。
  Future<void> seekTo(Duration position) async {
    if (_completionRewind case final rewind?) await rewind;
    await _seekTo(position);
  }

  /// 原生定位成功后同步控制条，忽略已退出预览的定位结果。
  Future<void> _seekTo(Duration position) async {
    if (!canStart || _isDisposed) return;
    try {
      if (_texturePlayer case final player?) {
        await player.seekTo(position);
      } else {
        await _channel!.invokeMethod('seekTo', position.inMilliseconds);
      }
      if (_isDisposed) return;
      _position = position;
      notifyListeners();
    } catch (e) {
      debugPrint('InlineVideoPlayerController.seekTo error: $e');
    }
  }

  /// 将控制条的 0 到 1 比例转换成当前视频的毫秒位置。
  Future<void> seekToProgress(double progress) async {
    final targetPosition = Duration(
      milliseconds: (progress * _duration.inMilliseconds).toInt(),
    );
    await seekTo(targetPosition);
  }

  @override
  void dispose() {
    // 平台视图可能稍后才释放；先发出暂停命令，避免路由返回后仍有声音。
    unawaited(pause());
    _isDisposed = true;
    _channel?.setMethodCallHandler(null);
    _texturePlayer?.removeListener(_updateTextureState);
    unawaited(_texturePlayer?.dispose());
    super.dispose();
  }
}

/// 将三端视频画面放入 Flutter 视口，不负责播放控件。
class InlineVideoPlayer extends StatefulWidget {
  /// 提供本机文件、平台解码尺寸及播放状态。
  final InlineVideoPlayerController controller;

  /// 全屏预览等比铺满视口，其他嵌入入口维持完整画面。
  final BoxFit fit;

  const InlineVideoPlayer({
    super.key,
    required this.controller,
    this.fit = BoxFit.contain,
  });

  @override
  State<InlineVideoPlayer> createState() => _InlineVideoPlayerState();
}

/// 渲染原生视图或纹理，保留平台视图实例直到播放页销毁。
class _InlineVideoPlayerState extends State<InlineVideoPlayer> {
  @override
  Widget build(BuildContext context) {
    if (widget.fit == BoxFit.cover) {
      return ListenableBuilder(
        listenable: widget.controller,
        child: _buildPlatformView(),
        builder: (_, platformView) => _buildCoveredView(platformView),
      );
    }
    if (widget.controller._texturePlayer case final player?) {
      if (!player.value.isInitialized) return const SizedBox.expand();
      return Center(
        child: AspectRatio(
          aspectRatio: player.value.aspectRatio,
          child: texture.VideoPlayer(player),
        ),
      );
    }
    return _buildPlatformView();
  }

  /// 保留真实解码比例，以刚好铺满视口的尺寸绘制并居中裁切。
  Widget _buildCoveredView(Widget? platformView) {
    final controller = widget.controller;
    final texturePlayer = controller._texturePlayer;
    final double? aspectRatio;
    final Widget picture;
    if (texturePlayer != null) {
      if (!texturePlayer.value.isInitialized) return const SizedBox.expand();
      aspectRatio = texturePlayer.value.aspectRatio;
      picture = texture.VideoPlayer(texturePlayer);
    } else {
      aspectRatio = controller._nativeAspectRatio ??
          controller._positiveAspectRatio(controller.width, controller.height);
      picture = platformView!;
    }
    // 在收到尺寸之前保持同一棵视图树，避免原生播放器重新创建。
    return ClipRect(
      child: LayoutBuilder(
        builder: (_, bounds) {
          // 同时覆盖宽和高，横视频在竖屏也不会因只适配宽度而留黑。
          final width = aspectRatio == null
              ? bounds.maxWidth
              : math.max(bounds.maxWidth, bounds.maxHeight * aspectRatio);
          final height =
              aspectRatio == null ? bounds.maxHeight : width / aspectRatio;
          // 安卓纹理固定填满平台视图。仅在合成时还原比例，封面与画面在同一帧交接。
          // 已排队的视频帧也会应用相同变换，避免先看到未经裁切的拉伸画面。
          if (defaultTargetPlatform == TargetPlatform.android) {
            return Transform.scale(
              scaleX: bounds.maxWidth > 0 ? width / bounds.maxWidth : 1,
              scaleY: bounds.maxHeight > 0 ? height / bounds.maxHeight : 1,
              child: SizedBox.expand(child: picture),
            );
          }
          return OverflowBox(
            minWidth: width,
            maxWidth: width,
            minHeight: height,
            maxHeight: height,
            child: picture,
          );
        },
      ),
    );
  }

  /// Android 和 iOS 使用现有平台视图，鸿蒙纹理由适配布局单独构建。
  Widget _buildPlatformView() {
    if (widget.controller._texturePlayer != null) {
      return const SizedBox.shrink();
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      return _buildAndroidView();
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      return _buildIOSView();
    } else {
      return const Center(
        child: Text(
          'Platform not supported',
          style: TextStyle(color: Colors.white),
        ),
      );
    }
  }

  /// 创建时只给安卓传递裁切模式，嵌入式播放保留完整画面。
  Widget _buildAndroidView() {
    const String viewType = 'tencent_chat_uikit/inline_video_player';

    final Map<String, dynamic> creationParams = {
      'videoPath': widget.controller.videoPath,
      'cover': widget.fit == BoxFit.cover,
      'width': widget.controller.width.toDouble(),
      'height': widget.controller.height.toDouble(),
    };

    return AndroidView(
      viewType: viewType,
      layoutDirection: TextDirection.ltr,
      creationParams: creationParams,
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: widget.controller._onViewCreated,
    );
  }

  Widget _buildIOSView() {
    const String viewType = 'tencent_chat_uikit/inline_video_player';

    final Map<String, dynamic> creationParams = {
      'videoPath': widget.controller.videoPath,
      'width': widget.controller.width.toDouble(),
      'height': widget.controller.height.toDouble(),
    };

    return UiKitView(
      viewType: viewType,
      layoutDirection: TextDirection.ltr,
      creationParams: creationParams,
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: widget.controller._onViewCreated,
    );
  }
}

/// Video player with Flutter controls overlay
///
/// 带 Flutter 控制覆盖层的视频播放器
class InlineVideoPlayerWithControls extends StatefulWidget {
  final InlineVideoPlayerController controller;
  final bool showControls;
  final VoidCallback? onTap;

  const InlineVideoPlayerWithControls({
    super.key,
    required this.controller,
    this.showControls = true,
    this.onTap,
  });

  @override
  State<InlineVideoPlayerWithControls> createState() =>
      _InlineVideoPlayerWithControlsState();
}

class _InlineVideoPlayerWithControlsState
    extends State<InlineVideoPlayerWithControls> {
  bool _showControlsOverlay = true;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerUpdate);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerUpdate);
    super.dispose();
  }

  void _onControllerUpdate() {
    if (mounted) {
      setState(() {});
    }
  }

  void _toggleControls() {
    setState(() {
      _showControlsOverlay = !_showControlsOverlay;
    });
    widget.onTap?.call();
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
    return GestureDetector(
      onTap: _toggleControls,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Video player
          //
          // 视频播放器
          InlineVideoPlayer(controller: widget.controller),

          // Controls overlay
          //
          // 控制覆盖层
          if (widget.showControls && _showControlsOverlay)
            _buildControlsOverlay(),
        ],
      ),
    );
  }

  Widget _buildControlsOverlay() {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withOpacity(0.3),
            Colors.transparent,
            Colors.transparent,
            Colors.black.withOpacity(0.5),
          ],
          stops: const [0.0, 0.2, 0.8, 1.0],
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // Top spacer
          //
          // 顶部间隔
          const SizedBox(height: 50),

          // Center play/pause button
          //
          // 中心播放/暂停按钮
          GestureDetector(
            onTap: () => widget.controller.togglePlayPause(),
            child: Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: Colors.black.withOpacity(0.5),
                shape: BoxShape.circle,
              ),
              child: Icon(
                widget.controller.isPlaying ? Icons.pause : Icons.play_arrow,
                color: Colors.white,
                size: 36,
              ),
            ),
          ),

          // Bottom controls
          //
          // 底部控制
          _buildBottomControls(),
        ],
      ),
    );
  }

  Widget _buildBottomControls() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            // Play/Pause button
            //
            // 播放/暂停按钮
            GestureDetector(
              onTap: () => widget.controller.togglePlayPause(),
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: Colors.grey.withOpacity(0.3),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  widget.controller.isPlaying ? Icons.pause : Icons.play_arrow,
                  color: Colors.white,
                  size: 24,
                ),
              ),
            ),
            const SizedBox(width: 8),

            // Current time
            //
            // 当前时间
            Text(
              _formatDuration(widget.controller.position),
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
            const SizedBox(width: 8),

            // Progress bar
            //
            // 进度条
            Expanded(
              child: _buildProgressBar(),
            ),
            const SizedBox(width: 8),

            // Total time
            //
            // 总时间
            Text(
              _formatDuration(widget.controller.duration),
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProgressBar() {
    return GestureDetector(
      onHorizontalDragStart: (details) {
        // Pause while dragging
        //
        // 拖动时暂停
      },
      onHorizontalDragUpdate: (details) {
        final RenderBox box = context.findRenderObject() as RenderBox;
        final localPosition = box.globalToLocal(details.globalPosition);
        // Calculate progress based on the progress bar width
        // This is a simplified version - you may need to adjust based on actual layout
        //
        // 根据进度条宽度计算进度，这是简化版本——可能需要根据实际布局调整
      },
      onTapDown: (details) {
        final RenderBox box = context.findRenderObject() as RenderBox;
        final width = box.size.width -
            120; // Approximate width excluding buttons and text
        final tapX = details.localPosition.dx - 60; // Offset for left controls
        final progress = (tapX / width).clamp(0.0, 1.0);
        widget.controller.seekToProgress(progress);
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
            FractionallySizedBox(
              widthFactor: widget.controller.progress,
              child: Container(
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            // Thumb
            Positioned(
              left: widget.controller.progress *
                  (MediaQuery.of(context).size.width - 200),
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
  }
}
