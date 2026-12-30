import 'package:app_core/app_core.dart' show formatPersonName;
import 'package:app_ui/app_ui.dart'
    show AppChatLocalizedText, AppLocalization, AppUserAvatarScope;
import 'package:flutter/widgets.dart';
import '../chat_display_name.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import '../message_input/mention/mention_info.dart';
import '../message_input/mention/message_mentions.dart';
import '../message_input/rich_content_draft.dart';
import 'utils/big_file_message.dart';
import 'utils/oa_announcement_message.dart';
import 'utils/rich_content_message.dart';

/// 群聊正文和摘要以查看者为准，离线写入时由宿主传入快照所属账号 [viewerId]。
String chatMessageRecallText(MessageInfo message,
    {bool compact = false, BuildContext? context, String? viewerId}) {
  if (OaAnnouncementMessage.isRecalled(message)) {
    return OaAnnouncementMessage.recalledText;
  }
  if (message.conversationType == ConversationType.group) {
    return chatGroupRecallPresentation(message,
            context: context, viewerId: viewerId)
        .text;
  }

  if (message.isSentBySelf) return '你撤回了一条消息';
  final name = message.from.nickname;
  final displayName = context == null
      ? (name?.isNotEmpty == true ? name : message.from.userID)
      : chatSenderDisplayName(context, message);
  return '“$displayName”${compact ? '' : ' '}撤回了一条消息';
}

/// 本人撤回只显示普通提示，其他成员看到的姓名和名片都指向实际撤回人。
({String text, ({String id, String name})? operator})
    chatGroupRecallPresentation(MessageInfo message,
        {BuildContext? context, String? viewerId}) {
  // 管理员可撤回他人的消息，历史记录缺撤回人 ID 时才回退到原发送者。
  final revoker = message.revokerInfo;
  final sender = message.from;
  final revokerId = revoker?.userID;
  final operatorId =
      revokerId == null || revokerId.isEmpty ? sender.userID : revokerId;
  final isSender = operatorId == sender.userID;
  // 身份明确时按账号比较。缺少账号或旧消息缺少身份时，只有原发送者撤回才能沿用消息方向。
  final viewer = viewerId ??
      (context == null ? null : AppUserAvatarScope.maybeOf(context)?.accountId);
  final isSelf = viewer != null && viewer.isNotEmpty && operatorId.isNotEmpty
      ? viewer == operatorId
      : isSender && message.isSentBySelf;
  final localizations = context == null ? null : AppLocalization.of(context);
  if (isSelf) {
    return (
      text: localizations?.messageRevokedBySelf ?? '你撤回了一条消息',
      operator: null,
    );
  }

  final revokerNickname = revoker?.nickname;
  final nickname = revokerNickname?.trim().isNotEmpty == true
      ? revokerNickname
      : (isSender ? sender.nickname : null);
  final groupNickname = isSender ? sender.nameCard : null;
  // 名片身份沿用消息携带的 ID，名称随当前群昵称规则解析。
  final fallback = localizations?.groupMember ?? '群成员';
  final name = context == null
      ? formatPersonName(null, nickname,
          groupNickname: groupNickname, fallback: fallback)
      : ChatGroupNoticeNameScope.personName(
          context,
          operatorId,
          nickname: nickname,
          groupId: message.to,
          groupNickname: groupNickname,
          fallback: fallback,
        );
  final reason = message.revokeReason;
  final text = localizations?.messageRevokedByUser(name) ?? '$name 撤回了一条消息';
  return (
    text: reason == null || reason.isEmpty ? text : '$text: $reason',
    operator: (id: operatorId, name: name),
  );
}

/// 仅为原设备保留可回填的撤回原文及群提及定位，富文本保留完整有序块。
class ChatMessageRecallDraft {
  const ChatMessageRecallDraft(
      {this.text, this.richContent, this.cloudCustomData});

  /// 普通文本原文；只有非富文本消息使用，保留换行与格式标记。
  final String? text;

  /// 已校验的oa_rich_content v1原文；回填时恢复图片、文件和文字顺序。
  final String? richContent;

  /// 撤回前的群消息云端扩展，仅用于按原文验证提及的位置与成员身份。
  final String? cloudCustomData;

  /// 普通正文只恢复已校验的提及，纯文字中的 @ 保持普通文字。
  List<MentionInfo> get textMentions => text == null
      ? const []
      : MessageMentions.readCloudData(cloudCustomData, text!, 0);

  /// 将原文转换为现有输入草稿；未知业务协议返回null，不能覆盖用户草稿。
  RichContentDraft? toRichDraft() {
    final content = RichContentMessage.tryParse(richContent);
    return content == null
        ? null
        : RichContentDraft.fromMessage(content,
            cloudCustomData: cloudCustomData);
  }
}

/// 宿主提供撤回校验、原设备资格与短期原文；UIKit只编排确认和展示。
class ChatMessageRecallConfig {
  const ChatMessageRecallConfig({
    required this.canRecall,
    required this.recall,
    required this.editableUntil,
    required this.prepareReedit,
    required this.onLocalMessageSent,
  });

  /// 菜单展示资格；实际提交仍须重查SDK，不能只信任此同步结果。
  final bool Function(MessageInfo) canRecall;

  /// 宿主重查后调用submit；submit返回SDK错误码并保留AtomicX成功通知链。
  final Future<String?> Function(
      String messageId, Future<int> Function() submit) recall;

  /// 已确认的原设备重新编辑截止时间；null代表没有授予资格。
  final DateTime? Function(String messageId) editableUntil;

  /// 点击时重新校验时限并返回原文；失败时不更改输入草稿。
  final ({ChatMessageRecallDraft? draft, String? error}) Function(
      String messageId) prepareReedit;

  /// 只由当前输入流程的本机发送成功事件调用，跨端同步消息不触发。
  final void Function(MessageInfo) onLocalMessageSent;

  /// 富文本和直传文件沿用普通消息撤回资格；其他自定义协议须显式支持。
  static bool supportsCustomMessage(String? data) =>
      RichContentMessage.tryParse(data) != null ||
      BigFileMessage.tryParse(data) != null;

  /// 统一菜单的类型、身份与120秒边界，宿主可传入与提交复核一致的自定义类型校验。
  static bool isEligible(
    MessageInfo message,
    DateTime now, {
    bool Function(String?) supportsCustom = supportsCustomMessage,
  }) {
    // 自定义载荷必须通过已知类型校验，默认仍只接纳富文本和直传文件。
    final supported = switch (message.messageType) {
      MessageType.text ||
      MessageType.image ||
      MessageType.video ||
      MessageType.audio ||
      MessageType.file ||
      MessageType.face =>
        true,
      MessageType.custom => message.messagePayload is CustomMessagePayload &&
          supportsCustom(
              (message.messagePayload as CustomMessagePayload).customData),
      _ => false,
    };
    // SDK消息时间为秒；缺失、未来时间及到120秒的消息都不能授予菜单资格。
    final timestamp = message.timestamp;
    final age = timestamp == null
        ? null
        : now.difference(DateTime.fromMillisecondsSinceEpoch(timestamp * 1000));
    return message.msgID.isNotEmpty &&
        message.isSentBySelf &&
        (message.conversationType == ConversationType.c2c ||
            message.conversationType == ConversationType.group) &&
        message.status == MessageStatus.sendSuccess &&
        supported &&
        age != null &&
        !age.isNegative &&
        age < const Duration(minutes: 2);
  }
}
