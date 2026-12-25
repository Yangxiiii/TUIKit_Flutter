import '../../../message_input/mention/message_mentions.dart';
import '../../../chat_display_name.dart';
import '../../utils/sticky_message_event.dart';
import '../../utils/conversation_notice.dart';
import '../../utils/message_utils.dart';
import 'dart:io';
import '../../../message_input/pending_rich_content_message.dart';
import 'package:app_ui/app_ui.dart' as app;
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show GestureRecognizer;
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart'
    as fwfh;
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_content_markdown.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../utils/big_file_message.dart';
import '../../utils/announcement_html.dart';
import '../../../emoji_picker/emoji_manager.dart';
import 'chat_mention_span.dart';
import 'file_message_widget.dart';
import 'message_text_selection.dart';
import 'rich_message_selectable_attachment.dart';
import 'rich_message_text_selection.dart';
import 'rich_video_frame_image.dart';
import 'rich_content_video_preview.dart';
import '../../utils/rich_content_media_viewer.dart';
import '../../../image_viewer/image_element.dart';
import '../../message_history_config.dart';
import '../chat_media_placeholder.dart';
import '../image_viewer_manager.dart';
import '../../chat_link_preview.dart';
import '../message_actions_scope.dart';
import 'chat_link_preview_list.dart';
import 'system_message_widget.dart';
import '../window_shake_counter.dart';

part 'rich_content_body.dart';
part 'announcement_html_body.dart';

/// 按业务标识展示自定义消息，系统通知使用已核对的身份提供名片入口。
class CustomMessageWidget extends StatelessWidget {
  /// 待展示的消息，图文协议从其自定义数据字段中解析。
  final MessageInfo message;

  /// 是否由当前账号发送，决定气泡和正文配色。
  final bool isSelf;

  /// 气泡可用的最大宽度，单位为逻辑像素。
  final double maxWidth;

  /// 复用消息列表的对齐和圆角配置，使图文消息与普通聊天气泡一致。
  final MessageListConfigProtocol config;

  /// 普通自定义卡片的点击由调用方接管，图文附件仍使用各自的预览入口。
  final VoidCallback? onTap;

  /// 宿主允许消息操作时提供整条消息菜单，图文选区使用同一套动作。
  final VoidCallback? onLongPress;

  /// 图文正文的拖选权限由气泡提供，长按时同步展示同一条消息的菜单。
  final MessageSelectionMenu? onTextSelectionMenu;

  /// 当前会话的消息列表，选区预览等独立场景可为空。
  final MessageListStore? messageListStore;

  /// 普通聊天可浏览同一会话的媒体，静态窗口传入已展示的快照。
  final ({
    String conversationId,
    List<MessageInfo>? presetMessages,
    ChatOlderMessagesLoader? loadOlderMedia,
  })? conversationMedia;

  /// 回复详情与聊天气泡共用附件解析和预览，详情正文使用独立排版。
  final ({Widget? receipt})? replyDetail;

  /// 独立大文件的表情回复放入白底文件卡，其余协议由消息气泡自行布局。
  final Widget? fileReactionBar;

  /// 气泡已核对归属的单聊置顶操作人，旧通知没有可用于名片跳转的身份。
  final String? directStickyOperatorId;

  /// 宿主允许打开单聊名片时的对端账号，限制自定义载荷可跳转的范围。
  final String? windowShakePeerId;

  const CustomMessageWidget({
    super.key,
    required this.message,
    required this.isSelf,
    required this.maxWidth,
    this.config = const ChatMessageListConfig(),
    this.onTap,
    this.onLongPress,
    this.onTextSelectionMenu,
    this.messageListStore,
    this.replyDetail,
    this.conversationMedia,
    this.fileReactionBar,
    this.directStickyOperatorId,
    this.windowShakePeerId,
  });

