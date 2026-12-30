import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/widgets.dart';

import 'utils/big_file_message.dart';
import 'utils/group_announcement_message.dart';
import 'utils/rich_content_message.dart';
import 'utils/rich_content_markdown_parser.dart';

/// 宿主提供会话置顶状态和动作；UIKit只编排菜单、定位和叠放区域。
final class ChatMessageStickyConfig {
  const ChatMessageStickyConfig(
      {required this.pin,
      required this.bannerBuilder,
      required this.onMessagesChanged,
      required this.onMessagesDeleted,
      this.canModify = true,
      this.pinnedMessageIds = const {},
      this.unpinMessage,
      this.onInitialLoadFinished});

  /// 首屏消息请求结束后启动辅助查询；成功、空窗口和失败都会通知，不用于清未读。
  final VoidCallback? onInitialLoadFinished;

  /// 宿主确认允许置顶和取消置顶时才显示菜单入口；已置顶横幅仍由宿主提供。
  final bool canModify;

  /// 提交置顶；返回null表示成功，否则由页面显示业务反馈。
  final Future<String?> Function(MessageInfo message) pin;

  /// 已确认置顶的会话消息，群聊包含当前横幅之外的旧置顶。
  final Set<String> pinnedMessageIds;

  /// 取消菜单中的指定置顶，返回错误提示时由页面展示。
  final Future<String?> Function(MessageInfo message)? unpinMessage;

  /// 宿主提供横幅并使用UIKit提供的定位回调，避免访问私有列表状态。
  final Widget Function(BuildContext context, void Function(MessageInfo) locate)
      bannerBuilder;

  /// 当前SDK窗口变化后交给宿主检查置顶原消息是否失效。
  final ValueChanged<List<MessageInfo>> onMessagesChanged;

  /// SDK明确删除成功的消息ID，与分页窗口缺失分开处理。
  final ValueChanged<List<String>> onMessagesDeleted;
}

/// 从真实SDK内容派生横幅摘要，不以操作人信息代替原发送人。
final class ChatStickyPreview {
  const ChatStickyPreview(
      {required this.text, this.imageUrl, this.isVideo = false});

  /// 横幅的一行摘要保留已注册表情的编码，由宿主渲染图片。
  final String text;

  /// 真实消息的缩略图或视频封面，不是设计截图。
  final String? imageUrl;

  /// 视频封面需要叠加播放标识，与图片预览分别表达。
  final bool isVideo;

  /// 按消息自身类型派生，已知自定义内容沿用各自的协议校验器。
  factory ChatStickyPreview.fromMessage(MessageInfo message) {
    final announcement = message.conversationType == ConversationType.group
        ? GroupAnnouncementMessage.fromConversation(
            message, 'group_${message.to}')
        : null;
    if (announcement != null) {
      return ChatStickyPreview(text: announcement.inlinePreview);
    }
    final payload = message.messagePayload;
    return switch (payload) {
      TextMessagePayload p => ChatStickyPreview(text: p.text),
      ImageMessagePayload p => ChatStickyPreview(
          text: '[图片]', imageUrl: p.thumbImageURL ?? p.originalImageURL),
      VideoMessagePayload p => ChatStickyPreview(
          text: '[视频]', imageUrl: p.videoSnapshotURL, isVideo: true),
      FileMessagePayload p =>
        ChatStickyPreview(text: '[文件]${p.fileName ?? ''}'),
      FaceMessagePayload p => ChatStickyPreview(text: p.faceData ?? '[表情]'),
      // SDK 允许合并记录的标题为空，横幅仍需标明消息类型。
      MergedMessagePayload p =>
        ChatStickyPreview(text: p.title.trim().isEmpty ? '[会话记录]' : p.title),
      CustomMessagePayload p => _custom(p.customData),
      _ => const ChatStickyPreview(text: '消息不存在'),
    };
  }

  /// 已知自定义附件和图文按各自协议派生，未知内容不猜测为文件。
  static ChatStickyPreview _custom(String data) {
    final file = BigFileMessage.tryParse(data);
    if (file != null) return ChatStickyPreview(text: '[文件]${file.name}');
    final rich = RichContentMessage.tryParse(data);
    if (rich == null) return const ChatStickyPreview(text: '消息不存在');
    final title = rich.title;
    if (title.isNotEmpty) return ChatStickyPreview(text: title);
    // 无标题时按原顺序拼接正文。视频复用文件块，只有普通文件需要显示名称。
    final summary = rich.blocks
        .map((block) => switch (block) {
              RichTextBlock b => richContentMarkdownPlainText(b.text),
              RichImageBlock _ => '[图片]',
              RichFileBlock b =>
                b.mimeType.startsWith('video/') ? '[视频]' : '[文件]${b.name}',
            })
        .join();
    return ChatStickyPreview(text: summary);
  }
}
