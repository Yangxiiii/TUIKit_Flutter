import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/widgets.dart';

/// 跟踪普通媒体气泡的 SDK 缩略图请求，防止异步结果写入已复用的消息行。
mixin ChatMediaThumbnailDownload<T extends StatefulWidget> on State<T> {
  /// 每次绑定消息只请求一次，令牌也用于丢弃旧行的异步结果。
  Object? _thumbnailRequest;

  /// SDK 请求失败后保留失败态，后续消息载荷提供可用封面时优先渲染封面。
  bool _thumbnailDownloadFailed = false;

  @protected
  bool get thumbnailDownloadFailed => _thumbnailDownloadFailed;

  /// 更换消息时允许为新行请求缩略图，并使旧请求的迟到结果失效。
  @protected
  void resetThumbnailDownload() {
    _thumbnailRequest = null;
    _thumbnailDownloadFailed = false;
  }

  /// SDK 成功后会更新消息载荷；失败时仅通知当前气泡刷新占位。
  @protected
  void requestThumbnail(MessageInfo message, MediaQuality quality) {
    if (_thumbnailRequest != null) return;
    final request = _thumbnailRequest = Object();
    // SDK 可能同步发布命中本地缓存的更新，推迟到列表布局完成后再请求。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _thumbnailRequest != request) return;
      try {
        final result = await MessageActionStore.create(message)
            .downloadMedia(quality: quality);
        if (result.isSuccess) return;
      } catch (_) {
        // 平台调用抛错与 SDK 返回失败都表示这次没有拿到缩略图。
      }
      if (!mounted || _thumbnailRequest != request) return;
      setState(() => _thumbnailDownloadFailed = true);
    });
  }
}
