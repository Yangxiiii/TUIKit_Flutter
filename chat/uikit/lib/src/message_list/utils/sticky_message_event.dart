import 'dart:convert';

import 'package:atomic_x_core/atomicxcore.dart';

import 'big_file_message.dart';
import 'group_announcement_message.dart';
import 'rich_content_message.dart';

/// 识别置顶操作记录；动态多业务协议在入口校验，未知版本交还普通自定义消息。
final class StickyMessageEvent {
  const StickyMessageEvent(
      {required this.action,
      required this.messageId,
      required this.operatorName,
      this.operatorId});

  /// 与富文本、大文件隔离的业务标识。
  static const businessID = 'oa_sticky_message';

  /// 当前协议仅接受整数版本1。
  static const version = 1;

  /// add/remove为历史提示；invalidate仅用于原消息失效后的静默状态同步。
  final String action;

  /// 操作目标的原始IM消息ID，不是置顶记录ID。
  final String messageId;

  /// 发送时的操作人展示名快照，不作为权限依据。
  final String operatorName;

  /// 服务端记录的实际操作人 ID，旧通知可以缺失。
  final String? operatorId;

  /// 控制事件不进入历史展示和会话摘要。
  bool get isControl => action == 'invalidate';

  /// 聊天提示和会话摘要使用相同文案。
  String get actionText => action == 'add' ? '置顶了内容' : '移除了置顶内容';

  /// 会话列表使用与聊天系统提示一致的完整文本。
  String get preview => isControl ? '' : '$operatorName $actionText';

  /// 返回当前单聊成员的名片目标，控制事件和缺少身份的历史通知返回空值。
  String? operatorIdForDirectChat(String conversationId, String? accountId) {
    final id = operatorId;
    if (isControl ||
        id == null ||
        id.trim().isEmpty ||
        accountId == null ||
        accountId.isEmpty ||
        !conversationId.startsWith('c2c_') ||
        conversationId.length == 'c2c_'.length) {
      return null;
    }
    final peerId = conversationId.substring('c2c_'.length);
    return id == accountId || id == peerId ? id : null;
  }

  /// 生成与现有图文、大文件一致的信封，内容不包含本机路径或鉴权字段。
  String toCustomData() => jsonEncode({
        'businessID': businessID,
        'version': version,
        'payload': {
          'action': action,
          'messageId': messageId,
          'operatorName': operatorName,
          if (operatorId != null) 'operatorId': operatorId,
        }
      });

  /// 会话成员可发送任意JSON，必须逐层验证后才授予系统提示样式。
  static StickyMessageEvent? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          data['businessID'] != businessID ||
          data['version'] is! int ||
          data['version'] != version) {
        return null;
      }
      final payload = data['payload'];
      if (payload is! Map<String, dynamic>) return null;
      final action = payload['action'],
          id = payload['messageId'],
          name = payload['operatorName'],
          operator = payload['operatorId'];
      if ((action != 'add' && action != 'remove' && action != 'invalidate') ||
          id is! String ||
          id.trim().isEmpty ||
          name is! String ||
          name.trim().isEmpty) {
        return null;
      }
      // 异常或缺失的可选身份只影响名片入口，旧通知仍用于展示和刷新置顶。
      return StickyMessageEvent(
        action: action as String,
        messageId: id,
        operatorName: name,
        operatorId:
            operator is String && operator.trim().isNotEmpty ? operator : null,
      );
    } on FormatException {
      return null;
    }
  }

  /// 同一判别用于系统布局、摘要、时间分组和删除保护。
  static StickyMessageEvent? fromMessage(MessageInfo message) {
    final payload = message.messagePayload;
    if (payload is! CustomMessagePayload) return null;
    final event = tryParse(payload.customData);
    if (event == null || message.conversationType != ConversationType.group) {
      return event;
    }
    // 群通知使用 SDK 确认的发送人，消息载荷不能冒用其他群成员的名称。
    final sender = message.from;
    if (sender.userID.isEmpty) return null;
    final name = [sender.nameCard, sender.nickname, sender.userID]
        .whereType<String>()
        .firstWhere((value) => value.trim().isNotEmpty,
            orElse: () => sender.userID);
    return StickyMessageEvent(
      action: event.action,
      messageId: event.messageId,
      operatorName: name,
    );
  }

  /// 成功发送的常规消息和已识别的内容可置顶，群公告还需匹配消息所属群。
  static bool canPin(MessageInfo message) {
    if (message.msgID.isEmpty || message.status != MessageStatus.sendSuccess) {
      return false;
    }
    return switch (message.messageType) {
      MessageType.text ||
      MessageType.image ||
      MessageType.video ||
      MessageType.file ||
      MessageType.face =>
        true,
      // 置顶使用转发卡片自身的消息 ID，不需要下载包内消息。
      MessageType.merged => message.messagePayload is MergedMessagePayload,
      MessageType.custom => message.messagePayload is CustomMessagePayload &&
          (BigFileMessage.tryParse(
                      (message.messagePayload as CustomMessagePayload)
                          .customData) !=
                  null ||
              RichContentMessage.tryParse(
                      (message.messagePayload as CustomMessagePayload)
                          .customData) !=
                  null ||
              (message.conversationType == ConversationType.group &&
                  GroupAnnouncementMessage.fromConversation(
                          message, 'group_${message.to}') !=
                      null)),
      _ => false,
    };
  }
}
