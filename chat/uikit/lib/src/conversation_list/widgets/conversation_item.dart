import '../../chat_display_name.dart';
import '../../message_list/utils/conversation_notice.dart';
import '../../message_list/utils/group_announcement_message.dart';
import '../../message_list/utils/rich_content_markdown_format.dart';
import '../../message_list/utils/rich_content_markdown_parser.dart';
import '../../widgets/message_send_failure_icon.dart';
import 'package:app_ui/app_ui.dart'
    show AppColorBuildContext, AppUserAvatarScope;
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tuikit_atomic_x/base_component/utils/time_util.dart';
import 'package:tencent_chat_uikit/src/conversation_list/conversation_list.dart';
import 'package:tencent_chat_uikit/src/conversation_list/conversation_preview.dart';
import 'package:tencent_chat_uikit/src/conversation_list/rich_content_preview.dart';
import 'package:tencent_chat_uikit/src/emoji_picker/emoji_manager.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/message_utils.dart';

/// 展示单条会话及摘要，仅通过点击和长按向宿主交接交互。
class ConversationItem extends StatefulWidget {
  final ConversationInfo conversation;

  /// 会话行背景；为空时沿用 TUIKit 默认列表颜色。
  final Color? backgroundColor;

  /// 自定义行布局并复用SDK摘要，点击及长按继续由UIKit管理。
  final Widget Function(BuildContext context, Widget subtitle)? contentBuilder;

  /// 宿主显示会话提醒时直接展示末条消息，默认保留有效草稿的优先级。
  final bool preferLastMessage;

  /// 宿主在摘要外展示提及时可关闭文字前缀，摘要仍按原规则选取发送者。
  final bool showMentionPrefix;

  /// 宿主确认当前末条文本有编辑记录时，摘要隐藏编辑器格式标记。默认保留普通文本原文。
  final bool isLastTextEdited;

  /// 宿主提供群通话摘要及发起人，仍由列表统一处理草稿、提及和省略。
  final ({String sender, String content})? Function(MessageInfo message)?
      groupCallPreview;

  /// 宿主提供业务卡片的摘要及发送者，仍由列表决定草稿和提及的显示优先级。
  final ({String sender, String content})? Function(
      BuildContext context, MessageInfo message)? messagePreviewBuilder;

  /// 宿主按群内规则解析摘要发送者，默认沿用 UIKit 的姓名显示。
  final String Function(BuildContext, MessageInfo)? groupSenderNameBuilder;

  /// 业务传入的精确未读前缀，仅在接收但不通知时使用；空值保留SDK默认格式。
  final String? mutedUnreadPrefix;

  /// 仅在有效草稿的摘要中替换文字标记，未设置时使用默认的本地化标签。
  final Widget? draftIndicator;

  final VoidCallback? onTap;

  final VoidCallback? onLongPress;

  final VoidCallback? onPinToggle;

  final VoidCallback? onDelete;

  final VoidCallback? onClearHistory;

  final VoidCallback? onMarkAsRead;

  final VoidCallback? onMarkAsUnread;

  final List<ConversationCustomAction> customActions;

  final ConversationActionConfigProtocol config;

  const ConversationItem({
    super.key,
    required this.conversation,
    this.backgroundColor,
    this.contentBuilder,
    this.preferLastMessage = false,
    this.showMentionPrefix = true,
    this.isLastTextEdited = false,
    this.groupCallPreview,
    this.messagePreviewBuilder,
    this.groupSenderNameBuilder,
    this.mutedUnreadPrefix,
    this.draftIndicator,
    this.onTap,
    this.onLongPress,
    this.onPinToggle,
    this.onDelete,
    this.onClearHistory,
    this.onMarkAsRead,
    this.onMarkAsUnread,
    this.customActions = const [],
    required this.config,
  });

  @override
  State<StatefulWidget> createState() => _ConversationItemState();
}

/// 维护会话摘要解析和按压交互，可见布局允许业务按设计替换。
class _ConversationItemState extends State<ConversationItem> {
  /// 会话摘要在各平台使用同一基础字号，保留 UIKit 的字体和字重。
  static final _subtitleStyle =
      FontScheme.caption2Regular.copyWith(fontSize: 14);

  late AppLocalizedText atomicLocale;

  /// 会话行销毁时释放摘要节点，转场重建复用当前消息的语法解析。
  final _richPreviewCache = RichContentConversationPreviewCache();

