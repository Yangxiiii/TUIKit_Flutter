import '../../message_history_config.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tencent_chat_uikit/src/image_viewer/image_viewer.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/image_viewer_manager.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_status_mixin.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import '../chat_media_placeholder.dart';
import '../chat_media_thumbnail_download.dart';
import '../chat_video_duration_badge.dart';

/// 用视频封面构建普通视频气泡，加载时使用宿主占位图，播放由共用预览器承接。
class VideoMessageWidget extends StatefulWidget {
  final MessageInfo message;
  final String conversationID;
  final bool isSelf;
  final double maxWidth;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final MessageListStore? messageListStore;

  /// 离线时只展示及预览本机文件。
  final bool localOnly;
  final GlobalKey? bubbleKey;
  final MessageListConfigProtocol config;
  final bool isInMergedDetailView;

  /// See [ImageMessageWidget.mergedMediaMessages].
  ///
  /// 参见 [ImageMessageWidget.mergedMediaMessages]。
  final List<MessageInfo>? mergedMediaMessages;

  /// 在线会话到达 SDK 历史边缘后，沿用宿主的归档查询。
  final ChatOlderMessagesLoader? loadOlderMedia;

  static const double kVideoFixedHeight = 160.0;

  const VideoMessageWidget({
    super.key,
    required this.message,
    required this.conversationID,
    required this.isSelf,
    required this.maxWidth,
    required this.config,
    this.onTap,
    this.onLongPress,
    this.messageListStore,
    this.localOnly = false,
    this.bubbleKey,
    this.isInMergedDetailView = false,
    this.mergedMediaMessages,
    this.loadOlderMedia,
  });

  @override
  State<VideoMessageWidget> createState() => _VideoMessageWidgetState();
}