  /// 只有当前单聊双方的明确账号可跳转，历史快照不按姓名或发送方向推断身份。
  Widget _buildWindowShake(BuildContext context, ConversationNotice notice) {
    final account = app.AppUserAvatarScope.maybeOf(context)?.accountId;
    final peer = windowShakePeerId;
    final open = peer == null ? null : config.onDirectSenderAvatarTap;

    // 展示名称与摘要共用个人资料规则，点击始终携带原始账号，次数独立渲染。
    return ConversationPeopleNotice(
      parts: [
        for (final (text: text, userId: id) in notice.windowShakeParts())
          (
            text: id == null
                ? text
                : chatPersonDisplayName(context, id,
                    fallback: text, snapshot: text),
            userId: open != null &&
                    id != null &&
                    id.trim().isNotEmpty &&
                    (id == account || id == peer)
                ? id
                : null,
          ),
      ],
      trailing: WindowShakeCounter.suffix(context),
      semanticsPrefix: 'tim.windowShake.${message.msgID}',
      onPersonTap: open,
    );
  }

  /// 普通自定义气泡和图文混排的宽度上限，单位为逻辑像素。
  static double bubbleMaxWidth(double rowWidth) => rowWidth * 0.7;

  /// 图文只有一个普通文件时不套图文气泡，引用外框沿用文件卡宽度。
  double get quotedBubbleMaxWidth {
    final payload = message.messagePayload;
    final content = switch (payload) {
      PendingRichContentMessage() => payload.draft.localPreview,
      CustomMessagePayload(:final customData) =>
        RichContentMessage.tryParse(customData),
      _ => null,
    };
    return _isOnlyFile(content)
        ? ChatFileCard.widthFor(maxWidth)
        : bubbleMaxWidth(maxWidth);
  }

  static bool _isOnlyFile(RichContentMessage? content) =>
      switch (content?.blocks.singleOrNull) {
        RichFileBlock(:final mimeType) => !mimeType.startsWith('video/'),
        _ => false,
      };