  @override
  void initState() {
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    final colorsTheme = SemanticColorScheme.of(context);
    atomicLocale = AppLocalization.of(context);
    final backgroundColor =
        widget.backgroundColor ?? colorsTheme.listColorDefault;

    return _buildConversationContent(context, backgroundColor);
  }

  Widget _buildConversationContent(
      BuildContext context, Color backgroundColor) {
    final colorsTheme = SemanticColorScheme.of(context);
    String formatTime = TimeUtil.convertToFormatTime(
        widget.conversation.lastMessage?.timestamp ?? 0, context);

    final primary = Theme.of(context).colorScheme.primary;
    return Material(
      color: backgroundColor,
      child: InkWell(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        splashColor: primary.withValues(alpha: 0.12),
        highlightColor: primary.withValues(alpha: 0.08),
        // 整行保留点击和长按入口，可见内容由业务替换。
        child: widget.contentBuilder
                ?.call(context, _buildSubtitle(context, colorsTheme)) ??
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
              child: Row(
                children: [
                  _buildAvatar(context),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                chatConversationDisplayName(
                                    context, widget.conversation),
                                style: FontScheme.caption1Medium.copyWith(
                                  color: colorsTheme.textColorPrimary,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            _buildUnreadOrMuteIcon(),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: _buildSubtitle(context, colorsTheme),
                            ),
                            const SizedBox(width: 8),
                            _buildErrorStatusIcon(),
                            Text(
                              formatTime,
                              style: FontScheme.caption3Regular.copyWith(
                                color: colorsTheme.textColorTertiary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
      ),
    );
  }

  /// 按宿主的会话提醒和草稿优先级选择当前摘要。
  Widget _buildSubtitle(BuildContext context, SemanticColorScheme colorsTheme) {
    // 宿主提醒需要显示当前末条消息时，暂时让草稿让出摘要位置。
    if (widget.preferLastMessage) {
      return _buildLastMessageSubtitle(context, colorsTheme);
    }

    final draft = widget.conversation.draft;
    // 仅有效草稿占用摘要位置，空白文本和无内容的富文本仍显示末条消息。
    if (draft != null && draft.isNotEmpty) {
      final richDraft = RichContentDraft.tryParsePersisted(draft);
      final hasDraft = richDraft?.hasContent ??
          (!RichContentDraft.isPersistedString(draft) &&
              draft.trim().isNotEmpty);
      if (!hasDraft) return _buildLastMessageSubtitle(context, colorsTheme);
      final draftPreview = richDraft?.plainTextPreview ??
          (RichContentDraft.isPersistedString(draft) ? '' : draft);
      // 保留原始表情编码，手动输入的方括号名称仍按普通文字展示。
      final singleLineDraft = singleLineConversationPreview(draftPreview);

      // 草稿复用精确未读计数，提及前缀由宿主布局决定。
      final unreadPrefix = _unreadPrefix();
      final draftIndicator = widget.draftIndicator;
      final style = _subtitleStyle.copyWith(
        color: colorsTheme.textColorSecondary,
      );

      return RichText(
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        text: TextSpan(
          children: [
            if (widget.showMentionPrefix)
              ..._mentionSpans(context, _buildAtMentionPrefix()),
            if (unreadPrefix.isNotEmpty)
              TextSpan(
                text: unreadPrefix,
                style: style,
              ),
            // 草稿标记和摘要共用单行省略，避免挤占免打扰图标的位置。
            if (draftIndicator != null)
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: draftIndicator,
              )
            else
              TextSpan(
                text: atomicLocale.draft,
                style: _subtitleStyle.copyWith(
                  color: colorsTheme.textColorError,
                ),
              ),
            if (draftIndicator == null) TextSpan(text: ' ', style: style),
            if (EmojiManager.tokenPattern.hasMatch(singleLineDraft))
              _previewSpan(singleLineDraft, style)
            else
              TextSpan(text: singleLineDraft, style: style),
          ],
        ),
      );
    }

    return _buildLastMessageSubtitle(context, colorsTheme);
  }

  /// 摘要使用气泡的表情资源和居中对齐方式，按摘要行高缩小图片。
  TextSpan _previewSpan(String text, TextStyle style) => TextSpan(
        style: style,
        children: EmojiManager.buildInlineSpans(text),
      );

  /// 显式前缀只扩展业务调用方，其他UIKit列表保持原有阈值和缩略格式。
  String _unreadPrefix() {
    if (widget.conversation.receiveOption != ReceiveMessageOption.notNotify) {
      return '';
    }
    if (widget.mutedUnreadPrefix != null) return widget.mutedUnreadPrefix!;
    return widget.conversation.unreadCount >= 2
        ? '[${_formatUnreadCount(widget.conversation.unreadCount)} ${atomicLocale.messageNum}]'
        : '';
  }

  /// 编辑器只写入行内格式。保留行首编号等普通文字，不把整条文本解释成列表或标题。
  String? _editedTextPreview(MessageInfo? message) {
    if (!widget.isLastTextEdited ||
        message?.messageType != MessageType.text ||
        message?.status == MessageStatus.revoked) {
      return null;
    }
    final payload = message?.messagePayload;
    if (payload is! TextMessagePayload) return null;
    final text = payload.text;
    if (!richContentMarkdownStartPattern.hasMatch(text)) return text;

    // 复用气泡的嵌套格式和链接语法，代码内的标记保留原意，表情编码交给会话行绘制。
    final document = md.Document(
        extensionSet: richContentMarkdownExtensionSet, encodeHtml: false);
    return document.parseInline(text).map((node) => node.textContent).join();
  }

  /// 解析当前末条消息的正文和发送者，与提醒前缀共用单行省略。
  Widget _buildLastMessageSubtitle(
    BuildContext context,
    SemanticColorScheme colorsTheme,
  ) {
    final atPrefix = _buildAtMentionPrefix();
    final lastMessage = widget.conversation.lastMessage;
    final customPreview = lastMessage == null
        ? null
        : widget.messagePreviewBuilder?.call(context, lastMessage);
    final messagePreview = customPreview ??
        (lastMessage == null
            ? null
            : widget.groupCallPreview?.call(lastMessage));
    final style = _subtitleStyle.copyWith(
      color: colorsTheme.textColorSecondary,
    );
    // 富文本只取解析后的可见文字，链接和正文共用会话行样式及整行点击。
    final richPreview = customPreview == null
        ? richContentConversationPreview(
            context,
            lastMessage,
            style,
            cache: _richPreviewCache,
            plainText: true,
          )?.toPlainText()
        : null;
    // 以会话归属核对自定义公告，在线消息和离线缓存使用相同的摘要。
    final announcement = GroupAnnouncementMessage.fromConversation(
      lastMessage,
      widget.conversation.conversationID,
    );
    final notice = lastMessage == null
        ? null
        : ConversationNotice.fromMessage(lastMessage);
    final groupInfo = MessageUtil.groupInfoNotice(lastMessage, context);
    final adminNotice = notice?.isGroupAdminChange == true
        ? _adminNoticeText(context, notice!)
        : null;
    final multipartPreview = notice?.multipartPreview;
    final body = richPreview ??
        messagePreview?.content ??
        announcement?.inlinePreview ??
        multipartPreview ??
        groupInfo?.text ??
        adminNotice ??
        _editedTextPreview(lastMessage) ??
        MessageUtil.getMessageAbstract(lastMessage, context,
            showFileName: true);
    // 群公告只解析当前群的正文，宿主覆盖文案、文件名和撤回提示仍按文字展示。
    final inlineEmoji = richPreview != null ||
        (messagePreview == null &&
            lastMessage?.status != MessageStatus.revoked &&
            (announcement != null ||
                lastMessage?.messageType == MessageType.text ||
                lastMessage?.messageType == MessageType.face));
    final replaceText = singleLineConversationPreview(
        inlineEmoji ? body : EmojiManager.previewText(body));
    final unreadPrefix = _unreadPrefix();
    // 通知正文自带主体时省略 IM 投递账号，抖一抖只显示一次发送人的姓名。
    final omitSender = multipartPreview != null ||
        notice?.groupWelcomeMemberId != null ||
        groupInfo != null ||
        notice?.isGroupAdminChange == true ||
        notice?.isWindowShake == true;
    final sender = omitSender || lastMessage?.status == MessageStatus.revoked
        ? null
        : lastMessage?.from;
    // 群摘要和宿主卡片可以显示发送者，通知与撤回消息维持自己的署名。
    final isGroupMessage = widget.conversation.type == ConversationType.group &&
        lastMessage?.messageType != MessageType.tips;
    final showSender = atPrefix.isNotEmpty ||
        announcement != null ||
        isGroupMessage ||
        customPreview != null;
    // 缺少发送者标识的旧消息保留已有昵称；其余群摘要按实际消息交给宿主取名。
    final groupSenderNameBuilder =
        widget.conversation.type == ConversationType.group &&
                sender?.userID.isNotEmpty == true
            ? widget.groupSenderNameBuilder
            : null;
    final senderName = messagePreview?.sender ??
        (sender == null || lastMessage == null || !showSender
            ? ''
            : groupSenderNameBuilder?.call(context, lastMessage) ??
                chatSenderDisplayName(
                  context,
                  lastMessage,
                  showUserId: false,
                  groupId:
                      widget.conversation.conversationID.startsWith('group_')
                          ? widget.conversation.conversationID.substring(6)
                          : null,
                ));
    final senderPrefix = senderName.isNotEmpty &&
            showSender &&
            (richPreview != null || replaceText.isNotEmpty)
        ? '$senderName：'
        : '';

    // 提及、未读、发送者和图文正文共用一行，表情解析不涉及前缀。
    final showMentionPrefix = widget.showMentionPrefix && atPrefix.isNotEmpty;
    final hasEmoji =
        inlineEmoji && EmojiManager.tokenPattern.hasMatch(replaceText);
    if (showMentionPrefix || hasEmoji) {
      return Text.rich(
        TextSpan(
          children: [
            if (showMentionPrefix)
              ..._mentionSpans(context, atPrefix.trimRight()),
            if (unreadPrefix.isNotEmpty)
              TextSpan(text: unreadPrefix, style: style),
            if (senderPrefix.isNotEmpty)
              TextSpan(text: senderPrefix, style: style),
            if (hasEmoji)
              _previewSpan(replaceText, style)
            else
              TextSpan(text: replaceText, style: style),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }

    final displayText = '$unreadPrefix$senderPrefix$replaceText';

    return Text(
      displayText,
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// 管理员通知优先补齐实名及昵称；旧事件缺少资料时保留消息给出的姓名快照。
  String _adminNoticeText(BuildContext context, ConversationNotice notice) {
    final conversationId = widget.conversation.conversationID;
    final groupId = conversationId.startsWith('group_')
        ? conversationId.substring(6)
        : null;
    return notice
        .groupMemberParts()
        .map((part) => part.userId == null
            ? part.text
            : AppUserAvatarScope.personName(
                context,
                part.userId,
                groupId: groupId,
                fallback: part.text,
              ))
        .join();
  }

  /// 只给定向提及着色，和「@所有人」同时出现时仍保持独立颜色。
  List<TextSpan> _mentionSpans(BuildContext context, String prefix) {
    if (prefix.isEmpty) return const [];
    final colors = context.appColors;
    final atMeStart = prefix.lastIndexOf(atomicLocale.conversationListAtMe);
    final atAll = atMeStart < 0 ? prefix : prefix.substring(0, atMeStart);
    return [
      if (atAll.isNotEmpty)
        TextSpan(
          text: atAll,
          style: _subtitleStyle.copyWith(color: colors.chatMention),
        ),
      if (atMeStart >= 0)
        TextSpan(
          text: prefix.substring(atMeStart),
          style: _subtitleStyle.copyWith(color: colors.danger),
        ),
    ];
  }

  /// 根据 groupAtInfoList 构建 @ 提及前缀。
  String _buildAtMentionPrefix() {
    // Only show @ tag when unreadCount > 0 and is group chat
    //
    // 仅当 unreadCount > 0 且为群聊时显示 @ 标签。
    if (widget.conversation.unreadCount <= 0) {
      return '';
    }

    // Check if it's a group chat
    //
    // 检查是否是群聊
    if (!widget.conversation.conversationID.startsWith('group_')) {
      return '';
    }

    final atInfoList = widget.conversation.groupAtInfoList;
    if (atInfoList == null || atInfoList.isEmpty) {
      return '';
    }

    // Check for different @ types
    //
    // 检查不同类型的@提醒
    bool hasAtAll = false;
    bool hasAtMe = false;

    for (final atInfo in atInfoList) {
      switch (atInfo.atType) {
        case GroupAtType.atAll:
          hasAtAll = true;
          break;
        case GroupAtType.atMe:
          hasAtMe = true;
          break;
        case GroupAtType.atAllAtMe:
          hasAtAll = true;
          hasAtMe = true;
          break;
      }
    }

    // Build prefix based on @ types
    // Priority: @All + @Me shows both tags, @Me shows [@Me], @All shows [@All]
    //
    // 根据@类型构建前缀 优先级：@All + @Me显示两个标签，@Me显示[@Me]，@All显示[@All]
    if (hasAtAll && hasAtMe) {
      return '${atomicLocale.conversationListAtAll} ${atomicLocale.conversationListAtMe} ';
    } else if (hasAtMe) {
      return '${atomicLocale.conversationListAtMe} ';
    } else if (hasAtAll) {
      return '${atomicLocale.conversationListAtAll} ';
    }

    return '';
  }

  Widget _buildAvatar(BuildContext context) {
    // Show red dot for muted conversations with unread status
    //
    // 对已静音但有未读状态的对话显示红点
    bool hasDot = false;
    if (widget.conversation.receiveOption == ReceiveMessageOption.notNotify) {
      // Check both unreadCount and markList for unread status
      //
      // 检查unreadCount和markList是否有未读状态
      hasDot = widget.conversation.unreadCount > 0 ||
          widget.conversation.conversationMarkList
              .any((mark) => mark == ConversationMarkType.unread);
    }

    return Avatar.image(
      userID: widget.conversation.conversationID.startsWith('c2c_')
          ? widget.conversation.conversationID.substring(4)
          : null,
      name: chatConversationDisplayName(context, widget.conversation),
      url: widget.conversation.avatarURL,
      badge: hasDot ? DotBadge() : NoBadge(),
      size: AvatarSize.l,
    );
  }

  String _formatUnreadCount(int count) {
    if (count > 99) {
      return '99+';
    }
    return count.toString();
  }

  Widget _buildUnreadOrMuteIcon() {
    final colorsTheme = SemanticColorScheme.of(context);

    // For muted conversations (except meeting groups), show mute icon
    if (widget.conversation.receiveOption == ReceiveMessageOption.notNotify &&
        widget.conversation.groupType != GroupType.meeting) {
      return Padding(
        padding: const EdgeInsets.only(left: 8.0),
        child: SvgPicture.asset(
          'chat_assets/icon/ic_mute.svg',
          width: 18,
          height: 18,
          colorFilter:
              ColorFilter.mode(colorsTheme.textColorTertiary, BlendMode.srcIn),
          package: 'tencent_chat_uikit',
        ),
      );
    }

    // Check for unread status: unreadCount > 0 OR marked as unread
    //
    // 检查未读状态：unreadCount > 0 或标记为未读
    final bool hasUnreadMark = widget.conversation.conversationMarkList
        .any((mark) => mark == ConversationMarkType.unread);

    if (widget.conversation.unreadCount > 0) {
      // Show real unread count
      //
      // 显示真实未读数
      return _buildUnreadBadge(
        _formatUnreadCount(widget.conversation.unreadCount),
        colorsTheme,
      );
    } else if (hasUnreadMark) {
      // Show virtual badge with "1" when marked as unread but unreadCount is 0
      //
      // 当标记为未读但unreadCount为0时显示虚拟徽章“1”
      return _buildUnreadBadge('1', colorsTheme);
    } else {
      return const SizedBox.shrink();
    }
  }

  Widget _buildUnreadBadge(String text, SemanticColorScheme colorsTheme) {
    final bool isSingleDigit = text.length == 1;
    return Container(
      alignment: Alignment.center,
      padding: isSingleDigit
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      constraints: isSingleDigit
          ? const BoxConstraints.tightFor(width: 18, height: 18)
          : const BoxConstraints(minWidth: 16, minHeight: 16),
      decoration: BoxDecoration(
        color: colorsTheme.textColorError,
        shape: isSingleDigit ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: isSingleDigit ? null : BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: FontScheme.caption3Medium.copyWith(
          color: colorsTheme.textColorButton,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  /// 最新消息发送失败或违规时，在时间左侧显示同款叹号。
  Widget _buildErrorStatusIcon() {
    final lastMessage = widget.conversation.lastMessage;
    if (lastMessage != null &&
        (lastMessage.status == MessageStatus.sendFail ||
            lastMessage.status == MessageStatus.violation)) {
      return const Padding(
        padding: EdgeInsets.only(right: 4),
        child: MessageSendFailureIcon(size: 16),
      );
    }
    return const SizedBox.shrink();
  }
}
