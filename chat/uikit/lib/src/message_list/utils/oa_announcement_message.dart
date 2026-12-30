import 'dart:convert';

import 'package:app_core/app_core.dart' show formatPersonName;
import 'package:atomic_x_core/atomicxcore.dart';

import 'announcement_html.dart';

/// 腾讯 IM 机器人账号使用保留前缀，单聊身份不取决于末条消息内容。
bool chatIsRobotConversation(String conversationId) {
  const prefix = 'c2c_@RBT#';
  return conversationId.startsWith(prefix) &&
      conversationId.length > prefix.length;
}

/// 识别单聊中的公告通知协议，卡片、会话摘要与搜索复用同一解析结果。
final class OaAnnouncementMessage {
  const OaAnnouncementMessage._(
    this.id,
    this.title,
    this.summary,
    this.realName,
    this.nickname,
    this.isRead,
  );

  /// 公告业务主键按原字符串传给详情入口，不与 IM 消息 ID 混用。
  final String id;

  /// 公告标题独立于正文摘要，列表和搜索结果使用同一标题。
  final String title;

  /// 消息携带的摘要，后台 HTML 在卡片中提取为可读文字。
  final String summary;

  /// 发布人姓名快照；缺失时为空，不查询员工资料补全。
  final String realName;

  /// 发布人昵称快照；缺失时为空，不影响公告主键及正文展示。
  final String nickname;

  /// 接收人成功查看详情后写入，旧消息和非布尔标记按未读处理。
  final bool isRead;

  /// 通知列表只显示标题，不添加群公告前缀或使用摘要替换标题。
  String get preview => title;

  /// 姓名与昵称分别来自消息快照，缺少一项时不产生空括号。
  String get publisherName => formatPersonName(realName, nickname);

  /// 公告撤回后在消息行和摘要中展示的统一文案。
  static const recalledText = '公告已被撤回';

  /// 本机撤回记录只保存协议标识，原公告标题、摘要和业务 ID 不再落盘。
  static const recalledMarker = '{"businessID":"oa_announcement","version":1}';

  /// 识别原公告及本机撤回标记，已知通知会话可兼容 SDK 清空原载荷的撤回记录。
  static bool isRecalled(
    MessageInfo? message, {
    String? conversationId,
    bool isAnnouncementConversation = false,
  }) {
    if (message == null ||
        message.conversationType != ConversationType.c2c ||
        message.status != MessageStatus.revoked ||
        (conversationId != null &&
            (!conversationId.startsWith('c2c_') ||
                conversationId.length <= 4))) {
      return false;
    }
    final payload = message.messagePayload;
    // SDK 保留原自定义元素时按协议判断，其他通知撤回仍沿用普通短语。
    // ignore: invalid_use_of_internal_member
    final raw = message.rawMessage?.customElem?.data;
    final data =
        payload is CustomMessagePayload && payload.customData.isNotEmpty
            ? payload.customData
            : raw;
    if (data?.isNotEmpty == true) {
      return data == recalledMarker || tryParse(data) != null;
    }
    // 缺失原文时，只对通知会话中接收的无正文撤回记录使用公告文案。
    return !message.isSentBySelf &&
        (isAnnouncementConversation ||
            chatIsRobotConversation(conversationId ?? 'c2c_${message.to}')) &&
        (message.messageType == MessageType.custom ||
            message.messageType == MessageType.unknown);
  }

  /// 仅在正常单聊消息中识别公告，不依赖固定的后台账号。
  static OaAnnouncementMessage? fromMessage(MessageInfo? message) {
    final payload = message?.messagePayload;
    if (message?.conversationType != ConversationType.c2c ||
        message?.messageType != MessageType.custom ||
        message?.status == MessageStatus.revoked ||
        message?.status == MessageStatus.deleted ||
        message?.status == MessageStatus.violation ||
        payload is! CustomMessagePayload) {
      return null;
    }
    return tryParse(payload.customData);
  }

  /// 仅接受包含对端的单聊会话标识，再沿用消息类型和状态校验。
  static OaAnnouncementMessage? fromConversation(
    MessageInfo? message,
    String conversationId,
  ) =>
      conversationId.startsWith('c2c_') && conversationId.length > 4
          ? fromMessage(message)
          : null;

  /// 多业务自定义消息需先判别版本再校验动态载荷，未知格式交还通用兜底。
  static OaAnnouncementMessage? tryParse(String? raw) {
    if (raw == null || !raw.trimLeft().startsWith('{')) return null;
    try {
      final root = jsonDecode(raw);
      if (root is! Map<String, dynamic> ||
          root['businessID'] != 'oa_announcement' ||
          root['version'] is! int ||
          root['version'] != 1) {
        return null;
      }
      // ID 不经过数字转换；姓名快照允许缺失，非字符串字段不能强制显示为文本。
      final payload = root['payload'];
      if (payload is! Map<String, dynamic>) return null;
      final id = payload['id'];
      final title = payload['title'];
      final summary = payload['summary'];
      final realName = payload['realName'] ?? '';
      final nickname = payload['nickname'] ?? '';
      if (id is! String ||
          id.trim().isEmpty ||
          title is! String ||
          title.trim().isEmpty ||
          summary is! String ||
          realName is! String ||
          nickname is! String) {
        return null;
      }
      // 卡片保留摘要中的段落和媒体提示，完整正文仍由详情接口提供。
      final preview =
          parseAnnouncementHtml(summary)?.plainTextForForward ?? summary;
      return OaAnnouncementMessage._(
        id,
        title,
        preview,
        realName,
        nickname,
        payload['isRead'] == true,
      );
    } on FormatException {
      return null;
    }
  }
}
