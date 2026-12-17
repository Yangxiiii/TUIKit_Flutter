import '../../message_history_config.dart';
import 'dart:io';
import 'dart:math' as math;

import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tencent_chat_uikit/src/image_viewer/image_element.dart';
import 'package:tencent_chat_uikit/src/image_viewer/image_viewer.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/image_viewer_manager.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_status_mixin.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import '../chat_media_placeholder.dart';
import '../chat_media_thumbnail_download.dart';

/// 展示原生图片消息及透明表情，加载、点按预览和长按操作共用同一入口。
class ImageMessageWidget extends StatefulWidget {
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

  /// When this widget is rendered inside a merged-message detail page,
  /// the conversation-backed [messageListStore] is empty and the image
  /// viewer cannot page over the live history. Pass the merged bundle's
  /// own message list here so the viewer can render images / videos
  /// from the bundle directly.
  ///
  /// 合并转发、归档及离线窗口传入有序媒体快照，避免对当前来源发起实时历史分页。
  final List<MessageInfo>? mergedMediaMessages;

  /// 在线会话到达 SDK 历史边缘后，沿用宿主的归档查询。
  final ChatOlderMessagesLoader? loadOlderMedia;

  static const double kImageFixedHeight = 160.0;

  const ImageMessageWidget({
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
  State<ImageMessageWidget> createState() => _ImageMessageWidgetState();
}

/// 管理图片消息预览入口，加载占位沿用气泡的固定尺寸。
class _ImageMessageWidgetState extends State<ImageMessageWidget>
    with MessageStatusMixin, ChatMediaThumbnailDownload<ImageMessageWidget> {
  /// 从点击开始到预览关闭只保留一个管理器，避免并发拉取同一会话媒体。
  ImageViewerManager? _imageViewerManager;

  @override
  void didUpdateWidget(covariant ImageMessageWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.msgID != widget.message.msgID ||
        oldWidget.localOnly != widget.localOnly) {
      resetThumbnailDownload();
    }
  }

  @override
  void dispose() {
    _imageViewerManager?.dispose();
    _imageViewerManager = null;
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
            // 图片状态共用气泡尺寸，回执与时间继续覆盖在气泡右下角。
            _buildImageContent(colorsTheme),
            if (statusAndTimeWidgets.isNotEmpty)
              Positioned(
                bottom: 8,
                right: 8,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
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
          ],
        ),
      ),
    );
  }

  /// 离线从本机窗口打开，在线由媒体窗口继续补齐前后消息。
  void _handleTap() {
    widget.onTap?.call();
    if (widget.localOnly) {
      ImageViewer.viewLocalMessage(context, widget.message,
          stickerImageExtent: widget.config.stickerImageExtent,
          mediaMessages: widget.mergedMediaMessages,
          imagePreviewToolbar: widget.config.imagePreviewToolbar);
      return;
    }
    _showImageViewer();
  }

  /// 优先用消息自带的图片来源，缺少地址时由 SDK 补齐缩略图。
  Widget _buildImageContent(SemanticColorScheme colorsTheme) {
    final imagePayload = widget.message.messagePayload as ImageMessagePayload?;
    final requestedExtent =
        widget.config.stickerImageExtent?.call(widget.message);
    final stickerExtent = requestedExtent == null
        ? null
        : math.min(requestedExtent, widget.maxWidth);
    final originalImagePath = imagePayload?.originalImagePath;
    final largeImagePath = imagePayload?.largeImagePath;
    final thumbImagePath = imagePayload?.thumbImagePath;

    // 合并转发的临时缩略图可能已被清理，在线消息仍可直接使用远端地址。
    final thumbImageURL = widget.localOnly ? null : imagePayload?.thumbImageURL;
    final largeImageURL = widget.localOnly ? null : imagePayload?.largeImageURL;
    final originalImageURL =
        widget.localOnly ? null : imagePayload?.originalImageURL;

    // 普通图片沿用本地优先；透明表情优先选原图，避免缩略图丢失透明通道。
    final displayPath = [
      originalImagePath,
      if (stickerExtent != null) originalImageURL,
      largeImagePath,
      thumbImagePath,
      thumbImageURL,
      largeImageURL,
      originalImageURL,
    ].whereType<String>().where((path) => path.isNotEmpty).firstOrNull;

    // SDK 下载完成会补齐地址；正在等待或已经失败时使用同一个加载盒子。
    // 仅有静态缩略图的历史表情先显示可用图，同时补齐原始动画。
    final needsOriginal = stickerExtent != null &&
        (originalImagePath?.isEmpty ?? true) &&
        (originalImageURL?.isEmpty ?? true);
    final canDownload = !widget.localOnly &&
        widget.messageListStore != null &&
        widget.message.rawMessage != null;
    if (canDownload && (displayPath == null || needsOriginal)) {
      requestThumbnail(
        widget.message,
        stickerExtent == null ? MediaQuality.thumbnail : MediaQuality.original,
      );
    }
    if (displayPath == null && canDownload) {
      return Container(
        width: stickerExtent ?? 200,
        height: stickerExtent ?? ImageMessageWidget.kImageFixedHeight,
        clipBehavior: Clip.hardEdge,
        decoration: BoxDecoration(
          color: colorsTheme.bgColorTopBar,
          borderRadius: BorderRadius.circular(8),
        ),
        child: thumbnailDownloadFailed
            ? const ChatMediaPlaceholder.imageFailure()
            : ChatMediaPlaceholder(
                image: widget.config.imageLoadingPlaceholder,
                showLoading: true),
      );
    }

    final double aspectRatio =
        imagePayload != null && imagePayload.originalImageHeight > 0
            ? imagePayload.originalImageWidth / imagePayload.originalImageHeight
            : 1.0;

    final displayHeight = stickerExtent ?? ImageMessageWidget.kImageFixedHeight;
    double displayWidth = stickerExtent ?? displayHeight * aspectRatio;

    if (displayWidth > widget.maxWidth) {
      displayWidth = widget.maxWidth;
    }

    return ClipRRect(
      borderRadius:
          stickerExtent == null ? BorderRadius.circular(8) : BorderRadius.zero,
      child: SizedBox(
        width: displayWidth,
        height: displayHeight,
        child: displayPath == null
            ? const ChatMediaPlaceholder.imageFailure()
            : Image(
                image: displayPath.startsWith('http')
                    ? NetworkImage(displayPath)
                    : FileImage(File(displayPath)),
                fit: stickerExtent == null ? BoxFit.cover : BoxFit.contain,
                frameBuilder: _buildLoadingFrame,
                errorBuilder: (_, __, ___) =>
                    const ChatMediaPlaceholder.imageFailure(),
              ),
      ),
    );
  }

  /// 以首帧是否完成判断加载，覆盖网络尚未返回字节及本地文件解码阶段。
  Widget _buildLoadingFrame(
          BuildContext context, Widget child, int? frame, bool synchronous) =>
      synchronous || frame != null
          ? child
          : ChatMediaPlaceholder(
              image: widget.config.imageLoadingPlaceholder, showLoading: true);

  /// 先打开预览，再补全点中的图片与相邻媒体，关闭后释放本次查看器。
  Future<void> _showImageViewer() async {
    if (_imageViewerManager != null) return;
    final preset = widget.mergedMediaMessages ??
        (widget.message.rawMessage == null ? [widget.message] : null);
    final manager = ImageViewerManager(
      stickerImageExtent: widget.config.stickerImageExtent,
      conversationID: widget.conversationID,
      currentMessage: widget.message,
      context: context,
      presetMediaMessages: preset,
      hiddenMessageIDs: widget.config.hiddenMessageIDs,
      downloadRichVideo: widget.config.fileDownloader,
      findCachedRichVideo: widget.config.findCachedVideo,
      loadOlderMedia: widget.loadOlderMedia,
    );
    _imageViewerManager = manager;
    try {
      await ImageViewer.view(
        context,
        imageElements: [
          ImageElement(type: 0, imagePath: '', mediaId: widget.message.msgID),
        ],
        initialIndex: 0,
        imageUpdates: manager.loadImageWindow(),
        loadMoreOnOverscroll: manager.canPageAtEdge,
        onEventTriggered: manager.handleImageViewerEvent,
        findCachedVideo: manager.findCachedVideo,
        actionBarBuilder:
            manager.imageActionBar(context, widget.config.imagePreviewToolbar),
      );
    } finally {
      if (_imageViewerManager == manager) {
        manager.dispose();
        _imageViewerManager = null;
      }
    }
  }
}
