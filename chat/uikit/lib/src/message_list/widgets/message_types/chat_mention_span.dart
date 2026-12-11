import 'package:app_ui/app_ui.dart' show AppColorBuildContext;
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../chat_display_name.dart';
import '../../../message_input/mention/mention_info.dart';
import '../../../third_party/extended_text_library/extended_text_library.dart';

/// 蓝底强调只属于收到的群聊消息，按当前 IM 账号匹配已校验的个人提及。
String? incomingGroupMentionUserId(MessageInfo? message) {
  if (message == null ||
      message.conversationType != ConversationType.group ||
      message.isSentBySelf) {
    return null;
  }
  return LoginStore.shared.loginState.loginUserInfo?.userID;
}

/// 只替换已与群和成员 ID 绑定的展示名；缺资料期间保留发送时的可读名称。
String chatMentionDisplayName(
    BuildContext context, MentionInfo mention, String? groupId) {
  if (mention.isAtAll || groupId == null || groupId.isEmpty) {
    return mention.displayName;
  }
  return chatPersonDisplayName(context, mention.userID,
      groupId: groupId, snapshot: mention.displayName);
}

/// 普通正文和 Markdown 共用同一提及外观，胶囊保留个人名片的点击入口。
InlineSpan buildChatMentionSpan(
  BuildContext context,
  MentionInfo mention, {
  required TextStyle style,
  required String? highlightedUserId,
  String? displayName,
  TapGestureRecognizer? recognizer,
}) {
  final colors = context.appColors;
  final original = '@${formatChatDisplayLabel(mention.displayName)}';
  final label =
      '@${formatChatDisplayLabel(displayName ?? mention.displayName)}';
  if (mention.isAtAll || mention.userID != highlightedUserId) {
    // 显示跨度可以改变长度，原消息里的提及和坐标仍由 actualText 记录。
    if (label != original) {
      return SpecialTextSpan(
        text: label,
        actualText: original,
        start: mention.startIndex,
        style: TextStyle(color: colors.chatMention),
        recognizer: recognizer,
      );
    }
    return TextSpan(
      text: label,
      style: TextStyle(color: colors.chatMention),
      recognizer: recognizer,
    );
  }

  // 胶囊显示最新名称，但复制仍保留原消息中的提及文字。
  return ExtendedWidgetSpan(
    actualText: original,
    start: mention.startIndex,
    alignment: PlaceholderAlignment.middle,
    style: const TextStyle(fontSize: 16),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: recognizer?.onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.chatMention,
          borderRadius: BorderRadius.circular(27),
        ),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Text(
            label,
            textScaler: TextScaler.noScaling,
            style: style.copyWith(
              color: colors.onPrimary,
              fontSize: 16,
              height: 20 / 16,
            ),
          ),
        ),
      ),
    ),
  );
}