/// 管理封面尺寸、下载去重及损坏缓存重试，保持发送前后的展示比例一致。
class _VideoMessageWidgetState extends State<VideoMessageWidget>
    with MessageStatusMixin, ChatMediaThumbnailDownload<VideoMessageWidget> {
  /// 会话内共用的媒体浏览器，在当前气泡销毁时释放。
  ImageViewerManager? _imageViewerManager;

  /// 本地封面的解码像素尺寸优先于 SDK 元数据，避免旋转后气泡比例变化。
  Size? _localSnapshotSize;

  /// 已开始读取尺寸的本地路径，避免消息重建时重复解码同一封面。
  String? _resolvedSnapshotPath;

  /// 当前消息已驱逐缓存并重试的路径，损坏文件最多重新解码一次。
  final Set<String> _retriedFailedFilePaths = {};

  /// 驱逐图片缓存后更换 Image 的 key，确保下一帧重新创建图片流。
  int _imageGeneration = 0;

  @override
  void initState() {
    super.initState();
    _initializeImageViewerManager();
    _loadLocalSnapshotSize();
  }

  @override
  void didUpdateWidget(covariant VideoMessageWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 列表复用消息行时，旧消息的封面尺寸、下载结果和重试记录不能沿用。
    if (oldWidget.message.msgID != widget.message.msgID) {
      _retriedFailedFilePaths.clear();
      _imageGeneration = 0;
      _resolvedSnapshotPath = null;
      _localSnapshotSize = null;
    }
    if (oldWidget.message.msgID != widget.message.msgID ||
        oldWidget.localOnly != widget.localOnly) {
      resetThumbnailDownload();
    }
    // SDK 下载完成时会更新封面路径，再读取新文件的像素尺寸。
    _loadLocalSnapshotSize();
  }

  void _initializeImageViewerManager() {
    if (widget.localOnly) return;
    _imageViewerManager = ImageViewerManager(
      stickerImageExtent: widget.config.stickerImageExtent,
      conversationID: widget.conversationID,
      currentMessage: widget.message,
      context: context,
      presetMediaMessages: widget.mergedMediaMessages,
      hiddenMessageIDs: widget.config.hiddenMessageIDs,
      downloadRichVideo: widget.config.fileDownloader,
      findCachedRichVideo: widget.config.findCachedVideo,
      loadOlderMedia: widget.loadOlderMedia,
    );
  }

  /// 从本地封面的真实像素确定气泡比例，远端封面使用消息尺寸。
  Future<void> _loadLocalSnapshotSize() async {
    final payload = widget.message.messagePayload as VideoMessagePayload?;
    final path = payload?.videoSnapshotPath;
    if (path == null || path.isEmpty) return;
    if (path == _resolvedSnapshotPath) return;
    if (path.startsWith('http')) return;

    final messageId = widget.message.msgID;
    _resolvedSnapshotPath = path;
    try {
      final file = File(path);
      if (!await file.exists()) return;
      final bytes = await file.readAsBytes();
      // 解码失败由气泡封面重试及回退，比例保持使用已有尺寸。
      final codec = await ui.instantiateImageCodec(bytes);
      final ui.Image image;
      try {
        image = (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
      final size = Size(image.width.toDouble(), image.height.toDouble());
      image.dispose();
      // 上一条消息或上一份封面的解码结果可能晚于列表更新。
      if (mounted &&
          widget.message.msgID == messageId &&
          _resolvedSnapshotPath == path) {
        setState(() {
          _localSnapshotSize = size;
        });
      }
    } catch (e) {
      debugPrint('Failed to read snapshot dimensions: $e');
    }
  }

  @override
  void dispose() {
    _imageViewerManager?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorsTheme = SemanticColorScheme.of(context);

    final statusAndTimeWidgets = buildStatusAndTimeWidgets(
      message: widget.message,
      isSelf: widget.isSelf,
      colors: colorsTheme,
      isOverlay: true,
      isShowTimeInBubble: widget.config.isShowTimeInBubble,
      enableReadReceipt: widget.config.enableReadReceipt,
      isInMergedDetailView: widget.isInMergedDetailView,
    );

    return GestureDetector(
      behavior: widget.localOnly ? HitTestBehavior.opaque : null,
      onTap: _handleTap,
      onLongPress: widget.onLongPress,
      child: Container(
        key: widget.bubbleKey,
        constraints: BoxConstraints(
          maxWidth: widget.maxWidth,
        ),
        margin: EdgeInsets.zero,
        child: Stack(
          children: [
            // 封面和时长保持同一尺寸，可选的消息发送时间在时长上方单独展示。
            _buildVideoContent(),
            if (statusAndTimeWidgets.isNotEmpty)
              Positioned(
                bottom: 8 + ChatVideoDurationBadge.height,
                left: 8,
                right: 8,
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 3),
                      decoration: BoxDecoration(
                        color: colorsTheme.bgColorDefault,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: statusAndTimeWidgets,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _handleTap() {
    widget.onTap?.call();
    if (widget.localOnly) {
      ImageViewer.viewLocalMessage(
        context,
        widget.message,
        stickerImageExtent: widget.config.stickerImageExtent,
        imagePreviewToolbar: widget.config.imagePreviewToolbar,
      );
      return;
    }
    _showImageViewer();
  }

  /// 按封面比例约束气泡，历史消息缺少有效尺寸时沿用默认大小。
  Widget _buildVideoContent() {
    final payload = widget.message.messagePayload as VideoMessagePayload?;
    // 普通消息使用 SDK 的整数秒，旧消息缺少时长时 SDK 返回零。
    final seconds = payload?.videoDuration ?? 0;
    const displayHeight = VideoMessageWidget.kVideoFixedHeight;
    double displayWidth = 240;

    // 优先采用实际解码像素，其次采用 SDK 封面尺寸，避免发送前后气泡变形。
    double? snapWidth;
    double? snapHeight;
    if (_localSnapshotSize != null && _localSnapshotSize!.height > 0) {
      snapWidth = _localSnapshotSize!.width;
      snapHeight = _localSnapshotSize!.height;
    } else if (payload != null &&
        payload.videoSnapshotHeight > 0 &&
        payload.videoSnapshotWidth > 0) {
      snapWidth = payload.videoSnapshotWidth.toDouble();
      snapHeight = payload.videoSnapshotHeight.toDouble();
    }

    if (snapWidth != null && snapHeight != null) {
      final double aspectRatio = snapWidth / snapHeight;
      displayWidth = displayHeight * aspectRatio;
      if (displayWidth > widget.maxWidth) {
        displayWidth = widget.maxWidth;
      }
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: displayWidth,
        height: displayHeight,
        // 时长只取消息元数据，加载、离线和封面失败时均无需额外读取视频。
        child: Stack(fit: StackFit.expand, children: [
          _buildImageWithFallback(payload),
          ChatVideoDurationBadge(seconds: seconds > 0 ? seconds : null),
        ]),
      ),
    );
  }

  /// 在线预览绑定当前媒体的工具栏，左右切换时更新操作目标。
  Future<void> _showImageViewer() async {
    if (_imageViewerManager == null) return;

    await _imageViewerManager!.showImageViewerIfAvailable();

    if (_imageViewerManager!.initialImageElements.isNotEmpty && mounted) {
      ImageViewer.view(
        context,
        imageElements: _imageViewerManager!.initialImageElements,
        initialIndex: _imageViewerManager!.initialImageIndex,
        loadMoreOnOverscroll: _imageViewerManager!.canPageAtEdge,
        onEventTriggered: _imageViewerManager!.handleImageViewerEvent,
        findCachedVideo: _imageViewerManager!.findCachedVideo,
        actionBarBuilder: _imageViewerManager!
            .imageActionBar(context, widget.config.imagePreviewToolbar),
      );
    }
  }

  /// 优先渲染本地封面，等待本地下载时也可直接使用远端封面。
  Widget _buildImageWithFallback(VideoMessagePayload? payload) {
    final imagePath = payload?.videoSnapshotPath;
    final remoteURL = widget.localOnly ? null : payload?.videoSnapshotURL;

    // 本地路径尚未产生时，同时允许 SDK 补下载和远端封面直接渲染。
    if (imagePath == null || imagePath.isEmpty) {
      final canDownload = !widget.localOnly && widget.messageListStore != null;
      if (canDownload) {
        requestThumbnail(widget.message, MediaQuality.thumbnail);
      }
      final awaitingCover = (canDownload && !thumbnailDownloadFailed) ||
          widget.message.status == MessageStatus.sending;
      final unavailableCover = awaitingCover
          ? _buildLoadingCover(context)
          : const ChatMediaPlaceholder.videoFailure();
      return remoteURL != null && remoteURL.isNotEmpty
          ? _buildNetworkImage(remoteURL, unavailableCover)
          : unavailableCover;
    }

    if (imagePath.startsWith('http')) return _buildNetworkImage(imagePath);

    return Image.file(
      File(imagePath),
      // 驱逐缓存后须更换 Image 元素，使 Flutter 重新解析本地文件。
      key: ValueKey('$imagePath#$_imageGeneration'),
      fit: BoxFit.cover,
      frameBuilder: _buildCoverFrame,
      errorBuilder: (context, error, stackTrace) {
        // 第一次解码失败可能是 SDK 仍在写封面。每条消息的同一路径只重试一次。
        if (!_retriedFailedFilePaths.contains(imagePath)) {
          final messageId = widget.message.msgID;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || widget.message.msgID != messageId) return;
            final current =
                widget.message.messagePayload as VideoMessagePayload?;
            if (current?.videoSnapshotPath != imagePath ||
                !_retriedFailedFilePaths.add(imagePath)) {
              return;
            }
            PaintingBinding.instance.imageCache
                .evict(FileImage(File(imagePath)));
            setState(() => _imageGeneration += 1);
          });
          return _buildLoadingCover(context);
        }

        // 确认本地封面不可用后尝试 CDN，两个来源均不可用才显示失败图标。
        return remoteURL != null && remoteURL.isNotEmpty
            ? _buildNetworkImage(remoteURL)
            : const ChatMediaPlaceholder.videoFailure();
      },
    );
  }

  /// 远端封面失败时，如果 SDK 本地下载仍在进行，保留加载状态。
  Widget _buildNetworkImage(
    String url, [
    Widget failure = const ChatMediaPlaceholder.videoFailure(),
  ]) =>
      Image.network(
        url,
        fit: BoxFit.cover,
        frameBuilder: _buildCoverFrame,
        errorBuilder: (_, __, ___) => failure,
      );

  /// 播放图标只覆盖可用封面和加载占位，由失败占位独自占据中央。
  Widget _buildCoverFrame(
    BuildContext context,
    Widget child,
    int? frame,
    bool synchronous,
  ) =>
      synchronous || frame != null
          ? _withPlayButton(context, child)
          : _buildLoadingCover(context);

  Widget _buildLoadingCover(BuildContext context) => _withPlayButton(
        context,
        ChatMediaPlaceholder(image: widget.config.videoLoadingPlaceholder),
      );

  /// 离线时播放图标随本机视频出现，封面本身仍可展示。
  Widget _withPlayButton(BuildContext context, Widget cover) {
    final payload = widget.message.messagePayload as VideoMessagePayload?;
    if (widget.localOnly && payload?.videoPath?.isNotEmpty != true) {
      return cover;
    }

    final colors = SemanticColorScheme.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        cover,
        Center(
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: colors.bgColorDefault,
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.play_arrow,
                color: colors.textColorAntiPrimary, size: 24),
          ),
        ),
      ],
    );
  }
}
