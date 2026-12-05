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

/// 按宿主当前群的显示策略解析提示中的人物，参数保留消息已有的姓名资料。
typedef ChatGroupNoticeNameResolver = String Function(
  BuildContext context,
  String userId, {
  String? realName,
  String? nickname,
  String? groupNickname,
  String? fallback,
});

/// 让群消息正文的系统提示共享宿主名称规则，其他会话仍使用 UIKit 的默认显示。
final class ChatGroupNoticeNameScope extends InheritedWidget {
  const ChatGroupNoticeNameScope({
    required this.groupId,
    required this.resolveName,
    required super.child,
    super.key,
  });

  /// 来源明确的消息只能读取所属群的规则。
  final String groupId;

  /// 以正文的上下文订阅人员资料，已在屏幕上的通知也会在资料回填后更新。
  final ChatGroupNoticeNameResolver resolveName;

  /// 旧提示可能没有群 ID，正文已绑定群时沿用外层窗口所属群。
  static ChatGroupNoticeNameScope? maybeOf(
    BuildContext context, {
    String? groupId,
  }) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<ChatGroupNoticeNameScope>();
    return groupId == null || groupId.isEmpty || scope?.groupId == groupId
        ? scope
        : null;
  }

  /// 有明确用户身份才应用群规则，旧消息的无身份快照沿用默认展示。
  static String personName(
    BuildContext context,
    String? userId, {
    String? groupId,
    String? realName,
    String? nickname,
    String? groupNickname,
    String? fallback,
  }) {
    final scope = maybeOf(context, groupId: groupId);
    if (scope != null && userId != null && userId.isNotEmpty) {
      return scope.resolveName(
        context,
        userId,
        realName: realName,
        nickname: nickname,
        groupNickname: groupNickname,
        fallback: fallback,
      );
    }
    return AppUserAvatarScope.personName(
      context,
      userId,
      groupId: groupId,
      realName: realName,
      nickname: nickname,
      groupNickname: groupNickname,
      fallback: fallback,
    );
  }

  @override
  bool updateShouldNotify(ChatGroupNoticeNameScope oldWidget) =>
      groupId != oldWidget.groupId || resolveName != oldWidget.resolveName;
}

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
      OaAnnouncementMessage.fromMessage(conversation.lastMessage) != null) {
    return conversation.title ?? fallback ?? '';
  }
  return AppUserAvatarScope.personName(
    context,
    id.substring(4),
    realName: realName,
    nickname: nickname,
    fallback: conversation.title ?? fallback ?? id.substring(4),
  );
}