  @override
  Widget build(BuildContext context) {
    final notice = ConversationNotice.fromMessage(message);
    if (notice != null) {
      final groupId = message.conversationType == ConversationType.group
          ? message.to
          : null;
      final names = groupId == null
          ? null
          : ChatGroupNoticeNameScope.maybeOf(context, groupId: groupId);
      // 结构化事件按用户身份改写显示名，个人名片仍使用原始 ID。
      String resolveName(String id, String snapshot) =>
          names?.resolveName(context, id, fallback: snapshot) ?? snapshot;

      if (notice.stickyNotice case final sticky?) {
        return _buildStickyNotice(
            context, sticky.userId, sticky.name, sticky.actionText);
      }
      if (notice.isWindowShake) return _buildWindowShake(context, notice);
      if (notice.type == 'group.created') {
        return ConversationPeopleNotice(
          key: ValueKey(notice.eventId),
          parts: [
            for (final (text: text, userId: id) in notice.groupCreationParts())
              (
                text: id == null
                    ? text
                    : ChatGroupNoticeNameScope.personName(context, id,
                        groupId: groupId, fallback: text),
                userId: id,
              ),
          ],
          semanticsPrefix: 'tim.groupCreation.${notice.eventId}',
          onPersonTap: config.onGroupInfoOperatorTap,
        );
      }
      // 手机号查看沿用建群通知的姓名样式，旧事件缺少身份时保留姓名快照。
      if (notice.isPhoneView) {
        return ConversationPeopleNotice(
          parts: [
            for (final (text: text, userId: id) in notice.phoneViewParts())
              (text: id == null ? text : resolveName(id, text), userId: id),
          ],
          semanticsPrefix: 'tim.phoneView.${message.msgID}',
          onPersonTap: config.onPhoneViewPersonTap,
        );
      }
      // 欢迎语随聊天列表居中排版，群名仅用主题色强调。
      final welcome = notice.groupWelcomeParts;
      if (welcome != null) {
        final colors = app.AppColorBuildContext(context).appColors;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Center(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: welcome.prefix),
                TextSpan(
                  text: welcome.groupName,
                  style: TextStyle(color: colors.chatMention),
                ),
                TextSpan(text: welcome.suffix),
              ]),
              textAlign: TextAlign.center,
              style: chatSystemMessageTextStyle(context).copyWith(
                height: 19 / 12,
              ),
            ),
          ),
        );
      }
      // 成员变动通知由后端选择接收人，客户端按收到的事件渲染。
      if (notice.isGroupDeparture ||
          notice.isGroupInvitation ||
          notice.isGroupAdminChange) {
        final builder = config.groupMemberNoticeBuilder;
        if (builder != null) return builder(context, notice);
      }
      final groupInfo = MessageUtil.groupInfoNotice(message, context);
      final text = groupInfo?.text ??
          MessageUtil.conversationNoticeText(notice, displayName: resolveName);
      if (text.isEmpty) return const SizedBox.shrink();
      return SystemMessageWidget(
        message: message,
        customContent: text,
        showBackground: !notice.isGroupBan,
        previewOnly: config.previewOnly,
        operator:
            groupInfo == null ? null : (id: groupInfo.id, name: groupInfo.name),
        onOperatorTap: config.onGroupInfoOperatorTap,
      );
    }
    final event = StickyMessageEvent.fromMessage(message);
    if (event != null) {
      if (event.isControl) return const SizedBox.shrink();
      // 群内使用 SDK 发送人，单聊使用当前气泡已核对的操作人。
      final operatorId = message.conversationType == ConversationType.group
          ? message.from.userID
          : directStickyOperatorId;
      if (operatorId != null) {
        return _buildStickyNotice(
            context, operatorId, event.operatorName, event.actionText);
      }
      final colors = app.AppColorBuildContext(context).appColors;
      // 系统提示只展示姓名和动作，不增加头像、普通气泡或编辑入口。
      return Center(
          child: Text.rich(
              TextSpan(children: [
                TextSpan(
                    text: event.operatorName,
                    style: TextStyle(color: colors.chatMention)),
                TextSpan(text: ' ${event.actionText}'),
              ]),
              textAlign: TextAlign.center,
              style: chatSystemMessageTextStyle(context)
                  .copyWith(height: 19 / 12)));
    }
    final colors = SemanticColorScheme.of(context);
    final atomicLocale = AppLocalization.of(context);
    final customMessage = (message.messagePayload as CustomMessagePayload?);
    // 发送中的本地气泡直接读取内存草稿，不放宽远端消息协议对 URL 的校验。
    if (customMessage is PendingRichContentMessage) {
      return _buildRichContentMessage(
          context, colors, customMessage.draft.localPreview,
          localPreview: true);
    }
    // 自定义数据可以直接携带正文，只有 JSON 对象才进入应用的业务协议解析。
    final data = customMessage?.customData ?? '';
    final prefix = data.trimLeft();
    final hasObjectPrefix = prefix.startsWith('{');
    final file = hasObjectPrefix ? BigFileMessage.tryParse(data) : null;
    if (file != null) {
      return FileMessageWidget(
          message: message,
          isSelf: isSelf,
          maxWidth: maxWidth,
          config: config,
          onLongPress: onLongPress,
          messageListStore: messageListStore,
          bigFile: file,
          reactionBar: fileReactionBar);
    }

    final customContent =
        hasObjectPrefix ? ChatUtil.jsonData2Dictionary(data) : null;
    if (customContent?['businessID'] ==
        ConversationNotice.legacyGroupCreationBusinessId) {
      return const SizedBox.shrink();
    }

    if (customContent?['businessID'] == RichContentMessage.businessID) {
      final richContent =
          RichContentMessage.tryParse(customMessage?.customData);
      if (richContent != null) {
        return _buildRichContentMessage(context, colors, richContent);
      }
    }

    // 未知或损坏的结构化数据仍显示通用标签，纯文本原样展示。
    final displayText =
        prefix.isEmpty || hasObjectPrefix || prefix.startsWith('[')
            ? atomicLocale.messageTypeCustom
            : data;
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: _buildDefaultCustomMessagePayload(colors, displayText),
    );
  }

  /// 保留已验证的操作人 ID 作为名片目标，资料未返回时显示消息快照。
  Widget _buildStickyNotice(
      BuildContext context, String userId, String name, String actionText) {
    return ConversationPeopleNotice(
      parts: [
        (
          text: ChatGroupNoticeNameScope.personName(
            context,
            userId,
            groupId: message.conversationType == ConversationType.group
                ? message.to
                : null,
            fallback: name,
          ),
          userId: userId,
        ),
        (text: ' $actionText', userId: null),
      ],
      semanticsPrefix: 'tim.sticky.notice.${message.msgID}',
      onPersonTap: config.onStickyNoticePersonTap,
    );
  }

  /// 按正文顺序展示图文和文件，聊天与详情各自约束留白及媒体宽度。
  /// 媒体点击定位到共用预览器。
  Widget _buildRichContentMessage(
    BuildContext context,
    SemanticColorScheme colors,
    RichContentMessage content, {
    bool localPreview = false,
  }) {
    final detail = replyDetail;
    final receipt = detail?.receipt;
    final foreground = detail != null
        ? app.AppColorBuildContext(context).appColors.textPrimary
        : isSelf
            ? colors.textColorAntiPrimary
            : colors.textColorPrimary;
    final textStyle = detail == null
        ? FontScheme.caption1Regular.copyWith(color: foreground)
        : TextStyle(fontSize: 14, height: 20 / 14, color: foreground);
    // 只有一个普通文件时由卡片自己形成气泡，混排时继续用图文容器保持正文顺序。
    final onlyFile = _isOnlyFile(content);
    final wrapInBubble = detail == null && !onlyFile;
    final selectionOnly =
        messageListStore == null && onTextSelectionMenu != null;
    final hasText = content.blocks.any((block) => block is RichTextBlock);
    // 已发送的正文在封禁时继续显示网页摘要，点击由具体内容块隔离。
    final loadLinkPreview = detail == null &&
            !selectionOnly &&
            !localPreview &&
            message.status == MessageStatus.sendSuccess
        ? config.loadLinkPreview
        : null;
    // 与普通文本共用实时和归档编辑记录，引用或列表格式本身不代表发生过编辑。
    final edit = wrapInBubble && hasText && !localPreview
        ? MessageActionsScope.maybeOf(context)?.config
        : null;
    final edited = edit != null &&
        (edit.editedMessageIds.contains(message.msgID) ||
            (edit.isArchivedMessageEdited?.call(message) ?? false));
    final body = RichContentBody._(
      content: content,
      textStyle: textStyle,
      maxMediaWidth: onlyFile
          ? maxWidth
          : detail == null
              ? bubbleMaxWidth(maxWidth) - 24
              : (maxWidth < 208 ? maxWidth : 208),
      message: message,
      conversationMedia: conversationMedia,
      config: config,
      isSelf: isSelf,
      receipt: receipt,
      localPreview: localPreview,
      onTextSelectionMenu: config.previewOnly ? null : onTextSelectionMenu,
      selectionOnly: selectionOnly,
      loadLinkPreview: loadLinkPreview,
      mediaRadius: detail == null ? 8 : 0,
    );
    return GestureDetector(
      // 离线附件不响应点击，但气泡仍需接住长按以打开整条消息的菜单。
      behavior: onLongPress == null
          ? HitTestBehavior.deferToChild
          : HitTestBehavior.opaque,
      onLongPress: onLongPress,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: wrapInBubble ? bubbleMaxWidth(maxWidth) : maxWidth,
        ),
        // 有文字的图文气泡对齐普通文字的横向留白，纯媒体沿用自身尺寸。
        padding: wrapInBubble
            ? EdgeInsets.symmetric(horizontal: hasText ? 14 : 16, vertical: 8)
            : EdgeInsets.zero,
        // 富文本外框沿用普通文字气泡的四角设置，收发方向只影响摆放位置。
        decoration: wrapInBubble
            ? BoxDecoration(
                color: isSelf
                    ? colors.bgColorBubbleOwn
                    : colors.bgColorBubbleReciprocal,
                borderRadius:
                    BorderRadius.circular(config.textBubbleCornerRadius),
              )
            : null,
        // 标识放在整条正文的选区之外，避免混入引用、列表或复制内容。
        child: edited
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  body,
                  Text('(已编辑)',
                      style: TextStyle(
                          fontSize: 12,
                          color: app.AppColorBuildContext(context)
                              .appColors
                              .chatMessageSecondary)),
                ],
              )
            : body,
      ),
    );
  }

  Widget _buildDefaultCustomMessagePayload(
    SemanticColorScheme colorsTheme,
    String displayText,
  ) {
    return Container(
      constraints: BoxConstraints(
        maxWidth: bubbleMaxWidth(maxWidth),
      ),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      decoration: BoxDecoration(
        color: isSelf
            ? colorsTheme.buttonColorPrimaryDefault
            : colorsTheme.bgColorDefault,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        displayText,
        style: FontScheme.caption2Medium.copyWith(
          color: isSelf
              ? colorsTheme.textColorAntiPrimary
              : colorsTheme.textColorPrimary,
        ),
      ),
    );
  }
}
