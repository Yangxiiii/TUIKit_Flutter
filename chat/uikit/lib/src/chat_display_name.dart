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

/// 按宿主当前群的显示策略解析人物，参数保留消息已有的姓名资料。
typedef ChatGroupNoticeNameResolver = String Function(
  BuildContext context,
  String userId, {
  String? realName,
  String? nickname,
  String? groupNickname,
  String? fallback,
});

/// 让聊天窗口的署名、引用和系统提示共享宿主群名称规则。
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

/// 以用户 ID 读取当前账号的聊天展示名；明确属于本群时才套用群显示策略。
/// 已格式化的历史快照仅在个人和群资料都缺失时使用，不能混入新姓名。
String chatPersonDisplayName(
  BuildContext context,
  String? userId, {
  String? groupId,
  String? realName,
  String? nickname,
  String? groupNickname,
  String? fallback,
  String? snapshot,
}) {
  final group = groupId?.isNotEmpty == true ? groupId : null;
  if (snapshot != null) {
    // 老消息可能只存文字，缺 ID 时不能将姓名误关联给其他用户。
    if (userId == null || userId.isEmpty) return snapshot;
    final scope = AppUserAvatarScope.maybeOf(context);
    final person = scope?.personalProfile(userId);
    final member = group == null ? null : scope?.groupProfile(group, userId);
    // 已知群模式时禁止用混合姓名快照覆盖单字段显示；缺少身份的旧记录仍保留原文。
    if ((group == null || AppGroupNameScope.ofGroup(context, group) == null) &&
        person?.realName == null &&
        person?.nickname == null &&
        member == null) {
      return snapshot;
    }
  }
  if (group != null) {
    return ChatGroupNoticeNameScope.personName(
      context,
      userId,
      groupId: group,
      realName: realName,
      nickname: nickname,
      groupNickname: groupNickname,
      fallback: fallback,
    );
  }
  return AppUserAvatarScope.personName(
    context,
    userId,
    realName: realName,
    nickname: nickname,
    fallback: fallback,
  );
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
  final name = chatPersonDisplayName(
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
  final userId = id.substring(4);
  final person = AppUserAvatarScope.maybeOf(context)?.personalProfile(userId);
  // 两项都已清空时不能让 SDK 会话标题重新带回历史昵称。
  final knownEmpty = person != null &&
      (person.realName?.isEmpty == true || person.nickname?.isEmpty == true) &&
      (person.realName?.trim().isEmpty ?? true) &&
      (person.nickname?.trim().isEmpty ?? true);
  return chatPersonDisplayName(
    context,
    userId,
    realName: realName,
    nickname: nickname,
    fallback: knownEmpty ? fallback : conversation.title ?? fallback,
  );
}
