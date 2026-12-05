import 'package:flutter/material.dart';

import '../../image_viewer/image_element.dart';
import '../../image_viewer/image_viewer.dart';
import '../../message_input/chat_media_sender.dart';
import 'big_file_message.dart';
import 'rich_content_message.dart';

/// 同一 URL 可以出现在不同消息或块中，位置以消息标识和块序号区分。
List<({int index, RichContentBlock block, ImageElement element})>
    richContentMediaEntries(RichContentMessage content,
        {String messageId = ''}) {
  final media = <({int index, RichContentBlock block, ImageElement element})>[];
  for (final (index, block) in content.blocks.indexed) {
    final mediaId = 'rich:${Uri.encodeComponent(messageId)}:$index';
    switch (block) {
      case RichImageBlock(:final url):
        media.add((
          index: index,
          block: block,
          element: ImageElement(type: 0, imagePath: url, mediaId: mediaId)
        ));
      case RichFileBlock(:final mimeType, :final thumbnailUrl)
          when mimeType.startsWith('video/'):
        media.add((
          index: index,
          block: block,
          element: ImageElement(
              type: 1, imagePath: thumbnailUrl ?? '', mediaId: mediaId)
        ));
      default:
        break;
    }
  }
  return media;
}

/// 独立正文只浏览自身附件，视频下载继续使用宿主的账号隔离下载。
void showRichContentMediaViewer(
    BuildContext context, RichContentMessage content, int blockIndex,
    {ChatFileDownloader? downloadVideo,
    ChatCachedVideoLookup? findCachedVideo}) {
  final media = richContentMediaEntries(content);
  final initial = media.indexWhere((item) => item.index == blockIndex);
  if (initial < 0) return;
  RichFileBlock? videoFor(String? id) {
    final block =
        media.where((item) => item.element.mediaId == id).firstOrNull?.block;
    return block is RichFileBlock ? block : null;
  }

  ImageViewer.view(context,
      imageElements: media.map((item) => item.element).toList(growable: false),
      initialIndex: initial,
      findCachedVideo: findCachedVideo == null
          ? null
          : (element) async {
              final video = videoFor(element.mediaId);
              return video == null
                  ? null
                  : findCachedVideo(richContentVideoFile(video));
            }, onEventTriggered: (event, complete) async {
    if (event['event'] == 'onLoadMore') {
      complete({'elements': <ImageElement>[], 'hasMoreData': false});
      return;
    }
    if (event['event'] != 'onDownloadVideo') {
      complete(null);
      return;
    }
    final id = (event['param'] as Map?)?['mediaId'] as String?;
    if (videoFor(id) case final video?) {
      try {
        complete(await downloadRichContentVideo(video, downloadVideo));
        return;
      } catch (_) {
        // 失败交还预览器恢复播放入口并提示，页面关闭后的迟到结果不再产生UI动作。
      }
    }
    complete(<String>[]);
  });
}

/// 富文本视频的地址由协议校验，实际下载继续委托给会话宿主。
Future<List<String>> downloadRichContentVideo(
    RichFileBlock video, ChatFileDownloader? download) async {
  if (download == null) return const [];
  return [await download(richContentVideoFile(video))];
}

/// 下载和缓存查询使用同一份地址、文件名和大小，统一校验本地文件可播放性。
BigFileMessage richContentVideoFile(RichFileBlock video) => BigFileMessage(
    url: video.url,
    name: video.name,
    size: video.size,
    requirePlayableVideo: true);
