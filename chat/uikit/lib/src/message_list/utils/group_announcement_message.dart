import 'dart:convert';

import 'package:atomic_x_core/atomicxcore.dart';

import '../../emoji_picker/emoji_manager.dart';
import 'announcement_html.dart';
import 'rich_content_message.dart';

/// 从当前群会话的自定义消息读取公告卡片，供消息行和会话摘要共用。
final class GroupAnnouncementMessage {
  GroupAnnouncementMessage._(this.announcementId, this.groupId, this.cardText)
      : summary = EmojiManager.previewText(cardText);

  /// 公告 ID 按协议保留为字符串，避免大整数在跨端转换时丢失精度。
  final String announcementId;

  /// 原始群 ID，用于校验卡片与会话的归属。
  final String groupId;

  /// 群聊卡片和会话行保留可见正文中的表情编码，避免将手输的表情名称误转为图片。
  final String cardText;

  /// 搜索等纯文本场景使用替换为表情名称的摘要。
  final String summary;

  /// 撤回、删除、违规、跨群或不符合 v1 格式的消息回退到既有消息处理。
  static GroupAnnouncementMessage? fromConversation(
    MessageInfo? message,
    String conversationId,
  ) {
    final payload = message?.messagePayload;
    final sourceGroup = message?.conversationType == ConversationType.group
        ? message?.to
        : null;
    if (!conversationId.startsWith('group_') ||
        message?.conversationType == ConversationType.c2c ||
        (sourceGroup?.isNotEmpty == true &&
            'group_$sourceGroup' != conversationId) ||
        message?.messageType != MessageType.custom ||
        message?.status == MessageStatus.revoked ||
        message?.status == MessageStatus.deleted ||
        message?.status == MessageStatus.violation ||
        payload is! CustomMessagePayload ||
        !payload.customData.trimLeft().startsWith('{')) {
      return null;
    }

    // 先按业务类型与版本识别动态载荷，再核对当前群，失败时不能产生详情入口。
    try {
      final root = jsonDecode(payload.customData);
      if (root is! Map<String, dynamic> ||
          root['businessID'] != 'oa_group_announcement' ||
          root['version'] is! int ||
          root['version'] != 1) {
        return null;
      }
      final data = root['payload'];
      if (data is! Map<String, dynamic>) return null;
      final id = data['announcementId'];
      final group = data['groupId'];
      final summary = data['summary'];
      final content = data['content'];
      if (id is! String ||
          id.trim().isEmpty ||
          group is! String ||
          group.trim().isEmpty ||
          'group_$group' != conversationId ||
          (summary is! String && content is! String)) {
        return null;
      }
      // 新卡片可携带完整内容，旧卡片只带摘要。正文不可用时仍保留详情入口。
      final preview = summaryText(
        content is String ? content : null,
        fallback: summary is String ? summary : null,
      );
      return GroupAnnouncementMessage._(id, group, preview);
    } on FormatException {
      return null;
    }
  }

  /// 将公告图文块或 HTML 整理为带媒体标记的纯文本，首选内容不可用时解析备用字段。
  static String formatSummary(String? value, {String? fallback}) =>
      EmojiManager.previewText(summaryText(value, fallback: fallback));

  /// 提取保留原表情编码的公告摘要，首选内容无效时再读取备用字段。
  static String summaryText(String? value, {String? fallback}) =>
      _readSummary(value) ?? _readSummary(fallback) ?? '公告内容暂无法显示';

  /// 保留历史纯文本摘要；结构化内容和后台 HTML 提取可见文字。
  static String? _readSummary(String? value) {
    if (value == null) return null;
    final text = value.trim();
    // 识别内容块数组，同时保留旧摘要中单独出现的「[图片]」等文本。
    final isStructured =
        text.startsWith('{') || RegExp(r'^\[\s*(?:\{|\[|\]|")').hasMatch(text);
    // 异常 JSON 或空 HTML 回到备用摘要，避免显示协议内容和编辑器空段。
    final parsed = isStructured
        ? RichContentMessage.tryParse(text, allowBareBlocks: true)
        : parseAnnouncementHtml(text);
    if (parsed == null && !isStructured) return text.isEmpty ? null : value;
    final preview =
        parsed?.plainTextForForward.replaceAll(RegExp(r'\s+'), ' ').trim();
    return preview == null || preview.isEmpty ? null : preview;
  }

  /// 会话行和聊天置顶横幅通过原始编码匹配已注册的表情图片。
  String get inlinePreview => '[群公告]$cardText';

  /// 纯文本出口沿用带公告标记和表情名称的摘要。
  String get preview => '[群公告]$summary';
}
