import 'package:app_core/app_core.dart' show formatPersonName;
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/widgets.dart';

import 'message_list/utils/oa_announcement_message.dart';

/// 聊天标签与截断排版共用的英文省略号。
const chatDisplayEllipsis = '...';

/// 统一聊天标签的括号和省略号，兼容旧昵称中连续的中文省略号。
String formatChatDisplayLabel(String label) => label
    .replaceAll('（', '(')
    .replaceAll('）', ')')
    .replaceAll(_chineseEllipsis, chatDisplayEllipsis);

/// 一组连续的中文省略号对应一个英文省略号。
final _chineseEllipsis = RegExp(r'…+');

/// 通过宿主个人资料展示消息作者，群昵称只在所属群的消息中生效。
String chatSenderDisplayName(
  BuildContext context,
  MessageInfo message, {
  String? groupId,
  bool lookup = true,
  bool showUserId = true,
}) {
  final sender = message.from;
  final isGroup =
      groupId != null || message.conversationType == ConversationType.group;
  final groupNickname = isGroup ? sender.nameCard : null;
  if (!lookup) {
    return formatPersonName(
      null,
      sender.nickname,
      groupNickname: groupNickname,
      fallback: showUserId ? sender.userID : null,
    );
  }
  final name = AppUserAvatarScope.personName(
    context,
    sender.userID,
    nickname: sender.nickname,
    groupId: groupId ?? (isGroup ? message.to : null),
    groupNickname: groupNickname,
  );
  return !showUserId && name == sender.userID ? '' : name;
}

/// 单聊会话标题解析为对方姓名，群聊与通知继续使用原始会话标题。
String chatConversationDisplayName(
  BuildContext context,
  ConversationInfo conversation, {
  String? realName,
  String? nickname,
  String? fallback,
}) {
  final id = conversation.conversationID;
  if (!id.startsWith('c2c_') ||
      OaAnnouncementMessage.fromMessage(conversation.lastMessage) != null)
    return conversation.title ?? fallback ?? '';
  return AppUserAvatarScope.personName(
    context,
    id.substring(4),
    realName: realName,
    nickname: nickname,
    fallback: conversation.title ?? fallback ?? id.substring(4),
  );
}
