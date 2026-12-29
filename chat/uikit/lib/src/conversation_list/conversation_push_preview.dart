import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/widgets.dart';

import '../emoji_picker/emoji_manager.dart';
import '../message_list/utils/message_utils.dart';
import 'conversation_preview.dart';
import 'rich_content_preview.dart';

/// 直发与转发只取会话行的可见内容。未上传的图文尚无载荷，待真实消息发送时补齐。
String conversationPushDescription(BuildContext context, MessageInfo message) {
  if (!context.mounted ||
      message.messagePayload == null &&
          message.messageType == MessageType.custom) {
    return '';
  }
  final rich = richContentConversationSummary(message,
      labels: richContentPreviewLabels(context), plainText: true);
  return clipConversationPush(rich ??
      MessageUtil.getMessageAbstract(message, context, showFileName: true));
}

/// 相册媒体可能在上传时改为文件。仅替换原类型占位，明确指定的通知文案交由调用方保留。
String? filePushDescription(String? original, String? name) {
  final label = switch (original?.trim()) {
    null || '' || '[文件]' || '[图片]' || '[视频]' => '[文件]',
    '[File]' || '[Image]' || '[Video]' => '[File]',
    _ => null,
  };
  return label == null
      ? null
      : clipConversationPush(fileConversationPreview(label, name));
}

/// 输入框和逐条转发共用会话列表的表情名称。无已注册表情时保留各消息类型原有摘要。
String? emojiPushDescription({
  String? text,
  String? customData,
  RichContentPreviewLabels? labels,
}) {
  final source = text ?? customData;
  if (source == null || !EmojiManager.tokenPattern.hasMatch(source)) {
    return null;
  }
  // 自定义协议只从可识别的图文块提取可见文字，不能把原始 JSON 或搜索词发到锁屏。
  final preview = text != null
      ? EmojiManager.previewText(singleLineConversationPreview(text))
      : richContentConversationSummary(
          MessageInfo(
            messageType: MessageType.custom,
            messagePayload: CustomMessagePayload(customData: customData!),
          ),
          labels: labels,
          plainText: true,
        );
  if (preview == null || preview.trim().isEmpty) return null;
  return clipConversationPush(preview);
}

/// 通知使用单行可读文字，沿用原有的 50 字限制，避免截断组合字符或已注册的表情名称。
String clipConversationPush(String text) {
  final preview =
      EmojiManager.previewText(singleLineConversationPreview(text)).trim();
  // 先转换再截取，末尾放不下完整表情名称时整项省略。搜索字段仍按原文截取。
  final clipped = preview.characters.take(50).toString();
  final start = clipped.lastIndexOf('[');
  if (start >= 0 && !clipped.contains(']', start)) {
    final suffix = preview.trimLeft().substring(start);
    if (EmojiManager.emojis
        .any((item) => suffix.startsWith('[${item.label}]'))) {
      return clipped.substring(0, start).trimRight();
    }
  }
  return clipped;
}
