import 'dart:io';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:app_ui/app_ui.dart';
import '../message_list/message_list.dart';
import 'image_element.dart';
import 'image_viewer_widget.dart';

/// 为聊天页面和全局转发Sheet复用同一媒体预览器，关闭后保留原消息界面。
class ImageViewer {
  /// 复用全屏预览，仅打开设备上仍存在的照片或视频文件。
  static Future<void> viewLocalMessage(
    BuildContext context,
    MessageInfo message, {
    List<MessageInfo>? mediaMessages,
    double? Function(MessageInfo)? stickerImageExtent,
    ChatImagePreviewToolbarBuilder? imagePreviewToolbar,
  }) async {
    final elements = <ImageElement>[];
    final sources = Map<ImageElement, MessageInfo>.identity();
    var initialIndex = -1;
    // 本机窗口不触发远端分页，并以消息标识定位用户点击的媒体。
    for (final candidate in mediaMessages ?? [message]) {
      final media = _localMedia(candidate,
          preferOriginal: stickerImageExtent?.call(candidate) != null);
      if (media == null ||
          (media.isImage ? media.imagePath.isEmpty : !media.hasVideoFile)) {
        continue;
      }
      if (candidate.msgID == message.msgID) initialIndex = elements.length;
      elements.add(media);
      sources[media] = candidate;
    }
    if (!context.mounted || initialIndex < 0) return;
    // 从当前路由取得定位入口，本机媒体的操作仍绑定原始消息。
    final locate = MessageList.mediaLocatorOf(context);
    await view(context,
        imageElements: elements,
        initialIndex: initialIndex,
        actionBarBuilder: imagePreviewToolbar == null
            ? null
            : (context, element) {
                final source = sources[element];
                if (source == null) return null;
                return imagePreviewToolbar(context, element, source, null,
                    locate == null ? null : () => locate(source));
              },
        onEventTriggered: (_, complete) => complete(null));
  }

  /// 离线预览只从当前设备取得资源，缺失文件不会展示为空白页。
  static ImageElement? _localMedia(MessageInfo message,
          {required bool preferOriginal}) =>
      switch (message.messagePayload) {
        ImageMessagePayload(
          :final largeImagePath,
          :final originalImagePath,
          :final thumbImagePath,
        ) =>
          ImageElement(
            type: 0,
            mediaId: message.msgID.isEmpty ? null : message.msgID,
            imagePath: _firstLocalFile(preferOriginal
                ? [originalImagePath, largeImagePath, thumbImagePath]
                : [largeImagePath, originalImagePath, thumbImagePath]),
          ),
        VideoMessagePayload(:final videoSnapshotPath, :final videoPath) =>
          ImageElement(
            type: 1,
            imagePath: _firstLocalFile([videoSnapshotPath]),
            videoPath: _firstLocalFile([videoPath]),
          ),
        _ => null,
      };

  /// 缩略图可在原图已清理时继续用于本机预览。
  static String _firstLocalFile(List<String?> paths) {
    for (final path in paths) {
      if (path != null && path.isNotEmpty && File(path).existsSync()) {
        return path;
      }
    }
    return '';
  }

  /// 从媒体入口打开全屏预览，上下滑时收回入口。可分页会话允许越界请求历史。
  static Future<void> view(
    BuildContext context, {
    required List<ImageElement> imageElements,
    required int initialIndex,
    required EventHandler onEventTriggered,
    Stream<List<ImageElement>>? imageUpdates,
    Future<String?> Function(ImageElement)? findCachedVideo,
    bool loadMoreOnOverscroll = false,
    Widget? Function(BuildContext, ImageElement)? actionBarBuilder,
  }) async {
    if (imageElements.isEmpty) return;
    final navigator = Navigator.maybeOf(context);
    if (navigator == null) {
      // 转发和合并记录的全局浮层在路由树外，给查看器的更多菜单与转发选择提供独立导航栈。
      final previewNavigator = GlobalKey<NavigatorState>();
      final media = MediaQueryData.fromView(View.of(context));
      await AppDialog.showSheet<void>(
        showCloseButton: false,
        useMediaTransition: true,
        topRadius: 0,
        maxHeightFactor: 1,
        // 底色由预览绘制，浮层和遮罩保持透明才能随纵向滑动露出原页面。
        backgroundColor: Colors.transparent,
        maskColor: Colors.transparent,
        shouldBlockBack: () {
          final routeStack = previewNavigator.currentState;
          if (routeStack == null || !routeStack.canPop()) return false;
          routeStack.maybePop();
          return true;
        },
        child: SizedBox(
          height: media.size.height - media.padding.bottom,
          // 根浮层与应用导航栈并列。预览只剩一页时仍可关闭弹窗，
          // 不能让内部栈的通知撤销安卓返回回调。子页面返回由上方守卫处理。
          child: NotificationListener<NavigationNotification>(
            onNotification: (_) => true,
            // 浮层内路由不参与应用页面间的共享元素动画。
            child: HeroControllerScope.none(
              child: Navigator(
                key: previewNavigator,
                onGenerateRoute: (_) => PageRouteBuilder<void>(
                  opaque: false,
                  pageBuilder: (_, __, ___) => ImageViewerWidget(
                    origin: context,
                    imageElements: imageElements,
                    initialIndex: initialIndex,
                    onEventTriggered: onEventTriggered,
                    imageUpdates: imageUpdates,
                    findCachedVideo: findCachedVideo,
                    loadMoreOnOverscroll: loadMoreOnOverscroll,
                    actionBarBuilder: actionBarBuilder,
                    onClose: AppDialog.dismiss,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return;
    }
    // 路由关闭后再释放消息查看器，保证预览期间可以继续加载媒体。
    await navigator.push<void>(
      PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (_, __, ___) => ImageViewerWidget(
          origin: context,
          imageElements: imageElements,
          initialIndex: initialIndex,
          onEventTriggered: onEventTriggered,
          imageUpdates: imageUpdates,
          findCachedVideo: findCachedVideo,
          loadMoreOnOverscroll: loadMoreOnOverscroll,
          actionBarBuilder: actionBarBuilder,
        ),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return FadeTransition(
            opacity: animation,
            child: child,
          );
        },
        transitionDuration: AppMediaPreviewRoute.fadeDuration,
        reverseTransitionDuration: AppMediaPreviewRoute.fadeDuration,
      ),
    );
  }
}
